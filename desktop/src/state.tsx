import { startRemote, stopRemote } from "./api/remote";
import { createContext, useCallback, useContext, useEffect, useMemo, useState, useSyncExternalStore, ReactNode } from "react";
import { BaseItem, JellyfinClient } from "./api/jellyfin";
import { player, PlayerState } from "./player/player";
import { searchIndex } from "./api/searchIndex";
import { applyTheme, ThemeKind } from "./ui/theme";

// Session: server address and user id in localStorage, token too (the desktop app's own storage).

interface Saved { server: string; userId: string; token: string; userName?: string }
const SESSION_KEY = "sehra.session";

function deviceId() {
  let id = localStorage.getItem("sehra.deviceId");
  if (!id) { id = crypto.randomUUID(); localStorage.setItem("sehra.deviceId", id); }
  return id;
}

function loadClient(): { client: JellyfinClient | null; userName?: string } {
  try {
    const s = JSON.parse(localStorage.getItem(SESSION_KEY) ?? "null") as Saved | null;
    if (s?.server && s.token && s.userId) return { client: new JellyfinClient(s.server, deviceId(), s.token, s.userId), userName: s.userName };
  } catch { /* ignore */ }
  return { client: null };
}

// Simple history-based router: a stack of pages with back and forward.

export type Route =
  | { kind: "home" }
  | { kind: "search"; q?: string }
  | { kind: "library" }
  | { kind: "album"; item: BaseItem }
  | { kind: "playlist"; item: BaseItem }
  | { kind: "artist"; item: BaseItem };

export function routeFor(item: BaseItem): Route | null {
  if (item.Type === "MusicAlbum") return { kind: "album", item };
  if (item.Type === "Playlist") return { kind: "playlist", item };
  if (item.Type === "MusicArtist") return { kind: "artist", item };
  return null;
}

export interface Toast { id: number; text: string; action?: { label: string; run: () => void } }

export interface MenuRequest { item: BaseItem; x: number; y: number }

interface AppCtx {
  client: JellyfinClient | null;
  userName?: string;
  signedIn: (c: JellyfinClient, userName?: string) => void;
  signOut: () => void;

  theme: ThemeKind;
  setTheme: (t: ThemeKind) => void;

  route: Route;
  canBack: boolean;
  canForward: boolean;
  go: (r: Route) => void;
  open: (item: BaseItem) => void;
  back: () => void;
  forward: () => void;

  toast: Toast | null;
  say: (text: string, action?: Toast["action"]) => void;

  menu: MenuRequest | null;
  openMenu: (m: MenuRequest | null) => void;
  playlistPicker: BaseItem | null;
  pickPlaylist: (i: BaseItem | null) => void;

  nowPlaying: boolean;
  setNowPlaying: (v: boolean) => void;
  queueOpen: boolean;
  setQueueOpen: (v: boolean) => void;
  lyricsOpen: boolean;
  setLyricsOpen: (v: boolean) => void;
  settingsOpen: boolean;
  setSettingsOpen: (v: boolean) => void;

  favs: Record<string, boolean>;
  isFav: (i: BaseItem) => boolean;
  toggleFav: (i: BaseItem) => void;
  libraryVersion: number;
  bumpLibrary: () => void;

  admin: boolean;
  requestDraft: string | null;
  setRequestDraft: (song: string | null) => void;
  requestsOpen: boolean;
  setRequestsOpen: (v: boolean) => void;
  requestsVersion: number;
  bumpRequests: () => void;
}

const Ctx = createContext<AppCtx>(null as unknown as AppCtx);
export const useApp = () => useContext(Ctx);

export function usePlayer(): PlayerState {
  return useSyncExternalStore(player.subscribe, player.getState);
}

export function AppProvider({ children }: { children: ReactNode }) {
  const initial = useMemo(loadClient, []);
  const [client, setClient] = useState<JellyfinClient | null>(initial.client);
  const [userName, setUserName] = useState(initial.userName);
  const [theme, setThemeState] = useState<ThemeKind>(() => (localStorage.getItem("sehra.theme") as ThemeKind) || "aurora");
  const [hist, setHist] = useState<{ stack: Route[]; at: number }>({ stack: [{ kind: "home" }], at: 0 });
  const [toast, setToast] = useState<Toast | null>(null);
  const [menu, openMenu] = useState<MenuRequest | null>(null);
  const [playlistPicker, pickPlaylist] = useState<BaseItem | null>(null);
  const [nowPlaying, setNowPlaying] = useState(false);
  const [queueOpen, setQueueOpenState] = useState(() => localStorage.getItem("sehra.queueOpen") !== "false" && !window.matchMedia("(max-width: 1180px)").matches);
  const [lyricsOpen, setLyricsOpen] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [favs, setFavs] = useState<Record<string, boolean>>({});
  const [libraryVersion, setLibraryVersion] = useState(0);
  const [admin, setAdmin] = useState(false);
  const [requestDraft, setRequestDraft] = useState<string | null>(null);
  const [requestsOpen, setRequestsOpen] = useState(false);
  const [requestsVersion, setRequestsVersion] = useState(0);

  useEffect(() => {
    setAdmin(false);
    if (!client) return;
    client.isAdmin().then(setAdmin, () => setAdmin(false));
    searchIndex.warm(client).catch(() => { /* search falls back to the server */ });
  }, [client]);

  useEffect(() => { player.client = client; }, [client]);
  // Let Jellyfin, and the Sehra voice assistant through it, play, pause and skip on this app.
  useEffect(() => {
    if (!client) return;
    client.volumeLevel = Math.round(player.getState().volume * 100);
    startRemote(client);
    return () => stopRemote();
  }, [client]);
  useEffect(() => { applyTheme(theme); localStorage.setItem("sehra.theme", theme); }, [theme]);

  const signedIn = useCallback((c: JellyfinClient, name?: string) => {
    localStorage.setItem(SESSION_KEY, JSON.stringify({ server: c.baseURL, userId: c.userId, token: c.token, userName: name }));
    player.client = c;
    setClient(c);
    setUserName(name);
    setHist({ stack: [{ kind: "home" }], at: 0 });
  }, []);

  const signOut = useCallback(() => {
    client?.signOut();
    player.stopAndClear();
    localStorage.removeItem(SESSION_KEY);
    setClient(null);
    setSettingsOpen(false);
  }, [client]);

  const go = useCallback((r: Route) => {
    setHist((h) => ({ stack: [...h.stack.slice(0, h.at + 1), r], at: h.at + 1 }));
    setNowPlaying(false);
    document.querySelector(".main-scroll")?.scrollTo({ top: 0 });
  }, []);
  const open = useCallback((item: BaseItem) => { const r = routeFor(item); if (r) go(r); }, [go]);
  const back = useCallback(() => setHist((h) => ({ ...h, at: Math.max(0, h.at - 1) })), []);
  const forward = useCallback(() => setHist((h) => ({ ...h, at: Math.min(h.stack.length - 1, h.at + 1) })), []);

  const say = useCallback((text: string, action?: Toast["action"]) => {
    const t = { id: Date.now(), text, action };
    setToast(t);
    setTimeout(() => setToast((cur) => (cur?.id === t.id ? null : cur)), action ? 3500 : 2200);
  }, []);

  const setQueueOpen = useCallback((v: boolean) => { setQueueOpenState(v); localStorage.setItem("sehra.queueOpen", String(v)); }, []);

  const isFav = useCallback((i: BaseItem) => favs[i.Id] ?? i.UserData?.IsFavorite ?? false, [favs]);
  const toggleFav = useCallback((i: BaseItem) => {
    const next = !(favs[i.Id] ?? i.UserData?.IsFavorite ?? false);
    setFavs((f) => ({ ...f, [i.Id]: next }));
    client?.setFavorite(i.Id, next).catch(() => {
      setFavs((f) => ({ ...f, [i.Id]: !next }));
      say("Couldn't update favourites");
    });
  }, [favs, client, say]);

  const value: AppCtx = {
    client, userName, signedIn, signOut,
    theme, setTheme: setThemeState,
    route: hist.stack[hist.at], canBack: hist.at > 0, canForward: hist.at < hist.stack.length - 1,
    go, open, back, forward,
    toast, say, menu, openMenu, playlistPicker, pickPlaylist,
    nowPlaying, setNowPlaying, queueOpen, setQueueOpen, lyricsOpen, setLyricsOpen, settingsOpen, setSettingsOpen,
    favs, isFav, toggleFav, libraryVersion, bumpLibrary: () => setLibraryVersion((v) => v + 1),
    admin, requestDraft, setRequestDraft, requestsOpen, setRequestsOpen,
    requestsVersion, bumpRequests: () => setRequestsVersion((v) => v + 1),
  };
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

/** Load data for a page, with loading and error state, re-running when deps change. */
export function useLoad<T>(fn: () => Promise<T>, deps: unknown[], initial: T) {
  const [data, setData] = useState<T>(initial);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [n, setN] = useState(0);
  useEffect(() => {
    let alive = true;
    setLoading(true);
    setError(null);
    fn().then(
      (d) => { if (alive) { setData(d); setLoading(false); } },
      (e) => { if (alive) { setError(friendlyError(e)); setLoading(false); } },
    );
    return () => { alive = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [...deps, n]);
  return { data, setData, loading, error, retry: () => setN((x) => x + 1) };
}

export function friendlyError(e: unknown): string {
  if (e instanceof Error) {
    if (/fetch|network|connect|Load failed|timed out/i.test(e.message)) return "Can't reach your Jellyfin server. Check that it's on and you're on the same network or Tailscale.";
    return e.message;
  }
  return String(e);
}
