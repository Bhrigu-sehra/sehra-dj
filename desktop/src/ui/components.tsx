import { useEffect, useLayoutEffect, useRef, useState, ReactNode, MouseEvent } from "react";
import {
  AudioLines, Check, ChevronDown, Disc3, Heart, HeartOff, ListEnd, ListMusic, ListPlus, ListStart, Music,
  MoreHorizontal, Play, Plus, CirclePlus, CircleCheck, Radio, Shuffle, User, X, Loader2,
} from "lucide-react";
import { BaseItem, artistLine, artistStub, durationOf, firstArtist, imageItemId, title } from "../api/jellyfin";
import { player, toTrack } from "../player/player";
import { useApp, usePlayer, friendlyError } from "../state";
import { formatTime } from "./theme";

// Artwork

export function Artwork({ id, size = 300, round, className = "", icon }: { id?: string; size?: number; round?: boolean; className?: string; icon?: ReactNode }) {
  const { client } = useApp();
  const [failed, setFailed] = useState(false);
  const src = client?.imageURL(id, size);
  useEffect(() => setFailed(false), [src]);
  return (
    <div className={`art ${round ? "round" : ""} ${className}`}>
      {src && !failed ? (
        <img src={src} alt="" loading="lazy" draggable={false} onError={() => setFailed(true)} />
      ) : (
        <div className="art-fallback">{icon ?? <Music size={22} />}</div>
      )}
    </div>
  );
}

// Small bits

export function Loading() {
  return <div className="loading"><Loader2 className="spin" size={22} /></div>;
}

export function LoadingOrError({ loading, error, retry }: { loading: boolean; error: string | null; retry: () => void }) {
  if (error) return (
    <div className="error-box">
      <p>{error}</p>
      <button className="btn" onClick={retry}>Try again</button>
    </div>
  );
  if (loading) return <Loading />;
  return null;
}

export function Chip({ on, children, onClick, icon }: { on?: boolean; children: ReactNode; onClick?: () => void; icon?: ReactNode }) {
  return <button className={`chip ${on ? "on" : ""}`} onClick={onClick}>{icon}{children}</button>;
}

export function SectionHeader({ title, right }: { title: string; right?: ReactNode }) {
  return <div className="section-header"><h2>{title}</h2>{right}</div>;
}

export function PlayShuffle({ onPlay, onShuffle, disabled }: { onPlay: () => void; onShuffle: () => void; disabled?: boolean }) {
  return (
    <div className="play-shuffle">
      <button className="btn primary big" disabled={disabled} onClick={onPlay}><Play size={18} fill="currentColor" /> Play</button>
      <button className="btn big" disabled={disabled} onClick={onShuffle}><Shuffle size={18} /> Shuffle</button>
    </div>
  );
}

/** A dropdown for sort options, styled like a chip. */
export function Select<T extends string>({ value, options, onChange, icon }: { value: T; options: readonly T[]; onChange: (v: T) => void; icon?: ReactNode }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (e: globalThis.MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false); };
    window.addEventListener("mousedown", close);
    return () => window.removeEventListener("mousedown", close);
  }, [open]);
  return (
    <div className="select" ref={ref}>
      <button className="chip" onClick={() => setOpen(!open)}>{icon}{value}<ChevronDown size={14} /></button>
      {open && (
        <div className="popover select-pop">
          {options.map((o) => (
            <button key={o} className="menu-item" onClick={() => { onChange(o); setOpen(false); }}>
              <span className="menu-icon">{o === value && <Check size={16} />}</span>{o}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

// Tiles and shelves

export function Tile({ item, round }: { item: BaseItem; round?: boolean }) {
  const { open, client, say } = useApp();
  const isArtist = item.Type === "MusicArtist" || round;
  const sub = item.Type === "MusicAlbum" ? [item.AlbumArtist, item.ProductionYear].filter(Boolean).join(" · ")
    : item.Type === "Playlist" ? (item.ChildCount ? `${item.ChildCount} songs` : "Playlist")
    : item.Type === "MusicArtist" ? "Artist" : artistLine(item);

  const quickPlay = async (e: MouseEvent) => {
    e.stopPropagation();
    if (!client) return;
    try {
      const tracks = item.Type === "MusicAlbum" ? await client.albumTracks(item.Id)
        : item.Type === "Playlist" ? await client.playlistTracks(item.Id)
        : item.Type === "MusicArtist" ? await client.artistSongs(item.Id, "PlayCount,SortName", "Descending")
        : [item];
      player.playItems(tracks, 0, false, title(item));
    } catch (err) { say(friendlyError(err)); }
  };

  return (
    <div className={`tile ${isArtist ? "artist" : ""}`} onClick={() => open(item)} role="button" tabIndex={0}
      onKeyDown={(e) => e.key === "Enter" && open(item)}>
      <div className="tile-art">
        <Artwork id={imageItemId(item)} size={400} round={isArtist}
          icon={item.Type === "MusicArtist" ? <User size={34} /> : item.Type === "Playlist" ? <ListMusic size={34} /> : <Disc3 size={34} />} />
        <button className="tile-play" onClick={quickPlay} aria-label={`Play ${title(item)}`}><Play size={20} fill="currentColor" /></button>
      </div>
      <div className="tile-title">{title(item)}</div>
      <div className="tile-sub">{sub}</div>
    </div>
  );
}

export function Shelf({ title: t, items }: { title: string; items: BaseItem[] }) {
  if (!items.length) return null;
  return (
    <section className="shelf">
      <SectionHeader title={t} />
      <div className="shelf-row">{items.map((i) => <Tile key={i.Id} item={i} />)}</div>
    </section>
  );
}

export function Grid({ items, round }: { items: BaseItem[]; round?: boolean }) {
  return <div className="grid">{items.map((i) => <Tile key={i.Id} item={i} round={round} />)}</div>;
}

// Song rows: number or artwork, title and artist, album, duration, + (favourite) and ⋯

export function FavButton({ item }: { item: BaseItem }) {
  const { isFav, toggleFav, say } = useApp();
  const on = isFav(item);
  return (
    <button className={`icon-btn fav ${on ? "on" : ""}`} aria-label={on ? "Remove from favourites" : "Add to favourites"}
      title={on ? "Remove from favourites" : "Add to favourites"}
      onClick={(e) => { e.stopPropagation(); toggleFav(item); say(on ? "Removed from favourites" : "Added to favourites"); }}>
      {on ? <CircleCheck size={20} /> : <CirclePlus size={20} />}
    </button>
  );
}

export function TrackList({ items, numbered, ranked, start = 0, showAlbum = true, showArt = true, onPlay }: {
  items: BaseItem[]; numbered?: boolean; ranked?: boolean; start?: number; showAlbum?: boolean; showArt?: boolean;
  onPlay: (index: number) => void;
}) {
  return (
    <div className={`tracklist ${showAlbum ? "with-album" : ""}`}>
      {items.map((s, i) => (
        <TrackRow key={`${s.Id}-${i}`} item={s} index={i} number={numbered ? s.IndexNumber ?? i + 1 : ranked ? start + i + 1 : undefined}
          showArt={showArt} showAlbum={showAlbum} onPlay={() => onPlay(i)} />
      ))}
    </div>
  );
}

const SWIPE_TRIGGER = 80;

export function TrackRow({ item, number, showArt = true, showAlbum = true, onPlay }: {
  item: BaseItem; index?: number; number?: number; showArt?: boolean; showAlbum?: boolean; onPlay: () => void;
}) {
  const { openMenu, open, say, setQueueOpen } = useApp();
  const st = usePlayer();
  const isCurrent = st.queue[st.index]?.id === item.Id;
  const d = durationOf(item);
  const artist = firstArtist(item);
  const rowRef = useRef<HTMLDivElement>(null);
  const [swipe, setSwipe] = useState(0);
  const [settling, setSettling] = useState(false);
  const drag = useRef<{ x: number; y: number; active: boolean; id: number } | null>(null);
  const swiped = useRef(false);
  const wheel = useRef<{ dx: number; timer: number | null }>({ dx: 0, timer: null });

  const addToQueue = () => {
    player.addToQueue(toTrack(item));
    say("Added to queue", { label: "Open", run: () => setQueueOpen(true) });
  };
  const finish = (dx: number) => {
    if (dx > SWIPE_TRIGGER) addToQueue();
    setSettling(true);
    setSwipe(0);
    setTimeout(() => setSettling(false), 250);
  };

  // Two-finger swipe right on a trackpad (Mac and Windows precision touchpads).
  useEffect(() => {
    const el = rowRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (Math.abs(e.deltaX) <= Math.abs(e.deltaY) * 1.2 && wheel.current.dx === 0) return;
      e.preventDefault();
      const w = wheel.current;
      w.dx = Math.min(140, Math.max(0, w.dx - e.deltaX));
      setSettling(false);
      setSwipe(w.dx);
      if (w.timer) clearTimeout(w.timer);
      w.timer = window.setTimeout(() => { const dx = w.dx; w.dx = 0; w.timer = null; finish(dx); }, 140);
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [item.Id]);

  // Click and drag right with the mouse, like the swipe on the iPhone.
  const onPointerDown = (e: React.PointerEvent) => {
    if (e.button !== 0 || (e.target as HTMLElement).closest("button")) return;
    drag.current = { x: e.clientX, y: e.clientY, active: false, id: e.pointerId };
    swiped.current = false;
  };
  const onPointerMove = (e: React.PointerEvent) => {
    const g = drag.current;
    if (!g) return;
    const dx = e.clientX - g.x, dy = e.clientY - g.y;
    if (!g.active) {
      if (Math.abs(dy) > 10) { drag.current = null; return; }
      if (dx > 10 && dx > Math.abs(dy) * 1.5) { g.active = true; rowRef.current?.setPointerCapture(g.id); }
      else return;
    }
    swiped.current = true;
    setSettling(false);
    setSwipe(Math.min(140, Math.max(0, dx - 10)));
  };
  const onPointerUp = () => {
    const g = drag.current;
    drag.current = null;
    if (g?.active) finish(swipe);
  };
  const guard = (fn: () => void) => () => { if (swiped.current) { swiped.current = false; return; } fn(); };

  return (
    <div className={`track-wrap ${swipe > 4 ? "swiping" : ""}`}>
      <div className={`swipe-reveal ${swipe > SWIPE_TRIGGER ? "armed" : ""}`} style={{ opacity: swipe > 4 ? 1 : 0 }}>
        <ListPlus size={20} /><span>{swipe > SWIPE_TRIGGER ? "Release to add to queue" : "Add to queue"}</span>
      </div>
      <div ref={rowRef} className={`track ${isCurrent ? "current" : ""} ${settling ? "settling" : ""}`}
        style={swipe ? { transform: `translateX(${swipe}px)` } : undefined}
        onPointerDown={onPointerDown} onPointerMove={onPointerMove} onPointerUp={onPointerUp} onPointerCancel={onPointerUp}
        onDoubleClick={guard(onPlay)}
        onContextMenu={(e) => { e.preventDefault(); openMenu({ item, x: e.clientX, y: e.clientY }); }}>
        <div className="track-lead">
          {number !== undefined && <span className="track-num">{isCurrent && st.isPlaying ? <AudioLines size={16} className="eq" /> : number}</span>}
          {showArt && <Artwork id={imageItemId(item)} size={120} className="track-art" />}
          <button className="track-play" onClick={onPlay} aria-label={`Play ${title(item)}`}><Play size={16} fill="currentColor" /></button>
        </div>
        <div className="track-main" onClick={guard(onPlay)} title={d ? `${title(item)} (${formatTime(d)})` : undefined}>
          <div className="track-title">{title(item)}</div>
          <div className="track-artist">
            {artist ? (
              <span className="link" onClick={(e) => { e.stopPropagation(); if (!swiped.current) open(artistStub(artist.Id, artist.Name)); }}>{artistLine(item)}</span>
            ) : artistLine(item)}
          </div>
        </div>
        {showAlbum && (
          <div className="track-album">
            {item.AlbumId ? <span className="link" onClick={guard(() => open({ Id: item.AlbumId!, Name: item.Album, Type: "MusicAlbum" }))}>{item.Album}</span> : item.Album}
          </div>
        )}
        <FavButton item={item} />
        <button className="icon-btn queue-add" aria-label={`Add ${title(item)} to queue`} title="Add to queue"
          onClick={(e) => { e.stopPropagation(); addToQueue(); }}>
          <ListPlus size={20} />
        </button>
        <button className="icon-btn more" aria-label={`More options for ${title(item)}`} title="More"
          onClick={(e) => { e.stopPropagation(); const r = (e.currentTarget as HTMLElement).getBoundingClientRect(); openMenu({ item, x: r.right, y: r.bottom }); }}>
          <MoreHorizontal size={20} />
        </button>
      </div>
    </div>
  );
}

// The ⋯ menu (also on right-click): same actions as the iOS song sheet.

export function SongMenu() {
  const { menu, openMenu, client, isFav, toggleFav, say, open, setQueueOpen, pickPlaylist } = useApp();
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null);

  useLayoutEffect(() => {
    if (!menu || !ref.current) { setPos(null); return; }
    const r = ref.current.getBoundingClientRect();
    const left = Math.min(menu.x, window.innerWidth - r.width - 8);
    const top = menu.y + r.height > window.innerHeight - 8 ? Math.max(8, menu.y - r.height) : menu.y;
    setPos({ left: Math.max(8, left), top });
  }, [menu]);

  useEffect(() => {
    if (!menu) return;
    const close = (e: Event) => { if (!ref.current?.contains(e.target as Node)) openMenu(null); };
    const esc = (e: KeyboardEvent) => e.key === "Escape" && openMenu(null);
    window.addEventListener("mousedown", close);
    window.addEventListener("keydown", esc);
    window.addEventListener("resize", close);
    document.querySelector(".main-scroll")?.addEventListener("scroll", close);
    return () => {
      window.removeEventListener("mousedown", close);
      window.removeEventListener("keydown", esc);
      window.removeEventListener("resize", close);
      document.querySelector(".main-scroll")?.removeEventListener("scroll", close);
    };
  }, [menu, openMenu]);

  if (!menu) return null;
  const item = menu.item;
  const fav = isFav(item);
  const artist = firstArtist(item);
  const done = () => openMenu(null);

  const radio = async () => {
    done();
    if (!client) return;
    try {
      const mix = await client.instantMix(item.Id, 50);
      const rest = mix.filter((m) => m.Id !== item.Id).slice(0, 49);
      player.playItems([item, ...rest], 0, false, `Radio: ${title(item)}`);
      say(`Radio started: ${rest.length + 1} songs like this one`);
    } catch { say("Couldn't start radio for this song"); }
  };

  return (
    <div className="popover song-menu" ref={ref} style={pos ?? { left: menu.x, top: menu.y, visibility: "hidden" }}>
      <div className="menu-head">
        <Artwork id={imageItemId(item)} size={120} className="menu-art" />
        <div>
          <div className="menu-title">{title(item)}</div>
          <div className="menu-sub">{[artistLine(item), item.Album].filter(Boolean).join(" · ")}</div>
        </div>
      </div>
      <MenuItem icon={fav ? <HeartOff size={18} /> : <Heart size={18} />} onClick={() => { toggleFav(item); say(fav ? "Removed from favourites" : "Added to favourites"); done(); }}>
        {fav ? "Remove from favourites" : "Add to favourites"}
      </MenuItem>
      <MenuItem icon={<Plus size={18} />} onClick={() => { done(); pickPlaylist(item); }}>Add to playlist</MenuItem>
      <div className="menu-sep" />
      <MenuItem icon={<ListStart size={18} />} onClick={() => { player.addNext(toTrack(item)); say("Playing next"); done(); }}>Play next</MenuItem>
      <MenuItem icon={<ListEnd size={18} />} onClick={() => { player.addToQueue(toTrack(item)); say("Added to queue", { label: "Open", run: () => setQueueOpen(true) }); done(); }}>Add to queue</MenuItem>
      <MenuItem icon={<ListMusic size={18} />} onClick={() => { setQueueOpen(true); done(); }}>Go to queue</MenuItem>
      <div className="menu-sep" />
      {item.AlbumId && <MenuItem icon={<Disc3 size={18} />} onClick={() => { open({ Id: item.AlbumId!, Name: item.Album, Type: "MusicAlbum" }); done(); }}>Go to album</MenuItem>}
      {artist && <MenuItem icon={<User size={18} />} onClick={() => { open(artistStub(artist.Id, artist.Name)); done(); }}>Go to artist</MenuItem>}
      <MenuItem icon={<Radio size={18} />} onClick={radio}>Start radio</MenuItem>
    </div>
  );
}

function MenuItem({ icon, children, onClick }: { icon: ReactNode; children: ReactNode; onClick: () => void }) {
  return <button className="menu-item" onClick={onClick}><span className="menu-icon">{icon}</span>{children}</button>;
}

// Add to playlist dialog

export function PlaylistPicker() {
  const { playlistPicker: item, pickPlaylist, client, say, bumpLibrary } = useApp();
  const [lists, setLists] = useState<BaseItem[] | null>(null);
  const [name, setName] = useState("");
  const [creating, setCreating] = useState(false);

  useEffect(() => {
    if (!item || !client) return;
    setLists(null); setName(""); setCreating(false);
    client.playlists().then(setLists, () => setLists([]));
  }, [item, client]);

  if (!item) return null;
  const close = () => pickPlaylist(null);
  const add = async (p: BaseItem) => {
    try { await client!.addToPlaylist(p.Id, [item.Id]); say(`Added to ${title(p)}`); bumpLibrary(); close(); }
    catch (e) { say(friendlyError(e)); }
  };
  const create = async () => {
    if (!name.trim()) return;
    try { await client!.createPlaylist(name.trim(), [item.Id]); say(`Created ${name.trim()}`); bumpLibrary(); close(); }
    catch (e) { say(friendlyError(e)); }
  };

  return (
    <div className="modal-back" onMouseDown={(e) => e.target === e.currentTarget && close()}>
      <div className="modal">
        <div className="modal-head"><h3>Add to playlist</h3><button className="icon-btn" onClick={close} aria-label="Close"><X size={20} /></button></div>
        <div className="modal-body">
          {creating ? (
            <form className="new-playlist" onSubmit={(e) => { e.preventDefault(); create(); }}>
              <input autoFocus className="input" placeholder="Playlist name" value={name} onChange={(e) => setName(e.target.value)} />
              <button className="btn primary" type="submit">Create</button>
            </form>
          ) : (
            <button className="menu-item" onClick={() => setCreating(true)}><span className="menu-icon"><ListPlus size={18} /></span>New playlist</button>
          )}
          {lists === null ? <Loading /> : lists.map((p) => (
            <button key={p.Id} className="menu-item tall" onClick={() => add(p)}>
              <Artwork id={p.Id} size={80} className="menu-art small" icon={<ListMusic size={16} />} />{title(p)}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}

export function ToastView() {
  const { toast } = useApp();
  if (!toast) return null;
  return (
    <div className="toast" key={toast.id}>
      {toast.text}
      {toast.action && <button className="toast-action" onClick={toast.action.run}>{toast.action.label}</button>}
    </div>
  );
}

/** How many columns of at least `min` px (with `gap`) fit in the element right now. Updates as the window resizes. */
export function useColumns(min: number, gap: number) {
  const ref = useRef<HTMLDivElement>(null);
  const [cols, setCols] = useState(4);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const measure = () => setCols(Math.max(1, Math.floor((el.clientWidth + gap) / (min + gap))));
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => ro.disconnect();
  }, [min, gap]);
  return { ref, cols };
}

/** Top artists as cards, filling exactly `rows` rows at the current window width. */
export function TopArtists({ artists, rows = 2 }: { artists: BaseItem[]; rows?: number }) {
  const { open } = useApp();
  const { ref, cols } = useColumns(window.innerWidth <= 640 ? 150 : 210, 10);
  return (
    <div className="top-artists" ref={ref} style={{ gridTemplateColumns: `repeat(${cols}, minmax(0, 1fr))` }}>
      {artists.slice(0, cols * rows).map((a) => (
        <button key={a.Id} className="top-artist" onClick={() => open(a)}>
          <Artwork id={a.Id} size={160} round icon={<User size={20} />} />
          <span>{title(a)}</span>
        </button>
      ))}
    </div>
  );
}
