import { useEffect, useRef } from "react";
import { player } from "./player/player";
import { useApp, usePlayer } from "./state";
import { PlaylistPicker, SongMenu, ToastView } from "./ui/components";
import { Login } from "./views/Login";
import { NowPlaying } from "./views/NowPlaying";
import { Artist, Collection, Home, Library, Search } from "./views/Pages";
import { RequestSongModal, RequestsModal } from "./views/Requests";
import { MiniPlayer, PlayerBar, QueuePanel, SettingsModal, Sidebar, TabBar, TopBar, usePhone } from "./views/Shell";
import { isAndroid } from "./player/native";

export function App() {
  const app = useApp();
  const st = usePlayer();
  const { client, route, nowPlaying, setNowPlaying, queueOpen, setQueueOpen, go } = app;
  const phone = usePhone();

  // Android's back button: close whatever is open on top, otherwise go back a page.
  // We keep one spare history entry so the back press comes to us instead of closing the app.
  const backRef = useRef<() => boolean>(() => false);
  backRef.current = () => {
    if (app.menu) { app.openMenu(null); return true; }
    if (app.settingsOpen) { app.setSettingsOpen(false); return true; }
    if (app.requestsOpen) { app.setRequestsOpen(false); return true; }
    if (app.playlistPicker) { app.pickPlaylist(null); return true; }
    if (nowPlaying) { setNowPlaying(false); return true; }
    if (queueOpen && phone) { setQueueOpen(false); return true; }
    if (app.canBack) { app.back(); return true; }
    return false;
  };
  useEffect(() => {
    if (!isAndroid) return;
    history.pushState({ sehra: 1 }, "");
    const onPop = () => {
      if (backRef.current()) history.pushState({ sehra: 1 }, "");
      else history.back();
    };
    window.addEventListener("popstate", onPop);
    return () => window.removeEventListener("popstate", onPop);
  }, []);

  // Keyboard shortcuts
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const typing = e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement;
      const mod = e.metaKey || e.ctrlKey;
      if (e.key === " " && !typing) { e.preventDefault(); player.togglePlayPause(); }
      else if (mod && e.key === "ArrowRight") { e.preventDefault(); player.next(); }
      else if (mod && e.key === "ArrowLeft") { e.preventDefault(); player.previous(); }
      else if (mod && e.key === "ArrowUp") { e.preventDefault(); player.setVolume(player.getState().volume + 0.05); }
      else if (mod && e.key === "ArrowDown") { e.preventDefault(); player.setVolume(player.getState().volume - 0.05); }
      else if (mod && (e.key === "k" || e.key === "f")) { e.preventDefault(); go({ kind: "search" }); }
      else if (e.key === "Escape" && nowPlaying) setNowPlaying(false);
      else if (e.altKey && e.key === "ArrowLeft") app.back();
      else if (e.altKey && e.key === "ArrowRight") app.forward();
    };
    const onMouse = (e: MouseEvent) => { if (e.button === 3) app.back(); if (e.button === 4) app.forward(); };
    window.addEventListener("keydown", onKey);
    window.addEventListener("mouseup", onMouse);
    return () => { window.removeEventListener("keydown", onKey); window.removeEventListener("mouseup", onMouse); };
  }, [go, nowPlaying, setNowPlaying, app]);

  // Show the current song in the window title.
  useEffect(() => {
    const cur = st.queue[st.index];
    document.title = cur ? `${cur.title} · ${cur.artist}` : "Sehra DJ";
  }, [st.queue, st.index]);

  if (!client) return <div className="app-bg"><Login /><ToastView /></div>;

  const page = (() => {
    switch (route.kind) {
      case "home": return <Home />;
      case "search": return <Search q={route.q} />;
      case "library": return <Library />;
      case "album":
      case "playlist": return <Collection key={route.item.Id} item={route.item} />;
      case "artist": return <Artist key={route.item.Id} item={route.item} />;
    }
  })();

  return (
    <div className="app-bg">
      <div className={`shell ${queueOpen ? "queue-open" : ""} ${phone ? "phone" : ""}`}>
        {!phone && <Sidebar />}
        <main className="main" onMouseDown={() => { if (queueOpen && window.matchMedia("(max-width: 1180px)").matches) setQueueOpen(false); }}>
          <TopBar />
          <div className="main-scroll">{page}</div>
        </main>
        {queueOpen && <div className="panel-dock"><QueuePanel onClose={() => setQueueOpen(false)} /></div>}
        {phone ? <><MiniPlayer /><TabBar /></> : <PlayerBar />}
      </div>
      {nowPlaying && <NowPlaying />}
      <SongMenu />
      <PlaylistPicker />
      <SettingsModal />
      <RequestsModal />
      <RequestSongModal />
      <ToastView />
      {st.error && (
        <div className="modal-back"><div className="modal small">
          <div className="modal-head"><h3>Playback problem</h3></div>
          <div className="modal-body"><p>{st.error}</p><button className="btn primary" onClick={() => player.clearError()}>OK</button></div>
        </div></div>
      )}
    </div>
  );
}
