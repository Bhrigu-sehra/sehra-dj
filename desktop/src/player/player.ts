// The audio engine and queue, ported from the iOS Player.swift.
//
// The queue works like Spotify's: `queue` is one list, and the `userCount` songs right after the
// current one are the ones you added yourself ("Next in queue"). Everything after those comes from
// whatever you were playing (album, playlist, radio). Starting something new replaces only that
// second part; your own songs stay until you play them or clear them.
//
// On Windows and Mac, two <audio> elements take turns: while one plays, the other quietly loads
// the next song, so the change between songs is close to gapless.
// On Android, the native player (player/native.ts) plays instead, so music keeps going with the
// screen off. It's handed the current song plus what's coming up, and tells us when it moves on.

import { BaseItem, JellyfinClient, artistLine, durationOf, imageItemId, title } from "../api/jellyfin";
import { NativeItem, NativeState, isAndroid, native } from "./native";

export type RepeatMode = "off" | "all" | "one";

export interface Track {
  id: string;
  title: string;
  artist: string;
  album?: string;
  albumId?: string;
  artistId?: string;
  imageItemId?: string;
  duration?: number;
}

export const toTrack = (i: BaseItem): Track => ({
  id: i.Id,
  title: title(i),
  artist: artistLine(i),
  album: i.Album,
  albumId: i.AlbumId,
  artistId: (i.AlbumArtists?.[0] ?? i.ArtistItems?.[0])?.Id,
  imageItemId: imageItemId(i),
  duration: durationOf(i),
});

interface Saved {
  queue: Track[];
  original: Track[];
  index: number;
  position: number;
  shuffle: boolean;
  repeatMode: RepeatMode;
  userCount: number;
  contextName?: string;
}

const SAVE_KEY = "sehra.savedPlayback";
const VOL_KEY = "sehra.volume";

function shuffled<T>(a: T[]): T[] {
  const r = a.slice();
  for (let i = r.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [r[i], r[j]] = [r[j], r[i]];
  }
  return r;
}

export interface PlayerState {
  queue: Track[];
  index: number;
  userCount: number;
  contextName?: string;
  isPlaying: boolean;
  isBuffering: boolean;
  currentTime: number;
  duration: number;
  shuffle: boolean;
  repeatMode: RepeatMode;
  volume: number;
  hasSaved: boolean;
  savedTitle?: string;
  error?: string;
}

export class Player {
  client: JellyfinClient | null = null;

  private state: PlayerState;
  private listeners = new Set<() => void>();
  private original: Track[] = [];
  private a: HTMLAudioElement;
  private b: HTMLAudioElement;
  private preloadedId: string | null = null;
  private reportedId: string | null = null;
  private lastReport = 0;
  private lastSave = 0;
  private failures = 0;
  private nativeLoaded = false;
  private upcomingTimer: number | null = null;

  constructor() {
    this.a = this.makeAudio();
    this.b = this.makeAudio();
    const vol = Number(localStorage.getItem(VOL_KEY) ?? "0.8");
    const saved = this.readSaved();
    this.state = {
      queue: [], index: 0, userCount: 0, isPlaying: false, isBuffering: false,
      currentTime: 0, duration: 0, shuffle: false, repeatMode: "off",
      volume: Number.isFinite(vol) ? vol : 0.8,
      hasSaved: !!saved, savedTitle: saved?.queue[saved.index]?.title,
    };
    this.a.volume = this.b.volume = this.state.volume;
    if (isAndroid) this.setupNative(); else this.setupMediaSession();
    window.addEventListener("beforeunload", () => this.save());
  }

  // Subscription (used by React's useSyncExternalStore)

  subscribe = (fn: () => void) => { this.listeners.add(fn); return () => this.listeners.delete(fn); };
  getState = () => this.state;
  private set(p: Partial<PlayerState>) {
    this.state = { ...this.state, ...p };
    this.listeners.forEach((l) => l());
  }

  get current(): Track | undefined { return this.state.queue[this.state.index]; }
  get userQueue(): Track[] { const s = this.state; return s.queue.slice(s.index + 1, s.index + 1 + s.userCount); }
  get contextUpNext(): Track[] { const s = this.state; return s.queue.slice(s.index + 1 + s.userCount); }

  // Public controls

  play(tracks: Track[], startAt = 0, shuffle = false, from?: string) {
    if (!tracks.length) return;
    const kept = this.userQueue;
    this.original = tracks;
    let ctx: Track[];
    let start: number;
    if (shuffle) { ctx = shuffled(tracks); start = 0; } else { ctx = tracks.slice(); start = Math.min(Math.max(startAt, 0), tracks.length - 1); }
    ctx.splice(start + 1, 0, ...kept);
    this.set({ queue: ctx, index: start, userCount: kept.length, contextName: from, shuffle });
    this.startCurrent(0);
  }

  playItems(items: BaseItem[], startAt = 0, shuffle = false, from?: string) {
    this.play(items.filter((i) => !i.Type || i.Type === "Audio").map(toTrack), startAt, shuffle, from);
  }

  togglePlayPause() { this.state.isPlaying ? this.pause() : this.resume(); }

  resume() {
    if (isAndroid) {
      if (!this.nativeLoaded && this.current) { this.startCurrent(this.state.currentTime); return; }
      native.play();
      return;
    }
    if (!this.a.src && this.current) { this.startCurrent(this.state.currentTime); return; }
    this.a.play().catch((e) => this.fail(e));
  }

  pause() {
    if (isAndroid) native.pause(); else this.a.pause();
    this.save(); this.reportProgress(true);
  }

  /** Where we are in the current song, in seconds. */
  private position() { return isAndroid ? this.state.currentTime : this.a.currentTime || this.state.currentTime; }

  next() {
    const s = this.state;
    if (!s.queue.length) return;
    if (s.index + 1 < s.queue.length) this.set({ index: s.index + 1, userCount: Math.max(0, s.userCount - 1) });
    else if (s.repeatMode === "all") this.set({ index: 0, userCount: 0 });
    else return;
    this.startCurrent(0);
  }

  previous() {
    const s = this.state;
    if (!s.queue.length) return;
    if (this.position() > 3 || s.index === 0) { this.seek(0); return; }
    this.set({ index: s.index - 1 });
    this.startCurrent(0);
  }

  jump(i: number) {
    const s = this.state;
    if (i < 0 || i >= s.queue.length) return;
    if (i <= s.index) { this.set({ index: i }); this.startCurrent(0); return; }
    const userEnd = s.index + s.userCount;
    if (i <= userEnd) {
      this.set({ userCount: userEnd - i, index: i });
    } else {
      const kept = this.userQueue;
      const q = s.queue.slice();
      if (kept.length) q.splice(s.index + 1, kept.length);
      const target = i - kept.length;
      q.splice(target + 1, 0, ...kept);
      this.set({ queue: q, index: target });
    }
    this.startCurrent(0);
  }

  seek(t: number) {
    if (!Number.isFinite(t)) return;
    if (isAndroid) native.seek(Math.max(0, t)); else this.a.currentTime = t;
    this.set({ currentTime: t });
  }

  setVolume(v: number) {
    const vol = Math.min(1, Math.max(0, v));
    this.a.volume = this.b.volume = vol;
    if (isAndroid) native.volume(vol);
    localStorage.setItem(VOL_KEY, String(vol));
    this.set({ volume: vol });
  }

  setRepeat(m: RepeatMode) {
    this.set({ repeatMode: m });
    this.a.loop = m === "one";
    if (isAndroid) native.repeatOne(m === "one");
    this.preloadNext(); this.save();
  }
  cycleRepeat() { const m = this.state.repeatMode; this.setRepeat(m === "off" ? "all" : m === "all" ? "one" : "off"); }

  toggleShuffle() {
    const cur = this.current;
    const s = this.state;
    if (!cur) { this.set({ shuffle: !s.shuffle }); return; }
    const kept = this.userQueue;
    if (s.shuffle) {
      const ctx = this.original.slice();
      const at = ctx.findIndex((t) => t.id === cur.id);
      if (at >= 0) { ctx.splice(at + 1, 0, ...kept); this.set({ queue: ctx, index: at, shuffle: false }); }
      else this.set({ queue: [cur, ...kept, ...ctx], index: 0, shuffle: false });
    } else {
      const rest = shuffled(s.queue.slice(s.index + 1 + kept.length));
      this.set({ queue: [cur, ...kept, ...rest], index: 0, shuffle: true });
    }
    this.preloadNext();
    this.save();
  }

  addNext(t: Track) {
    const s = this.state;
    if (!s.queue.length) { this.play([t]); return; }
    const q = s.queue.slice(); q.splice(s.index + 1, 0, t);
    this.set({ queue: q, userCount: s.userCount + 1 });
    this.preloadNext(); this.save();
  }

  addToQueue(t: Track) {
    const s = this.state;
    if (!s.queue.length) { this.play([t]); return; }
    const q = s.queue.slice(); q.splice(s.index + 1 + s.userCount, 0, t);
    this.set({ queue: q, userCount: s.userCount + 1 });
    this.preloadNext(); this.save();
  }

  /** Move a song inside "up next" (drag and drop in the queue panel). Indexes are queue positions. */
  move(from: number, to: number) {
    const s = this.state;
    if (from <= s.index || to <= s.index || from === to) return;
    const q = s.queue.slice();
    const [t] = q.splice(from, 1);
    q.splice(to, 0, t);
    // Dropping a song inside (or right at the end of) your own songs makes it one of them.
    const wasUser = from <= s.index + s.userCount;
    const userEndAfterRemove = s.index + s.userCount - (wasUser ? 1 : 0);
    const nowUser = s.userCount > 0 || wasUser ? to <= userEndAfterRemove + 1 : false;
    const uc = s.userCount - (wasUser ? 1 : 0) + (nowUser ? 1 : 0);
    this.set({ queue: q, userCount: Math.max(0, uc) });
    this.preloadNext(); this.save();
  }

  removeAt(i: number) {
    const s = this.state;
    if (i < 0 || i >= s.queue.length || i === s.index) return;
    const q = s.queue.slice(); q.splice(i, 1);
    this.set({
      queue: q,
      userCount: i > s.index && i <= s.index + s.userCount ? s.userCount - 1 : s.userCount,
      index: i < s.index ? s.index - 1 : s.index,
    });
    this.preloadNext(); this.save();
  }

  clearUserQueue() {
    const s = this.state;
    if (!s.userCount) return;
    const q = s.queue.slice(); q.splice(s.index + 1, s.userCount);
    this.set({ queue: q, userCount: 0 });
    this.preloadNext(); this.save();
  }

  clearUpNext() {
    const s = this.state;
    const cur = this.current;
    this.set({ queue: s.queue.slice(0, s.index + 1), userCount: 0 });
    if (cur) this.original = [cur];
    this.preloadNext(); this.save();
  }

  continueLastSession() {
    const saved = this.readSaved();
    if (!saved || !saved.queue.length) return;
    this.original = saved.original.length ? saved.original : saved.queue;
    const index = Math.min(saved.index, saved.queue.length - 1);
    this.set({
      queue: saved.queue, index, contextName: saved.contextName, shuffle: saved.shuffle,
      repeatMode: saved.repeatMode, userCount: Math.min(saved.userCount ?? 0, Math.max(0, saved.queue.length - index - 1)),
    });
    this.a.loop = saved.repeatMode === "one";
    if (isAndroid) native.repeatOne(saved.repeatMode === "one");
    this.startCurrent(saved.position);
  }

  stopAndClear() {
    if (this.current) this.reportStopped(this.current.id);
    if (isAndroid) { native.stop(); this.nativeLoaded = false; }
    else { this.a.pause(); this.a.removeAttribute("src"); this.a.load(); }
    this.original = [];
    this.set({ queue: [], index: 0, userCount: 0, isPlaying: false, currentTime: 0, duration: 0 });
    localStorage.removeItem(SAVE_KEY);
    if ("mediaSession" in navigator) navigator.mediaSession.metadata = null;
  }

  clearError() { this.set({ error: undefined }); }

  // Plumbing

  private makeAudio() {
    const el = new Audio();
    el.preload = "auto";
    el.crossOrigin = null;
    const on = (ev: string, fn: () => void) => el.addEventListener(ev, () => { if (el === this.a) fn(); });
    on("playing", () => { this.failures = 0; this.set({ isPlaying: true, isBuffering: false }); this.updateMediaSession(); });
    on("play", () => this.set({ isPlaying: true }));
    on("pause", () => { this.set({ isPlaying: false, isBuffering: false }); this.updateMediaSession(); });
    on("waiting", () => this.set({ isBuffering: true }));
    on("loadedmetadata", () => { if (Number.isFinite(el.duration)) this.set({ duration: el.duration }); });
    on("timeupdate", () => this.tick());
    on("ended", () => this.ended());
    on("error", () => this.fail(el.error));
    return el;
  }

  private nextIndex(i: number): number | null {
    const s = this.state;
    if (s.repeatMode === "one") return null;
    if (i + 1 < s.queue.length) return i + 1;
    if (s.repeatMode === "all" && s.queue.length) return 0;
    return null;
  }

  private startCurrent(position: number) {
    const cur = this.current;
    if (!cur) return;
    if (!this.client) { this.set({ error: "Not connected to a server." }); return; }
    if (this.reportedId) this.reportStopped(this.reportedId);
    if (isAndroid) {
      this.nativeLoaded = true;
      this.set({ currentTime: position, duration: cur.duration ?? 0, isBuffering: true });
      native.load([this.nativeItem(cur), ...this.upcomingTracks().map((t) => this.nativeItem(t))], position > 1 ? position : 0, true);
      this.trackDidChange();
      return;
    }
    // If the spare element already loaded this song, swap to it.
    if (this.preloadedId === cur.id && this.b.src) {
      this.a.pause();
      [this.a, this.b] = [this.b, this.a];
    } else {
      this.a.pause();
      this.a.src = this.client.streamURL(cur.id);
    }
    this.preloadedId = null;
    this.a.loop = this.state.repeatMode === "one";
    this.a.volume = this.state.volume;
    if (position > 1) this.a.currentTime = position; else if (this.a.currentTime > 0) this.a.currentTime = 0;
    this.set({ currentTime: position, duration: cur.duration ?? 0, isBuffering: true });
    this.a.play().catch((e) => this.fail(e));
    this.trackDidChange();
    this.preloadNext();
  }

  private preloadNext() {
    if (isAndroid) { this.pushUpcoming(); return; }
    const n = this.nextIndex(this.state.index);
    const t = n === null ? undefined : this.state.queue[n];
    if (!t || !this.client) { this.preloadedId = null; this.b.removeAttribute("src"); return; }
    if (this.preloadedId === t.id) return;
    this.b.pause();
    this.b.src = this.client.streamURL(t.id);
    this.b.load();
    this.preloadedId = t.id;
  }

  private trackDidChange() {
    const t = this.current;
    if (!t) return;
    this.reportedId = t.id;
    this.client?.reportStart(t.id, Math.round(this.state.currentTime * 1e7), false);
    this.updateMediaSession();
    this.save();
  }

  private ended() {
    const s = this.state;
    if (this.reportedId) this.reportStopped(this.reportedId);
    this.reportedId = null;
    const n = this.nextIndex(s.index);
    if (n === null) { this.set({ isPlaying: false }); return; }
    this.set({ index: n, userCount: n === 0 ? 0 : Math.max(0, s.userCount - 1) });
    this.startCurrent(0);
  }

  private fail(e: unknown) {
    if (e instanceof DOMException && e.name === "AbortError") return;
    if (e instanceof DOMException && e.name === "NotAllowedError") { this.set({ isPlaying: false }); return; }
    this.failures += 1;
    if (this.failures >= 3) {
      this.set({ error: "Songs keep failing to play. Check the connection to your server.", isPlaying: false, isBuffering: false });
      return;
    }
    // Skip a song that can't be played, like the iOS app does.
    if (this.nextIndex(this.state.index) !== null) this.next();
    else this.set({ isPlaying: false, isBuffering: false, error: "Couldn't play this song." });
  }

  private tick() {
    const t = this.a.currentTime;
    this.set({ currentTime: t, isBuffering: false });
    const now = Date.now();
    if (now - this.lastReport > 10_000) { this.lastReport = now; this.reportProgress(this.a.paused); }
    if (now - this.lastSave > 5_000) { this.lastSave = now; this.save(); }
    if ("mediaSession" in navigator && navigator.mediaSession.setPositionState && Number.isFinite(this.a.duration)) {
      try { navigator.mediaSession.setPositionState({ duration: this.a.duration, position: Math.min(t, this.a.duration), playbackRate: 1 }); } catch { /* ignore */ }
    }
  }

  /** Tell Jellyfin the current state right away (after a remote command), not at the next 10 s tick. */
  reportNow() { this.reportProgress(!this.state.isPlaying); }

  private reportProgress(paused: boolean) {
    const t = this.current;
    if (t) this.client?.reportProgress(t.id, Math.round(this.position() * 1e7), paused);
  }
  private reportStopped(id: string) { this.client?.reportStopped(id, Math.round(this.position() * 1e7)); }

  private save() {
    const s = this.state;
    if (!s.queue.length) return;
    const saved: Saved = {
      queue: s.queue, original: this.original, index: s.index, position: this.position(),
      shuffle: s.shuffle, repeatMode: s.repeatMode, userCount: s.userCount, contextName: s.contextName,
    };
    try { localStorage.setItem(SAVE_KEY, JSON.stringify(saved)); } catch { /* full */ }
    if (!s.hasSaved || s.savedTitle !== this.current?.title) this.set({ hasSaved: true, savedTitle: this.current?.title });
  }

  private readSaved(): Saved | null {
    try { const raw = localStorage.getItem(SAVE_KEY); return raw ? (JSON.parse(raw) as Saved) : null; } catch { return null; }
  }

  // Android: native playback

  private nativeItem(t: Track): NativeItem {
    return {
      id: t.id, src: this.client!.streamURL(t.id), title: t.title, artist: t.artist, album: t.album,
      artwork: this.client!.imageURL(t.imageItemId, 512),
    };
  }

  /** The songs after the current one, in play order (wrapping round when repeating the queue). */
  private upcomingTracks(limit = 40): Track[] {
    const s = this.state;
    const out: Track[] = [];
    let i = s.index;
    while (out.length < limit) {
      if (i + 1 < s.queue.length) i += 1;
      else if (s.repeatMode === "all" && s.queue.length > 1) i = 0;
      else break;
      if (i === s.index) break;
      out.push(s.queue[i]);
    }
    return out;
  }

  /** Tell the native player what's coming up (batched, since queue edits often come in bursts). */
  private pushUpcoming() {
    if (!this.nativeLoaded || !this.client) return;
    if (this.upcomingTimer) clearTimeout(this.upcomingTimer);
    this.upcomingTimer = window.setTimeout(() => {
      this.upcomingTimer = null;
      native.upcoming(this.upcomingTracks().map((t) => this.nativeItem(t)));
    }, 120);
  }

  private setupNative() {
    native.on<NativeState>("state", (p) => {
      if (!this.nativeLoaded) return;
      const wasPlaying = this.state.isPlaying;
      this.set({
        isPlaying: p.playing || (p.wantsToPlay && p.buffering),
        isBuffering: p.buffering,
        currentTime: p.position,
        duration: p.duration > 0 ? p.duration : this.state.duration,
      });
      if (p.playing) this.failures = 0;
      if (p.ended && wasPlaying) {
        if (this.reportedId) this.reportStopped(this.reportedId);
        this.reportedId = null;
        this.set({ isPlaying: false });
      }
      const now = Date.now();
      if (now - this.lastReport > 10_000) { this.lastReport = now; this.reportProgress(!p.playing); }
      if (now - this.lastSave > 5_000) { this.lastSave = now; this.save(); }
    });
    // The native player moved on to the next song by itself (song ended, or next on the lock screen).
    native.on<{ id: string; reason: string }>("advanced", ({ id, reason }) => {
      if (reason === "repeat") { this.trackDidChange(); return; }
      const s = this.state;
      if (s.queue[s.index]?.id === id) return;
      if (this.reportedId) this.reportStopped(this.reportedId);
      let n = s.index;
      let userCount = s.userCount;
      for (let step = 0; step < s.queue.length; step++) {
        if (n + 1 < s.queue.length) { n += 1; userCount = Math.max(0, userCount - 1); }
        else if (s.repeatMode === "all") { n = 0; userCount = 0; }
        else break;
        if (s.queue[n]?.id === id) {
          this.set({ index: n, userCount, currentTime: 0, duration: s.queue[n].duration ?? 0 });
          this.trackDidChange();
          this.pushUpcoming();
          return;
        }
      }
      // The queue changed under us; start over from the song after the current one.
      this.next();
    });
    native.on<{ name: string }>("action", ({ name }) => {
      if (name === "next") this.next();
      if (name === "previous") this.previous();
    });
    native.on<{ message: string }>("error", ({ message }) => this.fail(new Error(message)));
    native.volume(this.state.volume);
  }

  // Media keys, and the Windows / macOS "now playing" overlay

  private setupMediaSession() {
    if (!("mediaSession" in navigator)) return;
    const ms = navigator.mediaSession;
    const h = (a: MediaSessionAction, fn: MediaSessionActionHandler) => { try { ms.setActionHandler(a, fn); } catch { /* unsupported */ } };
    h("play", () => this.resume());
    h("pause", () => this.pause());
    h("nexttrack", () => this.next());
    h("previoustrack", () => this.previous());
    h("seekto", (d) => { if (d.seekTime !== undefined) this.seek(d.seekTime); });
    h("stop", () => this.pause());
  }

  private updateMediaSession() {
    if (!("mediaSession" in navigator)) return;
    const t = this.current;
    if (!t) return;
    const art = this.client?.imageURL(t.imageItemId, 512);
    navigator.mediaSession.metadata = new MediaMetadata({
      title: t.title, artist: t.artist, album: t.album ?? "",
      artwork: art ? [{ src: art, sizes: "512x512", type: "image/jpeg" }] : [],
    });
    navigator.mediaSession.playbackState = this.state.isPlaying ? "playing" : "paused";
  }
}

export const player = new Player();
