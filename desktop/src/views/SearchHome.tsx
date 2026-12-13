import { RefreshCw } from "lucide-react";
import { useState } from "react";
import { BaseItem } from "../api/jellyfin";
import { player } from "../player/player";
import { useApp, useLoad } from "../state";
import { LoadingOrError, SectionHeader, Shelf, TopArtists, TrackList } from "../ui/components";
import { topArtists } from "./Pages";

// What the search page shows before you type: picks based on what you play most.
//
// "Picked for you" mixes songs from your top artists that you haven't played to death,
// so it surfaces things you'd probably like rather than repeating your most played list.

interface Recs { picks: BaseItem[]; onRepeat: BaseItem[]; artists: BaseItem[]; fresh: BaseItem[] }

function shuffle<T>(a: T[]): T[] {
  const r = a.slice();
  for (let i = r.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [r[i], r[j]] = [r[j], r[i]]; }
  return r;
}

export function SearchHome() {
  const { client } = useApp();
  const [round, setRound] = useState(0);
  const { data, loading, error, retry } = useLoad<Recs | null>(async () => {
    const c = client!;
    const [most, fresh] = await Promise.all([c.mostPlayedSongs(300).catch(() => []), c.recentlyAddedAlbums(14).catch(() => [])]);
    const artists = topArtists(most);
    const heavy = new Set(most.slice(0, 25).map((s) => s.Id));
    // A handful of random songs from each of your top 6 artists, minus the ones you play the most.
    const perArtist = await Promise.all(
      artists.slice(0, 6).map((a) => c.artistSongs(a.Id, "Random", "Ascending", 8).catch(() => [] as BaseItem[])),
    );
    const seen = new Set<string>();
    let picks = shuffle(perArtist.flat()).filter((s) => !heavy.has(s.Id) && !seen.has(s.Id) && seen.add(s.Id));
    // Not enough history yet: fall back to a random mix of the library.
    if (picks.length < 8) picks = [...picks, ...(await c.randomSongs(20).catch(() => []))].filter((s, i, a) => a.findIndex((x) => x.Id === s.Id) === i);
    return { picks: picks.slice(0, 16), onRepeat: most.slice(0, 10), artists, fresh };
  }, [client, round], null);

  if (!data) return <LoadingOrError loading={loading} error={error} retry={retry} />;
  const half = Math.ceil(data.picks.length / 2);

  return (
    <>
      {data.picks.length > 0 && (
        <section>
          <SectionHeader title="Picked for you" right={
            <div className="section-actions">
              <button className="btn small" onClick={() => player.playItems(data.picks, 0, false, "Picked for you")}>Play all</button>
              <button className="icon-btn" onClick={() => setRound((r) => r + 1)} aria-label="New picks" title="New picks"><RefreshCw size={16} className={loading ? "spin" : ""} /></button>
            </div>
          } />
          <p className="muted section-note">Songs from the artists you play most, that you haven't played much yet.</p>
          <div className="two-col">
            <TrackList items={data.picks.slice(0, half)} showAlbum={false} onPlay={(i) => player.playItems([data.picks[i]])} />
            <TrackList items={data.picks.slice(half)} showAlbum={false} onPlay={(i) => player.playItems([data.picks[half + i]])} />
          </div>
        </section>
      )}
      {data.artists.length > 0 && (
        <section><SectionHeader title="Artists you love" /><TopArtists artists={data.artists} rows={1} /></section>
      )}
      {data.onRepeat.length > 0 && (
        <section>
          <SectionHeader title="On repeat" right={
            <button className="btn small" onClick={() => player.playItems(data.onRepeat, 0, false, "On repeat")}>Play all</button>
          } />
          <div className="two-col">
            <TrackList items={data.onRepeat.slice(0, 5)} ranked showAlbum={false} onPlay={(i) => player.playItems([data.onRepeat[i]])} />
            <TrackList items={data.onRepeat.slice(5, 10)} ranked start={5} showAlbum={false} onPlay={(i) => player.playItems([data.onRepeat[5 + i]])} />
          </div>
        </section>
      )}
      <Shelf title="New in your library" items={data.fresh} />
      {!data.picks.length && !data.onRepeat.length && (
        <p className="muted center">Play a few songs and recommendations show up here.</p>
      )}
    </>
  );
}
