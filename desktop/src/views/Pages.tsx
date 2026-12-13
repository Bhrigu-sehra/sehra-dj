import { useEffect, useMemo, useState } from "react";
import { Disc3, Heart, ListMusic, Loader2, Play, Repeat, Search as SearchIcon, Send, Shuffle, User, X, ArrowUpDown } from "lucide-react";
import { mergeResults, searchIndex } from "../api/searchIndex";
import { BaseItem, artistStub, firstArtist, imageItemId, title } from "../api/jellyfin";
import { player } from "../player/player";
import { friendlyError, useApp, useLoad, usePlayer } from "../state";
import { Artwork, Chip, Grid, LoadingOrError, PlayShuffle, SectionHeader, Select, Shelf, TopArtists, TrackList } from "../ui/components";
import { SearchHome } from "./SearchHome";


// Sort options, same as the iOS app

export const SONG_SORTS = ["A to Z", "Z to A", "Most played", "Recently added", "Recently played", "Artist", "Album"] as const;
export type SongSort = (typeof SONG_SORTS)[number];
export function songSortParams(s: SongSort): [string, string] {
  switch (s) {
    case "A to Z": return ["SortName", "Ascending"];
    case "Z to A": return ["SortName", "Descending"];
    case "Most played": return ["PlayCount,SortName", "Descending"];
    case "Recently added": return ["DateCreated,SortName", "Descending"];
    case "Recently played": return ["DatePlayed,SortName", "Descending"];
    case "Artist": return ["AlbumArtist,Album,ParentIndexNumber,IndexNumber", "Ascending"];
    case "Album": return ["Album,ParentIndexNumber,IndexNumber", "Ascending"];
  }
}
const ALBUM_SORTS = ["A to Z", "Recently added", "Year"] as const;
type AlbumSort = (typeof ALBUM_SORTS)[number];
const albumSortParams = (s: AlbumSort): [string, string] =>
  s === "Recently added" ? ["DateCreated", "Descending"] : s === "Year" ? ["ProductionYear,SortName", "Descending"] : ["SortName", "Ascending"];

function useStored<T extends string>(key: string, def: T): [T, (v: T) => void] {
  const [v, setV] = useState<T>(() => (localStorage.getItem(key) as T) || def);
  return [v, (x: T) => { setV(x); localStorage.setItem(key, x); }];
}

/** Tapping a song plays only that song, then whatever you queued (same as iOS). */
const playOne = (s: BaseItem) => player.playItems([s]);

// Home

function greeting() {
  const h = new Date().getHours();
  if (h >= 5 && h < 12) return "Good morning";
  if (h >= 12 && h < 17) return "Good afternoon";
  if (h >= 17) return "Good evening";
  return "Up late";
}

export function topArtists(songs: BaseItem[]): BaseItem[] {
  const plays = new Map<string, { n: number; name?: string }>();
  for (const s of songs) {
    const a = firstArtist(s);
    if (!a) continue;
    const cur = plays.get(a.Id) ?? { n: 0, name: a.Name };
    cur.n += Math.max(s.UserData?.PlayCount ?? 1, 1);
    plays.set(a.Id, cur);
  }
  return [...plays.entries()].sort((a, b) => b[1].n - a[1].n).slice(0, 40).map(([id, v]) => artistStub(id, v.name));
}

export function Home() {
  const { client, say, libraryVersion } = useApp();
  const st = usePlayer();
  const [shuffling, setShuffling] = useState(false);
  const { data, loading, error, retry } = useLoad(async () => {
    const c = client!;
    const [added, played, favs, lists, most] = await Promise.all([
      c.recentlyAddedAlbums(20), c.recentlyPlayedSongs(80).catch(() => []), c.favorites("MusicAlbum,Playlist", 30).catch(() => []),
      c.playlists().catch(() => []), c.mostPlayedSongs().catch(() => []),
    ]);
    const ids: string[] = [];
    for (const s of played) { if (s.AlbumId && !ids.includes(s.AlbumId)) ids.push(s.AlbumId); if (ids.length >= 15) break; }
    const albums = ids.length ? await c.items({ Ids: ids.join(",") }).catch(() => []) : [];
    const byId = new Map(albums.map((a) => [a.Id, a]));
    return { added, recent: ids.map((i) => byId.get(i)).filter(Boolean) as BaseItem[], favs, lists, top: topArtists(most), most };
  }, [client, libraryVersion], null as null | { added: BaseItem[]; recent: BaseItem[]; favs: BaseItem[]; lists: BaseItem[]; top: BaseItem[]; most: BaseItem[] });
  const [busy, setBusy] = useState<string | null>(null);

  /** Runs a quick-start button: fetches its songs, then plays them shuffled. */
  const quick = async (key: string, load: () => Promise<BaseItem[]>, name: string, emptyMsg: string) => {
    if (!client || busy) return;
    setBusy(key);
    try {
      const songs = await load();
      if (!songs.length) say(emptyMsg); else player.playItems(songs, 0, true, name);
    } catch (e) { say(friendlyError(e)); }
    finally { setBusy(null); }
  };

  const shuffleAll = async () => {
    if (!client || shuffling) return;
    setShuffling(true);
    try { player.playItems(await client.randomSongs(5000), 0, false, "Shuffle all"); }
    catch (e) { say(friendlyError(e)); }
    finally { setShuffling(false); }
  };

  return (
    <div className="page">
      <header className="page-head">
        <div className="eyebrow">Sehra DJ</div>
        <h1>{greeting()}</h1>
      </header>
      <div className="quick">
        <button className="quick-card accent" onClick={shuffleAll}>
          {shuffling ? <Loader2 className="spin" size={26} /> : <Shuffle size={26} />}
          <span className="quick-title">Shuffle all</span>
          <span className="quick-sub">Your whole library, mixed</span>
        </button>
        <button className="quick-card" onClick={() => player.continueLastSession()} disabled={!st.hasSaved}>
          <Play size={26} fill="currentColor" />
          <span className="quick-title">Continue</span>
          <span className="quick-sub">{st.savedTitle ?? "Nothing yet"}</span>
        </button>
        <button className="quick-card" onClick={() => quick("favs", () => client!.favorites("Audio", 1000), "Your favourites", "No favourite songs yet. Tap + on a song to add one.")}>
          {busy === "favs" ? <Loader2 className="spin" size={26} /> : <Heart size={26} fill="currentColor" />}
          <span className="quick-title">Favourites</span>
          <span className="quick-sub">Your liked songs, shuffled</span>
        </button>
        <button className="quick-card" onClick={() => quick("repeat", async () => (data?.most.length ? data.most.slice(0, 100) : client!.mostPlayedSongs(100)), "On repeat", "Play a few songs first and this fills up.")}>
          {busy === "repeat" ? <Loader2 className="spin" size={26} /> : <Repeat size={26} />}
          <span className="quick-title">On repeat</span>
          <span className="quick-sub">Your 100 most played</span>
        </button>
      </div>
      <LoadingOrError loading={loading && !data} error={error} retry={retry} />
      {data && data.top.length > 0 && (
        <section>
          <SectionHeader title="Your top artists" />
          <TopArtists artists={data.top} />
        </section>
      )}
      {data && <>
        <Shelf title="Recently played" items={data.recent} />
        <Shelf title="Your playlists" items={data.lists} />
        <Shelf title="Recently added" items={data.added} />
        <Shelf title="Favourites" items={data.favs} />
      </>}
    </div>
  );
}

// Search

export function Search({ q }: { q?: string }) {
  const { client, setRequestDraft } = useApp();
  const [term, setTerm] = useState(q ?? "");
  const [debounced, setDebounced] = useState(term);
  const [indexReady, setIndexReady] = useState(searchIndex.ready);
  useEffect(() => { const t = setTimeout(() => setDebounced(term.trim()), 200); return () => clearTimeout(t); }, [term]);
  useEffect(() => { if (client) searchIndex.warm(client).then(() => setIndexReady(true), () => {}); }, [client]);
  const { data, loading, error, retry } = useLoad(async () => {
    if (!debounced) return [] as BaseItem[];
    const server = client!.search(debounced).catch(() => [] as BaseItem[]);
    const local = indexReady ? searchIndex.search(debounced) : [];
    return mergeResults(local, await server);
  }, [debounced, client, indexReady], [] as BaseItem[]);

  const songs = data.filter((i) => i.Type === "Audio");
  const artists = data.filter((i) => i.Type === "MusicArtist");
  const albums = data.filter((i) => i.Type === "MusicAlbum");
  const lists = data.filter((i) => i.Type === "Playlist");
  const nothing = !!debounced && !loading && !data.length && !error;

  return (
    <div className="page">
      <header className="page-head"><h1>Search</h1></header>
      <div className="search-box big">
        <SearchIcon size={20} />
        <input autoFocus placeholder="Songs, artists, albums, playlists" value={term} onChange={(e) => setTerm(e.target.value)} />
        {term && <button className="icon-btn" onClick={() => setTerm("")} aria-label="Clear"><X size={18} /></button>}
      </div>
      {!debounced && <SearchHome />}
      {debounced && <LoadingOrError loading={loading && !data.length} error={error} retry={retry} />}
      {nothing && (
        <div className="request-card">
          <div>
            <h3>Can't find "{debounced}"?</h3>
            <p className="muted">Send a request and it will be added to the library.</p>
          </div>
          <button className="btn primary" onClick={() => setRequestDraft(debounced)}><Send size={16} /> Request this song</button>
        </div>
      )}
      {songs.length > 0 && <section><SectionHeader title="Songs" /><TrackList items={songs.slice(0, 20)} onPlay={(i) => playOne(songs[i])} /></section>}
      {artists.length > 0 && <section><SectionHeader title="Artists" /><Grid items={artists} round /></section>}
      {albums.length > 0 && <section><SectionHeader title="Albums" /><Grid items={albums} /></section>}
      {lists.length > 0 && <section><SectionHeader title="Playlists" /><Grid items={lists} /></section>}
      {!!debounced && data.length > 0 && (
        <p className="muted center request-hint">
          Not what you wanted? <button className="link-btn" onClick={() => setRequestDraft(debounced)}>Request a song</button>
        </p>
      )}
    </div>
  );
}

// Library: Playlists, Albums, Artists, Songs (sort, artist filter, favourites)

const SECTIONS = ["Playlists", "Albums", "Artists", "Songs"] as const;
type Section = (typeof SECTIONS)[number];

export function Library() {
  const [section, setSection] = useStored<Section>("sehra.librarySection", "Playlists");
  const [albumSort, setAlbumSort] = useStored<AlbumSort>("sehra.albumSort", "A to Z");
  const [songSort, setSongSort] = useStored<SongSort>("sehra.songSort", "A to Z");
  const [artistFilter, setArtistFilter] = useState<BaseItem | null>(null);
  const [favOnly, setFavOnly] = useState(false);
  const [pickingArtist, setPickingArtist] = useState(false);

  return (
    <div className="page">
      <header className="page-head"><h1>Library</h1></header>
      <div className="chips">
        {SECTIONS.map((s) => <Chip key={s} on={section === s} onClick={() => setSection(s)}>{s}</Chip>)}
        <span className="chips-gap" />
        {section === "Albums" && <Select value={albumSort} options={ALBUM_SORTS} onChange={setAlbumSort} icon={<ArrowUpDown size={14} />} />}
        {section === "Songs" && <>
          <Select value={songSort} options={SONG_SORTS} onChange={setSongSort} icon={<ArrowUpDown size={14} />} />
          <Chip on={!!artistFilter} onClick={() => setPickingArtist(true)} icon={<User size={14} />}>{artistFilter ? title(artistFilter) : "Artist"}</Chip>
          {artistFilter && <button className="icon-btn" onClick={() => setArtistFilter(null)} aria-label="Clear artist filter"><X size={16} /></button>}
          <Chip on={favOnly} onClick={() => setFavOnly(!favOnly)} icon={<Heart size={14} fill={favOnly ? "currentColor" : "none"} />}>Favourites</Chip>
        </>}
      </div>
      {section === "Playlists" && <ItemsSection kind="Playlists" />}
      {section === "Albums" && <ItemsSection kind="Albums" sort={albumSort} />}
      {section === "Artists" && <ItemsSection kind="Artists" />}
      {section === "Songs" && <SongsSection sort={songSort} artistId={artistFilter?.Id} favOnly={favOnly} />}
      {pickingArtist && <ArtistPicker onPick={(a) => { setArtistFilter(a); setPickingArtist(false); }} onClose={() => setPickingArtist(false)} />}
    </div>
  );
}

function ItemsSection({ kind, sort }: { kind: "Playlists" | "Albums" | "Artists"; sort?: AlbumSort }) {
  const { client, libraryVersion } = useApp();
  const { data, loading, error, retry } = useLoad(async () => {
    if (kind === "Playlists") return client!.playlists();
    if (kind === "Artists") return client!.artists();
    const [by, order] = albumSortParams(sort ?? "A to Z");
    return client!.albums(by, order);
  }, [kind, sort, client, libraryVersion], [] as BaseItem[]);
  if (!data.length) return <><LoadingOrError loading={loading} error={error} retry={retry} />{!loading && !error && <p className="muted center">Nothing here yet.</p>}</>;
  return <Grid items={data} round={kind === "Artists"} />;
}

function SongsSection({ sort, artistId, favOnly }: { sort: SongSort; artistId?: string; favOnly: boolean }) {
  const { client } = useApp();
  const PAGE = 300;
  const [songs, setSongs] = useState<BaseItem[]>([]);
  const [done, setDone] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const key = `${sort}|${artistId}|${favOnly}`;

  const load = async (reset: boolean) => {
    if (!client) return;
    setLoading(true); setError(null);
    try {
      const [by, order] = songSortParams(sort);
      const start = reset ? 0 : songs.length;
      const page = await client.songs({ limit: PAGE, start, sortBy: by, order, artistId, favoritesOnly: favOnly });
      setSongs((prev) => (reset ? page : [...prev, ...page]));
      setDone(page.length < PAGE);
    } catch (e) { setError(friendlyError(e)); }
    finally { setLoading(false); }
  };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { setSongs([]); setDone(false); load(true); }, [key, client]);

  return (
    <>
      {songs.length > 0 && (
        <PlayShuffle onPlay={() => player.playItems(songs, 0, false, "Songs")} onShuffle={() => player.playItems(songs, 0, true, "Songs")} />
      )}
      <TrackList items={songs} onPlay={(i) => playOne(songs[i])} />
      <LoadingOrError loading={loading} error={error} retry={() => load(songs.length === 0)} />
      {!loading && !done && songs.length > 0 && <div className="center"><button className="btn" onClick={() => load(false)}>Load more</button></div>}
      {!loading && !error && songs.length === 0 && <p className="muted center">No songs match.</p>}
    </>
  );
}

function ArtistPicker({ onPick, onClose }: { onPick: (a: BaseItem) => void; onClose: () => void }) {
  const { client } = useApp();
  const [q, setQ] = useState("");
  const { data, loading } = useLoad(() => client!.artists(), [client], [] as BaseItem[]);
  const shown = useMemo(() => data.filter((a) => title(a).toLowerCase().includes(q.toLowerCase())), [data, q]);
  return (
    <div className="modal-back" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="modal">
        <div className="modal-head"><h3>Filter by artist</h3><button className="icon-btn" onClick={onClose} aria-label="Close"><X size={20} /></button></div>
        <div className="search-box"><SearchIcon size={16} /><input autoFocus placeholder="Find an artist" value={q} onChange={(e) => setQ(e.target.value)} /></div>
        <div className="modal-body">
          {loading && <Loader2 className="spin" />}
          {shown.map((a) => (
            <button key={a.Id} className="menu-item tall" onClick={() => onPick(a)}>
              <Artwork id={a.Id} size={80} round className="menu-art small" icon={<User size={16} />} />{title(a)}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}

function totalLabel(sec: number) {
  const m = Math.round(sec / 60);
  return m >= 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`;
}

// Album and playlist page

export function Collection({ item }: { item: BaseItem }) {
  const { client, isFav, toggleFav, open, say } = useApp();
  const isPlaylist = item.Type === "Playlist";
  const { data, loading, error, retry } = useLoad(async () => {
    const full = item.Name && item.ImageTags ? item : (await client!.item(item.Id)) ?? item;
    const tracks = isPlaylist ? await client!.playlistTracks(item.Id) : await client!.albumTracks(item.Id);
    return { full, tracks };
  }, [item.Id, client], null as null | { full: BaseItem; tracks: BaseItem[] });

  const full = data?.full ?? item;
  const tracks = data?.tracks ?? [];
  const total = tracks.reduce((s, t) => s + (t.RunTimeTicks ?? 0) / 1e7, 0);
  const artist = firstArtist(full);
  const fav = isFav(full);

  return (
    <div className="page">
      <header className="hero">
        <Artwork id={imageItemId(full)} size={600} className="hero-art" icon={isPlaylist ? <ListMusic size={56} /> : <Disc3 size={56} />} />
        <div className="hero-text">
          <div className="eyebrow">{isPlaylist ? "Playlist" : "Album"}</div>
          <h1 className="hero-title">{title(full)}</h1>
          <div className="hero-meta">
            {artist && <span className="link strong" onClick={() => open(artistStub(artist.Id, artist.Name))}>{artist.Name}</span>}
            {full.ProductionYear && <span>{full.ProductionYear}</span>}
            {tracks.length > 0 && <span>{tracks.length} songs, {totalLabel(total)}</span>}
          </div>
          <div className="hero-actions">
            <PlayShuffle disabled={!tracks.length} onPlay={() => player.playItems(tracks, 0, false, title(full))} onShuffle={() => player.playItems(tracks, 0, true, title(full))} />
            <button className={`icon-btn big ${fav ? "on" : ""}`} aria-label="Favourite" onClick={() => { toggleFav(full); say(fav ? "Removed from favourites" : "Added to favourites"); }}>
              <Heart size={22} fill={fav ? "currentColor" : "none"} />
            </button>
          </div>
        </div>
      </header>
      <LoadingOrError loading={loading} error={error} retry={retry} />
      <TrackList items={tracks} numbered={!isPlaylist} showArt={isPlaylist} showAlbum={isPlaylist}
        onPlay={(i) => player.playItems(tracks, i, false, title(full))} />
    </div>
  );
}

// Artist page: big photo header, songs first with sort, albums tab

export function Artist({ item }: { item: BaseItem }) {
  const { client } = useApp();
  const [tab, setTab] = useState<"Songs" | "Albums">("Songs");
  const [sort, setSort] = useStored<SongSort>("sehra.artistSongSort", "Most played");
  const songs = useLoad(async () => {
    const [by, order] = songSortParams(sort);
    return client!.artistSongs(item.Id, by, order);
  }, [item.Id, sort, client], [] as BaseItem[]);
  const albums = useLoad(() => client!.artistAlbums(item.Id), [item.Id, client], [] as BaseItem[]);
  const imgSrc = client?.imageURL(item.Id, 1400);
  const [imgOk, setImgOk] = useState(true);
  useEffect(() => setImgOk(true), [imgSrc]);

  return (
    <div className="page artist-page">
      <header className="artist-hero">
        {imgSrc && imgOk && <img src={imgSrc} alt="" onError={() => setImgOk(false)} />}
        <div className="artist-hero-fade" />
        <div className="artist-hero-text">
          <div className="eyebrow">Artist</div>
          <h1 className="hero-title">{title(item)}</h1>
        </div>
      </header>
      <div className="artist-body">
        <PlayShuffle disabled={!songs.data.length}
          onPlay={() => player.playItems(songs.data, 0, false, title(item))}
          onShuffle={() => player.playItems(songs.data, 0, true, title(item))} />
        <div className="chips">
          <Chip on={tab === "Songs"} onClick={() => setTab("Songs")}>Songs</Chip>
          <Chip on={tab === "Albums"} onClick={() => setTab("Albums")}>Albums{albums.data.length ? ` ${albums.data.length}` : ""}</Chip>
          <span className="chips-gap" />
          {tab === "Songs" && <Select value={sort} options={SONG_SORTS} onChange={setSort} icon={<ArrowUpDown size={14} />} />}
        </div>
        {tab === "Songs" ? (
          <>
            <LoadingOrError loading={songs.loading && !songs.data.length} error={songs.error} retry={songs.retry} />
            <TrackList items={songs.data} ranked onPlay={(i) => playOne(songs.data[i])} />
          </>
        ) : (
          <>
            <LoadingOrError loading={albums.loading && !albums.data.length} error={albums.error} retry={albums.retry} />
            <Grid items={albums.data} />
          </>
        )}
      </div>
    </div>
  );
}
