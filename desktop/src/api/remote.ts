// Remote control through Jellyfin's session socket.
//
// The app tells Jellyfin it can be controlled, then keeps a WebSocket open to the server. Anything
// that can talk to Jellyfin (the Jellyfin web app's "Play on" menu, or the Sehra voice assistant on
// the NAS) can then send it Play, Pause, Next, Previous, Seek and volume commands.
//
// Inside the desktop app the socket goes through Tauri's WebSocket plugin (the window's own
// WebSocket can be blocked from talking to a plain http:// server). In a browser it uses the normal one.

import { BaseItem, JellyfinClient, isTauri } from "./jellyfin";
import { player, toTrack } from "../player/player";

interface Sock { send(text: string): void; close(): void }
interface Msg { MessageType?: string; Data?: any }

let active: { stop(): void } | null = null;

export function stopRemote() {
  active?.stop();
  active = null;
}

export function startRemote(client: JellyfinClient) {
  stopRemote();
  let stopped = false;
  let sock: Sock | null = null;
  let keepAlive: number | null = null;
  let retry: number | null = null;
  let backoff = 3000;

  const clearTimers = () => {
    if (keepAlive !== null) { clearInterval(keepAlive); keepAlive = null; }
    if (retry !== null) { clearTimeout(retry); retry = null; }
  };

  const reconnect = () => {
    sock = null;
    if (stopped) return;
    if (keepAlive !== null) { clearInterval(keepAlive); keepAlive = null; }
    retry = window.setTimeout(connect, backoff);
    backoff = Math.min(backoff * 2, 60_000);
  };

  const onText = (text: string) => {
    let m: Msg;
    try { m = JSON.parse(text); } catch { return; }
    if (m.MessageType === "ForceKeepAlive") {
      const every = Math.max(5, Number(m.Data) || 60) * 500; // half the server's timeout, in ms
      if (keepAlive !== null) clearInterval(keepAlive);
      keepAlive = window.setInterval(() => { try { sock?.send(JSON.stringify({ MessageType: "KeepAlive" })); } catch { /* reconnects */ } }, every);
      return;
    }
    handle(client, m).catch((e) => console.warn("remote command failed", e));
  };

  const connect = async () => {
    retry = null;
    if (stopped) return;
    try {
      const url = client.socketURL();
      if (isTauri) {
        const WS = (await import("@tauri-apps/plugin-websocket")).default;
        const ws = await WS.connect(url);
        ws.addListener((msg: any) => {
          if (msg?.type === "Text") onText(String(msg.data));
          else if (msg?.type === "Close") reconnect();
        });
        sock = { send: (t) => { ws.send(t).catch(() => reconnect()); }, close: () => { ws.disconnect().catch(() => {}); } };
      } else {
        const ws = new WebSocket(url);
        await new Promise<void>((ok, fail) => { ws.onopen = () => ok(); ws.onerror = () => fail(new Error("socket error")); });
        ws.onmessage = (e) => onText(String(e.data));
        ws.onclose = () => reconnect();
        sock = { send: (t) => ws.send(t), close: () => ws.close() };
      }
      if (stopped) { sock.close(); return; }
      backoff = 3000;
      sock.send(JSON.stringify({ MessageType: "KeepAlive" }));
      await client.postCapabilities();
    } catch (e) {
      console.warn("remote control socket failed, retrying", e);
      reconnect();
    }
  };

  // Keep the volume Jellyfin sees in step with the app's own slider too.
  const unsubscribe = player.subscribe(() => {
    const v = player.getState().volume;
    client.volumeLevel = Math.round(v * 100);
    client.isMuted = v === 0;
  });

  connect();
  active = {
    stop() {
      stopped = true;
      unsubscribe();
      clearTimers();
      try { sock?.close(); } catch { /* ignore */ }
      sock = null;
    },
  };
}

let volumeBeforeMute = 0.8;

async function handle(client: JellyfinClient, m: Msg) {
  const d = m.Data || {};
  switch (m.MessageType) {
    case "Play": {
      const ids: string[] = d.ItemIds || [];
      if (!ids.length) return;
      const items = await expand(client, ids);
      const cmd = String(d.PlayCommand || "PlayNow");
      if (cmd === "PlayNext") { [...items].reverse().forEach((i) => player.addNext(toTrack(i))); }
      else if (cmd === "PlayLast") { items.forEach((i) => player.addToQueue(toTrack(i))); }
      else { player.playItems(items, Number(d.StartIndex) || 0, cmd === "PlayShuffle", "Sehra"); }
      break;
    }
    case "Playstate": {
      const c = String(d.Command || "");
      if (c === "Pause" || c === "Stop") player.pause();
      else if (c === "Unpause") player.resume();
      else if (c === "PlayPause") player.togglePlayPause();
      else if (c === "NextTrack") player.next();
      else if (c === "PreviousTrack") player.previous();
      else if (c === "Seek" && d.SeekPositionTicks != null) player.seek(Number(d.SeekPositionTicks) / 1e7);
      break;
    }
    case "GeneralCommand": {
      const name = String(d.Name || "");
      const vol = player.getState().volume;
      if (name === "SetVolume") player.setVolume(Number(d.Arguments?.Volume ?? 80) / 100);
      else if (name === "VolumeUp") player.setVolume(vol + 0.1);
      else if (name === "VolumeDown") player.setVolume(vol - 0.1);
      else if (name === "Mute" || (name === "ToggleMute" && vol > 0)) { if (vol > 0) volumeBeforeMute = vol; player.setVolume(0); }
      else if (name === "Unmute" || name === "ToggleMute") player.setVolume(volumeBeforeMute || 0.8);
      else return;
      break;
    }
    default:
      return;
  }
  const s = player.getState();
  client.volumeLevel = Math.round(s.volume * 100);
  client.isMuted = s.volume === 0;
  setTimeout(() => player.reportNow(), 300);
}

/** Songs to play for the ids sent: songs stay as they are, albums and playlists become their songs. */
async function expand(client: JellyfinClient, ids: string[]): Promise<BaseItem[]> {
  const found = await client.items({ Ids: ids.join(",") });
  const byId = new Map(found.map((i) => [i.Id, i]));
  const out: BaseItem[] = [];
  for (const id of ids) {
    const it = byId.get(id);
    if (!it) continue;
    if (!it.Type || it.Type === "Audio") { out.push(it); continue; }
    if (it.Type === "MusicArtist") {
      out.push(...await client.items({ ArtistIds: id, IncludeItemTypes: "Audio", SortBy: "Random", Limit: 100 }));
    } else {
      out.push(...await client.items({ ParentId: id, IncludeItemTypes: "Audio", SortBy: "ParentIndexNumber,IndexNumber,SortName" }));
    }
  }
  return out;
}
