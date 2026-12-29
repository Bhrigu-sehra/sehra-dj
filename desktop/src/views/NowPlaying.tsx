import { useEffect, useMemo, useRef, useState } from "react";
import { ChevronDown, Heart, ListMusic, Pause, Play, Repeat, Repeat1, Shuffle, SkipBack, SkipForward, Volume1, Volume2, Loader2 } from "lucide-react";
import { BaseItem } from "../api/jellyfin";
import { player } from "../player/player";
import { useApp, usePlayer } from "../state";
import { Artwork } from "../ui/components";
import { formatTime } from "../ui/theme";
import { Lyrics, QueuePanel } from "./Shell";

// "Soft dial", the same design as the iOS Now Playing screen: round artwork inside a 270 degree
// volume arc, a waveform scrubber, a gradient play button and a dark pill with repeat, favourite and shuffle.
// On a wide window, lyrics or the queue sit beside it.

const PURPLE = "#A43BF0";
const BLUE = "#3B5BFF";

export function NowPlaying() {
  const st = usePlayer();
  const { setNowPlaying, client, open, isFav, toggleFav, setLyricsOpen, lyricsOpen } = useApp();
  const cur = st.queue[st.index];
  const [toast, setToast] = useState<string | null>(null);
  const [side, setSide] = useState<"lyrics" | "queue" | null>(window.innerWidth < 960 ? null : lyricsOpen ? "lyrics" : "queue");
  const [curItem, setCurItem] = useState<BaseItem | null>(null);

  useEffect(() => {
    setCurItem(null);
    if (cur && client) client.item(cur.id).then((i) => setCurItem(i ?? null), () => {});
  }, [cur?.id, client]);

  const say = (t: string) => { setToast(t); setTimeout(() => setToast((c) => (c === t ? null : c)), 1600); };
  const fav = curItem ? isFav(curItem) : false;

  if (!cur) return (
    <div className="np"><div className="np-empty">Nothing playing<button className="btn" onClick={() => setNowPlaying(false)}>Close</button></div></div>
  );

  return (
    <div className="np">
      <div className="np-bg" style={{ backgroundImage: client?.imageURL(cur.imageItemId, 300) ? `url("${client.imageURL(cur.imageItemId, 300)}")` : undefined }} />
      <div className={`np-layout ${side ? "with-side" : ""}`}>
        <div className="np-main">
          <div className="np-top">
            <button className="soft-btn" onClick={() => setNowPlaying(false)} aria-label="Close"><ChevronDown size={20} /></button>
            <div className="np-pill">Now Playing</div>
            <div className="np-top-right">
              <button className={`soft-btn ${side === "lyrics" ? "on" : ""}`} onClick={() => { const v = side === "lyrics" ? null : "lyrics"; setSide(v); setLyricsOpen(v === "lyrics"); }} aria-label="Lyrics" title="Lyrics">
                <span className="soft-text">Lyrics</span>
              </button>
              <button className={`soft-btn ${side === "queue" ? "on" : ""}`} onClick={() => setSide(side === "queue" ? null : "queue")} aria-label="Up next" title="Up next"><ListMusic size={20} /></button>
            </div>
          </div>

          <div className="np-center">
            <VolumeDial volume={st.volume} artId={cur.imageItemId} />
            <div className="np-titles">
              <h1>{cur.title}</h1>
              <div className="np-artist">
                {cur.artistId ? <span className="link" onClick={() => open({ Id: cur.artistId!, Name: cur.artist, Type: "MusicArtist", ImageTags: { Primary: "" } })}>{cur.artist}</span> : cur.artist}
                {cur.album && cur.albumId && <> · <span className="link" onClick={() => open({ Id: cur.albumId!, Name: cur.album, Type: "MusicAlbum" })}>{cur.album}</span></>}
              </div>
            </div>
            <Waveform seed={cur.id} progress={st.duration ? st.currentTime / st.duration : 0} duration={st.duration} />
            <div className="np-times"><span className="np-now">{formatTime(st.currentTime)}</span><span>{formatTime(st.duration)}</span></div>
            <div className="np-transport">
              <button className="soft-circle" onClick={() => player.previous()} aria-label="Previous"><SkipBack size={20} fill="currentColor" /></button>
              <button className="np-play" onClick={() => player.togglePlayPause()} aria-label={st.isPlaying ? "Pause" : "Play"}>
                {st.isBuffering && st.isPlaying ? <Loader2 className="spin" size={28} /> : st.isPlaying ? <Pause size={30} fill="currentColor" /> : <Play size={30} fill="currentColor" />}
              </button>
              <button className="soft-circle" onClick={() => player.next()} aria-label="Next"><SkipForward size={20} fill="currentColor" /></button>
            </div>
          </div>

          <div className="np-bottom">
            {toast && <div className="np-toast">{toast}</div>}
            <div className="np-bar">
              <button className={st.repeatMode !== "off" ? "on" : ""} aria-label="Repeat"
                onClick={() => { player.cycleRepeat(); const m = player.getState().repeatMode; say(m === "off" ? "Repeat off" : m === "all" ? "Repeating the queue" : "Repeating this song"); }}>
                {st.repeatMode === "one" ? <Repeat1 size={20} /> : <Repeat size={20} />}
              </button>
              <button className="on" aria-label="Favourite" disabled={!curItem}
                onClick={() => { if (curItem) { toggleFav(curItem); say(fav ? "Removed from favourites" : "Added to favourites"); } }}>
                <Heart size={22} fill={fav ? "currentColor" : "none"} />
              </button>
              <button className={st.shuffle ? "on" : ""} aria-label="Shuffle"
                onClick={() => { player.toggleShuffle(); say(player.getState().shuffle ? "Shuffle on" : "Shuffle off"); }}>
                <Shuffle size={20} />
              </button>
            </div>
          </div>
        </div>
        {side === "lyrics" && <div className="np-side glass"><div className="np-side-head">Lyrics</div><Lyrics big /></div>}
        {side === "queue" && <div className="np-side glass np-queue"><QueuePanel onClose={() => setSide(null)} /></div>}
      </div>
    </div>
  );
}

/** Round artwork with a 270 degree arc around it that sets the volume. Drag the ring or use the scroll wheel. */
function VolumeDial({ volume, artId }: { volume: number; artId?: string }) {
  const ref = useRef<SVGSVGElement>(null);
  const [dragging, setDragging] = useState(false);
  const S = 300, C = S / 2, R = S / 2 - 14;
  const START = 135, SWEEP = 270;
  const pt = (deg: number) => { const r = (deg * Math.PI) / 180; return [C + R * Math.cos(r), C + R * Math.sin(r)]; };
  const arc = (from: number, sweep: number) => {
    if (sweep <= 0.01) return "";
    const [x1, y1] = pt(from); const [x2, y2] = pt(from + sweep);
    return `M ${x1} ${y1} A ${R} ${R} 0 ${sweep > 180 ? 1 : 0} 1 ${x2} ${y2}`;
  };
  const [kx, ky] = pt(START + SWEEP * volume);

  const setFrom = (clientX: number, clientY: number, force = false) => {
    const r = ref.current!.getBoundingClientRect();
    const x = ((clientX - r.left) / r.width) * S - C;
    const y = ((clientY - r.top) / r.height) * S - C;
    if (!force && Math.hypot(x, y) < S * 0.36) return false; // ignore clicks on the artwork itself
    let deg = (Math.atan2(y, x) * 180) / Math.PI;
    if (deg < 0) deg += 360;
    let rel = deg - START;
    if (rel < 0) rel += 360;
    if (rel > SWEEP) rel = rel > SWEEP + (360 - SWEEP) / 2 ? 0 : SWEEP;
    player.setVolume(rel / SWEEP);
    return true;
  };

  return (
    <div className="dial" onWheel={(e) => player.setVolume(volume - Math.sign(e.deltaY) * 0.04)}>
      <svg ref={ref} className="dial-svg" viewBox={`0 0 ${S} ${S}`} role="slider" aria-label="Volume" aria-valuenow={Math.round(volume * 100)} tabIndex={0}
        onKeyDown={(e) => { if (e.key === "ArrowUp" || e.key === "ArrowRight") player.setVolume(volume + 0.05); if (e.key === "ArrowDown" || e.key === "ArrowLeft") player.setVolume(volume - 0.05); }}
        onPointerDown={(e) => { if (setFrom(e.clientX, e.clientY)) { setDragging(true); (e.target as Element).setPointerCapture?.(e.pointerId); } }}
        onPointerMove={(e) => dragging && setFrom(e.clientX, e.clientY, true)}
        onPointerUp={() => setDragging(false)}>
        <defs>
          <linearGradient id="dialGrad" x1="0" y1="1" x2="1" y2="0">
            <stop offset="0" stopColor={BLUE} /><stop offset="1" stopColor={PURPLE} />
          </linearGradient>
        </defs>
        <path d={arc(START, SWEEP)} className="dial-track" strokeWidth="8" strokeLinecap="round" fill="none" />
        <path d={arc(START, SWEEP * volume)} stroke="url(#dialGrad)" strokeWidth="8" strokeLinecap="round" fill="none" />
        <circle cx={kx} cy={ky} r="11" fill="#fff" stroke={PURPLE} strokeWidth="3" className="dial-knob" />
      </svg>
      <div className="dial-art"><Artwork id={artId} size={700} round /></div>
      <Volume1 className="dial-ic left" size={14} />
      <Volume2 className="dial-ic right" size={14} />
      <div className={`dial-readout ${dragging ? "show" : ""}`}>{Math.round(volume * 100)}%</div>
    </div>
  );
}

/** A waveform-looking scrubber. Bar heights are a stable pattern per song (Jellyfin has no waveform data). */
function Waveform({ seed, progress, duration }: { seed: string; progress: number; duration: number }) {
  const ref = useRef<HTMLDivElement>(null);
  const [drag, setDrag] = useState<number | null>(null);
  const [hover, setHover] = useState<number | null>(null);
  const bars = useMemo(() => {
    let h = 5381n;
    for (const ch of seed) h = (h * 33n + BigInt(ch.charCodeAt(0))) & 0xffffffffffffffffn;
    return Array.from({ length: 64 }, (_, i) => {
      h = (h * 6364136223846793005n + 1442695040888963407n) & 0xffffffffffffffffn;
      const noise = Number((h >> 33n) % 1000n) / 1000;
      const shape = Math.abs(Math.sin(i * 0.45)) * 0.5 + 0.25;
      return Math.min(1, Math.max(0.15, shape * 0.7 + noise * 0.45));
    });
  }, [seed]);
  const at = (x: number) => { const r = ref.current!.getBoundingClientRect(); return Math.min(1, Math.max(0, (x - r.left) / r.width)); };
  const p = drag ?? (Number.isFinite(progress) ? progress : 0);
  const color = (f: number) => {
    const t = f / Math.max(p, 0.01);
    return `rgb(${164 + (59 - 164) * t}, ${59 + (91 - 59) * t}, ${240 + (255 - 240) * t})`;
  };
  return (
    <div className="wave" ref={ref} role="slider" aria-label="Song position" aria-valuenow={Math.round(p * 100)} tabIndex={0}
      onKeyDown={(e) => { if (e.key === "ArrowRight") player.seek(player.getState().currentTime + 5); if (e.key === "ArrowLeft") player.seek(player.getState().currentTime - 5); }}
      onPointerDown={(e) => { (e.target as Element).setPointerCapture?.(e.pointerId); setDrag(at(e.clientX)); }}
      onPointerMove={(e) => { const v = at(e.clientX); setHover(v); if (drag !== null) setDrag(v); }}
      onPointerLeave={() => setHover(null)}
      onPointerUp={(e) => { if (drag !== null) { player.seek(at(e.clientX) * duration); setDrag(null); } }}>
      {bars.map((b, i) => {
        const f = i / bars.length;
        return <span key={i} style={{ height: `${b * 100}%`, background: f < p ? color(f) : undefined }} className={f < p ? "done" : ""} />;
      })}
      {hover !== null && duration > 0 && <div className="wave-tip" style={{ left: `${hover * 100}%` }}>{formatTime(hover * duration)}</div>}
    </div>
  );
}
