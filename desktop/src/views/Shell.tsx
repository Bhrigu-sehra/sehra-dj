import { useEffect, useMemo, useRef, useState } from "react";
import {
  ChevronLeft, ChevronRight, Home as HomeIcon, Library as LibraryIcon, ListMusic, Maximize2, Mic2, Pause, Play,
  Repeat, Repeat1, Search as SearchIcon, Settings, Shuffle, SkipBack, SkipForward, Volume1, Volume2, VolumeX, X, GripVertical, Heart, Inbox, Loader2, LogOut,
} from "lucide-react";
import { BaseItem, LyricLine } from "../api/jellyfin";
import { player, Track } from "../player/player";
import { useApp, useLoad, usePlayer } from "../state";
import { loadRequests } from "../api/requests";
import { Artwork } from "../ui/components";
import { THEMES, ThemeKind, formatTime } from "../ui/theme";

// Sidebar

export function Sidebar() {
  const { route, go, client, open, libraryVersion, setSettingsOpen, setRequestsOpen, admin, userName, requestsVersion } = useApp();
  const { data: lists } = useLoad(() => client!.playlists(), [client, libraryVersion], [] as BaseItem[]);
  const { data: waiting } = useLoad(
    async () => (admin ? (await loadRequests(client!, true, userName)).filter((r) => r.status === "waiting").length : 0),
    [client, admin, requestsVersion], 0);
  const nav = [
    { kind: "home" as const, label: "Home", icon: <HomeIcon size={20} /> },
    { kind: "search" as const, label: "Search", icon: <SearchIcon size={20} /> },
    { kind: "library" as const, label: "Library", icon: <LibraryIcon size={20} /> },
  ];
  return (
    <aside className="sidebar">
      <div className="brand">
        <img src="./icon.png" alt="" />
        <span>Sehra DJ</span>
      </div>
      <nav>
        {nav.map((n) => (
          <button key={n.kind} className={`nav-item ${route.kind === n.kind ? "on" : ""}`} onClick={() => go({ kind: n.kind })} title={n.label}>
            {n.icon}<span>{n.label}</span>
          </button>
        ))}
        <button className="nav-item" onClick={() => setRequestsOpen(true)} title="Song requests">
          <Inbox size={20} /><span>Requests</span>{waiting > 0 && <span className="nav-count">{waiting}</span>}
        </button>
      </nav>
      <div className="side-section">
        <div className="side-label">Playlists</div>
        <div className="side-lists">
          {lists.map((p) => (
            <button key={p.Id} className={`side-list ${route.kind === "playlist" && route.item.Id === p.Id ? "on" : ""}`} onClick={() => open(p)} title={p.Name}>
              <Artwork id={p.Id} size={80} className="side-art" icon={<ListMusic size={14} />} />
              <span>{p.Name}</span>
            </button>
          ))}
        </div>
      </div>
      <button className="nav-item settings" onClick={() => setSettingsOpen(true)} title="Settings"><Settings size={20} /><span>Settings</span></button>
    </aside>
  );
}

export function TopBar() {
  const { canBack, canForward, back, forward, go, route } = useApp();
  const phone = usePhone();
  if (phone) return canBack ? (
    <div className="topbar"><button className="round-btn" onClick={back} aria-label="Back"><ChevronLeft size={20} /></button></div>
  ) : <div className="topbar-space" />;
  return (
    <div className="topbar">
      <button className="round-btn" disabled={!canBack} onClick={back} aria-label="Back"><ChevronLeft size={20} /></button>
      <button className="round-btn" disabled={!canForward} onClick={forward} aria-label="Forward"><ChevronRight size={20} /></button>
      {route.kind !== "search" && (
        <button className="search-box fake" onClick={() => go({ kind: "search" })}>
          <SearchIcon size={16} /><span>Search your music</span><kbd>{navigator.userAgent.includes("Mac") ? "⌘" : "Ctrl"} K</kbd>
        </button>
      )}
    </div>
  );
}

// Bottom player bar

function VolumeIcon({ v }: { v: number }) {
  return v === 0 ? <VolumeX size={18} /> : v < 0.5 ? <Volume1 size={18} /> : <Volume2 size={18} />;
}

export function PlayerBar() {
  const st = usePlayer();
  const { setNowPlaying, queueOpen, setQueueOpen, lyricsOpen, setLyricsOpen, open, isFav, toggleFav, say, client } = useApp();
  const cur = st.queue[st.index];
  const [lastVol, setLastVol] = useState(0.8);
  const [curItem, setCurItem] = useState<BaseItem | null>(null);
  useEffect(() => {
    setCurItem(null);
    if (cur && client) client.item(cur.id).then((i) => setCurItem(i ?? null), () => {});
  }, [cur?.id, client]);
  if (!cur) return <div className="playerbar empty"><span className="muted">Pick something to play</span></div>;
  const favItem: BaseItem = curItem ?? { Id: cur.id, Type: "Audio" };
  const fav = isFav(favItem);

  return (
    <div className="playerbar">
      <div className="pb-left">
        <button className="pb-art" onClick={() => setNowPlaying(true)} aria-label="Open Now Playing">
          <Artwork id={cur.imageItemId} size={160} />
          <span className="pb-art-hover"><Maximize2 size={18} /></span>
        </button>
        <div className="pb-text">
          <div className="pb-title" onClick={() => setNowPlaying(true)}>{cur.title}</div>
          <div className="pb-artist">
            {cur.artistId ? <span className="link" onClick={() => open({ Id: cur.artistId!, Name: cur.artist, Type: "MusicArtist", ImageTags: { Primary: "" } })}>{cur.artist}</span> : cur.artist}
          </div>
        </div>
        <button className={`icon-btn ${fav ? "on" : ""}`} onClick={() => { toggleFav(favItem); say(fav ? "Removed from favourites" : "Added to favourites"); }} aria-label="Favourite">
          <Heart size={18} fill={fav ? "currentColor" : "none"} />
        </button>
      </div>
      <div className="pb-center">
        <div className="pb-controls">
          <button className={`icon-btn ${st.shuffle ? "on" : ""}`} onClick={() => player.toggleShuffle()} aria-label="Shuffle" title="Shuffle"><Shuffle size={18} /></button>
          <button className="icon-btn" onClick={() => player.previous()} aria-label="Previous" title="Previous"><SkipBack size={20} fill="currentColor" /></button>
          <button className="play-btn" onClick={() => player.togglePlayPause()} aria-label={st.isPlaying ? "Pause" : "Play"}>
            {st.isBuffering && st.isPlaying ? <Loader2 className="spin" size={20} /> : st.isPlaying ? <Pause size={20} fill="currentColor" /> : <Play size={20} fill="currentColor" />}
          </button>
          <button className="icon-btn" onClick={() => player.next()} aria-label="Next" title="Next"><SkipForward size={20} fill="currentColor" /></button>
          <button className={`icon-btn ${st.repeatMode !== "off" ? "on" : ""}`} onClick={() => player.cycleRepeat()} aria-label="Repeat" title="Repeat">
            {st.repeatMode === "one" ? <Repeat1 size={18} /> : <Repeat size={18} />}
          </button>
        </div>
        <div className="pb-progress">
          <span>{formatTime(st.currentTime)}</span>
          <Slider value={st.duration ? st.currentTime / st.duration : 0} onCommit={(p) => player.seek(p * st.duration)} label="Song position" />
          <span>{formatTime(st.duration)}</span>
        </div>
      </div>
      <div className="pb-right">
        <button className={`icon-btn ${lyricsOpen ? "on" : ""}`} onClick={() => { setLyricsOpen(!lyricsOpen); if (!lyricsOpen) setQueueOpen(true); }} aria-label="Lyrics" title="Lyrics"><Mic2 size={18} /></button>
        <button className={`icon-btn ${queueOpen ? "on" : ""}`} onClick={() => setQueueOpen(!queueOpen)} aria-label="Queue" title="Queue">
          <ListMusic size={18} />{st.userCount > 0 && <span className="badge">{st.userCount}</span>}
        </button>
        <div className="pb-volume">
          <button className="icon-btn" onClick={() => { if (st.volume > 0) { setLastVol(st.volume); player.setVolume(0); } else player.setVolume(lastVol || 0.8); }} aria-label="Mute">
            <VolumeIcon v={st.volume} />
          </button>
          <Slider value={st.volume} onChange={(v) => player.setVolume(v)} onCommit={(v) => player.setVolume(v)} label="Volume" />
        </div>
        <button className="icon-btn" onClick={() => setNowPlaying(true)} aria-label="Now Playing" title="Now Playing"><Maximize2 size={18} /></button>
      </div>
    </div>
  );
}

/** A thin slider that grows on hover, with drag and click to set. */
export function Slider({ value, onChange, onCommit, label }: { value: number; onChange?: (v: number) => void; onCommit: (v: number) => void; label: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const [drag, setDrag] = useState<number | null>(null);
  const at = (x: number) => { const r = ref.current!.getBoundingClientRect(); return Math.min(1, Math.max(0, (x - r.left) / r.width)); };
  const v = drag ?? (Number.isFinite(value) ? Math.min(1, Math.max(0, value)) : 0);
  return (
    <div ref={ref} className={`slider ${drag !== null ? "dragging" : ""}`} role="slider" aria-label={label} aria-valuenow={Math.round(v * 100)} tabIndex={0}
      onKeyDown={(e) => { if (e.key === "ArrowRight") onCommit(Math.min(1, v + 0.05)); if (e.key === "ArrowLeft") onCommit(Math.max(0, v - 0.05)); }}
      onPointerDown={(e) => { (e.target as HTMLElement).setPointerCapture(e.pointerId); const p = at(e.clientX); setDrag(p); onChange?.(p); }}
      onPointerMove={(e) => { if (drag !== null) { const p = at(e.clientX); setDrag(p); onChange?.(p); } }}
      onPointerUp={(e) => { if (drag !== null) { onCommit(at(e.clientX)); setDrag(null); } }}>
      <div className="slider-track"><div className="slider-fill" style={{ width: `${v * 100}%` }} /></div>
      <div className="slider-knob" style={{ left: `${v * 100}%` }} />
    </div>
  );
}

// Queue panel: now playing, "Next in queue" (songs you added) and "Next from ..." (the album or playlist)

export function QueuePanel({ onClose }: { onClose: () => void }) {
  const st = usePlayer();
  const { lyricsOpen, setLyricsOpen } = useApp();
  return (
    <aside className="side-panel">
      <div className="panel-tabs">
        <button className={!lyricsOpen ? "on" : ""} onClick={() => setLyricsOpen(false)}>Up next</button>
        <button className={lyricsOpen ? "on" : ""} onClick={() => setLyricsOpen(true)}>Lyrics</button>
        <span className="chips-gap" />
        <button className="icon-btn" onClick={onClose} aria-label="Close panel"><X size={18} /></button>
      </div>
      {lyricsOpen ? <Lyrics /> : <QueueList st={st} />}
    </aside>
  );
}

function QueueList({ st }: { st: ReturnType<typeof usePlayer> }) {
  const [dragFrom, setDragFrom] = useState<number | null>(null);
  const [dragOver, setDragOver] = useState<number | null>(null);
  const cur = st.queue[st.index];
  const userStart = st.index + 1;
  const userEnd = st.index + st.userCount;
  const user = st.queue.slice(userStart, userEnd + 1);
  const ctx = st.queue.slice(userEnd + 1);

  const row = (t: Track, qi: number) => (
    <div key={`${t.id}-${qi}`} className={`q-row ${dragOver === qi ? "drop" : ""}`} draggable
      onDragStart={() => setDragFrom(qi)} onDragOver={(e) => { e.preventDefault(); setDragOver(qi); }}
      onDragLeave={() => setDragOver((d) => (d === qi ? null : d))}
      onDrop={() => { if (dragFrom !== null) player.move(dragFrom, qi); setDragFrom(null); setDragOver(null); }}
      onDragEnd={() => { setDragFrom(null); setDragOver(null); }}
      onDoubleClick={() => player.jump(qi)}>
      <GripVertical size={14} className="grip" />
      <Artwork id={t.imageItemId} size={100} className="q-art" />
      <div className="q-text" onClick={() => player.jump(qi)}>
        <div className="q-title">{t.title}</div>
        <div className="q-artist">{t.artist}</div>
      </div>
      <button className="icon-btn q-remove" onClick={() => player.removeAt(qi)} aria-label={`Remove ${t.title}`}><X size={16} /></button>
    </div>
  );

  if (!cur) return <div className="panel-empty muted">Nothing playing yet.</div>;
  return (
    <div className="panel-scroll">
      <div className="q-head">Now playing</div>
      <div className="q-row now">
        <Artwork id={cur.imageItemId} size={100} className="q-art" />
        <div className="q-text"><div className="q-title">{cur.title}</div><div className="q-artist">{cur.artist}</div></div>
      </div>
      {user.length > 0 && (
        <>
          <div className="q-head">Next in queue <button className="link-btn" onClick={() => player.clearUserQueue()}>Clear</button></div>
          {user.map((t, i) => row(t, userStart + i))}
        </>
      )}
      {ctx.length > 0 && (
        <>
          <div className="q-head">Next from {st.contextName ?? "your music"} <button className="link-btn" onClick={() => player.clearUpNext()}>Clear all</button></div>
          {ctx.slice(0, 200).map((t, i) => row(t, userEnd + 1 + i))}
          {ctx.length > 200 && <div className="muted small center">and {ctx.length - 200} more</div>}
        </>
      )}
      {!user.length && !ctx.length && <p className="muted small pad">Nothing queued after this song. Right-click any song, or use ⋯ then Add to queue.</p>}
    </div>
  );
}

export function Lyrics({ big }: { big?: boolean }) {
  const st = usePlayer();
  const { client } = useApp();
  const cur = st.queue[st.index];
  const { data, loading } = useLoad(async () => (cur ? client!.lyrics(cur.id).catch(() => [] as LyricLine[]) : []), [cur?.id, client], [] as LyricLine[]);
  const synced = data.some((l) => l.Start !== undefined);
  const active = useMemo(() => {
    if (!synced) return -1;
    let a = -1;
    data.forEach((l, i) => { if ((l.Start ?? Infinity) / 1e7 <= st.currentTime + 0.2) a = i; });
    return a;
  }, [data, synced, st.currentTime]);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = box.current?.querySelector(`[data-i="${active}"]`) as HTMLElement | null;
    el?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [active]);

  if (!cur) return <div className="panel-empty muted">Nothing playing yet.</div>;
  if (loading) return <div className="panel-empty"><Loader2 className="spin" /></div>;
  if (!data.length) return <div className="panel-empty muted">No lyrics for this song. Jellyfin reads lyrics from .lrc files next to your music, or from tags.</div>;
  return (
    <div className={`panel-scroll lyrics ${big ? "big" : ""} ${synced ? "synced" : ""}`} ref={box}>
      {data.map((l, i) => (
        <p key={i} data-i={i} className={i === active ? "on" : i < active ? "past" : ""}
          onClick={() => synced && l.Start !== undefined && player.seek(l.Start / 1e7)}>{l.Text || " "}</p>
      ))}
    </div>
  );
}

// Settings

export function SettingsModal() {
  const { settingsOpen, setSettingsOpen, theme, setTheme, client, userName, signOut } = useApp();
  if (!settingsOpen) return null;
  const close = () => setSettingsOpen(false);
  return (
    <div className="modal-back" onMouseDown={(e) => e.target === e.currentTarget && close()}>
      <div className="modal wide">
        <div className="modal-head"><h3>Settings</h3><button className="icon-btn" onClick={close} aria-label="Close"><X size={20} /></button></div>
        <div className="modal-body">
          <div className="settings-label">Theme</div>
          <div className="theme-grid">
            {(Object.keys(THEMES) as ThemeKind[]).map((k) => {
              const t = THEMES[k];
              return (
                <button key={k} className={`theme-swatch ${theme === k ? "on" : ""}`} onClick={() => setTheme(k)}>
                  <span className="swatch" style={{ background: `linear-gradient(135deg, ${t.bg.join(", ")})` }}>
                    <span className="swatch-card" style={{ background: t.card }} />
                    <span className="swatch-dot" style={{ background: t.accent }} />
                  </span>
                  <span>{t.label}</span>
                </button>
              );
            })}
          </div>
          <div className="settings-label">Server</div>
          <div className="settings-row"><span className="muted">Address</span><span>{client?.baseURL}</span></div>
          <div className="settings-row"><span className="muted">Signed in as</span><span>{userName ?? "You"}</span></div>
          <div className="settings-label">Keyboard</div>
          <div className="keys">
            <span><kbd>Space</kbd> Play or pause</span>
            <span><kbd>{mod()}</kbd><kbd>→</kbd> Next song</span>
            <span><kbd>{mod()}</kbd><kbd>←</kbd> Previous song</span>
            <span><kbd>{mod()}</kbd><kbd>K</kbd> Search</span>
            <span><kbd>{mod()}</kbd><kbd>↑</kbd><kbd>↓</kbd> Volume</span>
            <span><kbd>Esc</kbd> Close Now Playing</span>
          </div>
          <button className="btn danger" onClick={signOut}><LogOut size={16} /> Sign out</button>
        </div>
      </div>
    </div>
  );
}

export const mod = () => (navigator.userAgent.includes("Mac") ? "⌘" : "Ctrl");

// Phone layout (Android): bottom tabs and a mini player instead of the sidebar and player bar.

export function usePhone() {
  const q = "(max-width: 640px)";
  const [phone, setPhone] = useState(() => window.matchMedia(q).matches);
  useEffect(() => {
    const m = window.matchMedia(q);
    const on = () => setPhone(m.matches);
    m.addEventListener("change", on);
    return () => m.removeEventListener("change", on);
  }, []);
  return phone;
}

export function TabBar() {
  const { route, go, setSettingsOpen, setRequestsOpen } = useApp();
  const tabs = [
    { kind: "home" as const, label: "Home", icon: <HomeIcon size={22} /> },
    { kind: "search" as const, label: "Search", icon: <SearchIcon size={22} /> },
    { kind: "library" as const, label: "Library", icon: <LibraryIcon size={22} /> },
  ];
  return (
    <nav className="tabbar">
      {tabs.map((t) => (
        <button key={t.kind} className={route.kind === t.kind ? "on" : ""} onClick={() => go({ kind: t.kind })}>
          {t.icon}<span>{t.label}</span>
        </button>
      ))}
      <button onClick={() => setRequestsOpen(true)}><Inbox size={22} /><span>Requests</span></button>
      <button onClick={() => setSettingsOpen(true)}><Settings size={22} /><span>Settings</span></button>
    </nav>
  );
}

export function MiniPlayer() {
  const st = usePlayer();
  const { setNowPlaying } = useApp();
  const cur = st.queue[st.index];
  if (!cur) return null;
  const p = st.duration ? Math.min(1, st.currentTime / st.duration) : 0;
  return (
    <div className="mini" onClick={() => setNowPlaying(true)}>
      <div className="mini-progress" style={{ width: `${p * 100}%` }} />
      <Artwork id={cur.imageItemId} size={120} className="mini-art" />
      <div className="mini-text">
        <div className="mini-title">{cur.title}</div>
        <div className="mini-artist">{cur.artist}</div>
      </div>
      <button className="mini-btn" onClick={(e) => { e.stopPropagation(); player.togglePlayPause(); }} aria-label={st.isPlaying ? "Pause" : "Play"}>
        {st.isBuffering && st.isPlaying ? <Loader2 className="spin" size={22} /> : st.isPlaying ? <Pause size={24} fill="currentColor" /> : <Play size={24} fill="currentColor" />}
      </button>
      <button className="mini-btn" onClick={(e) => { e.stopPropagation(); player.next(); }} aria-label="Next"><SkipForward size={22} fill="currentColor" /></button>
    </div>
  );
}
