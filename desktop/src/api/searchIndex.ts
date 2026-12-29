// Keeps a light copy of every song, album, artist and playlist name in memory so search can be
// forgiving (see fuzzy.ts). Loaded once after sign-in and refreshed every 10 minutes.

import { BaseItem, JellyfinClient } from "./jellyfin";
import { Prepared, prepare, prepareQuery, scoreField, scoreWordsAcross } from "./fuzzy";

interface Entry { item: BaseItem; fields: Prepared[]; weights: number[] }

const PAGE = 5000;
const MAX_AGE = 10 * 60 * 1000;

function entryFor(item: BaseItem): Entry {
  if (item.Type === "Audio") {
    return {
      item,
      fields: [prepare(item.Name), prepare((item.Artists?.length ? item.Artists : [item.AlbumArtist ?? ""]).join(" ")), prepare(item.Album)],
      weights: [1, 0.9, 0.75],
    };
  }
  if (item.Type === "MusicAlbum") return { item, fields: [prepare(item.Name), prepare(item.AlbumArtist)], weights: [1, 0.85] };
  return { item, fields: [prepare(item.Name)], weights: [1] };
}

class SearchIndex {
  private entries: Entry[] = [];
  private loadedAt = 0;
  private loadedFor: JellyfinClient | null = null;
  private loading: Promise<void> | null = null;

  get ready() { return this.entries.length > 0; }

  /** Starts (or reuses) a load. Safe to call often. */
  warm(client: JellyfinClient): Promise<void> {
    const fresh = this.loadedFor === client && Date.now() - this.loadedAt < MAX_AGE;
    if (fresh) return Promise.resolve();
    if (this.loading) return this.loading;
    this.loading = this.load(client).finally(() => { this.loading = null; });
    return this.loading;
  }

  private async load(client: JellyfinClient) {
    const all: BaseItem[] = [];
    for (let start = 0; ; start += PAGE) {
      const page = await client.items({ IncludeItemTypes: "Audio", SortBy: "SortName", Limit: PAGE, StartIndex: start });
      all.push(...page);
      if (page.length < PAGE) break;
    }
    const [albums, playlists, artists] = await Promise.all([
      client.items({ IncludeItemTypes: "MusicAlbum", SortBy: "SortName" }),
      client.playlists(),
      client.allArtists(),
    ]);
    all.push(...albums, ...playlists, ...artists);
    this.entries = all.map(entryFor);
    this.loadedAt = Date.now();
    this.loadedFor = client;
  }

  search(text: string): BaseItem[] {
    const q = prepareQuery(text);
    if (q.squashed.length < 1) return [];
    const hits: { item: BaseItem; score: number }[] = [];
    for (const e of this.entries) {
      let best = 0;
      for (let i = 0; i < e.fields.length; i++) {
        const s = scoreField(q, e.fields[i]) * e.weights[i];
        if (s > best) best = s;
        if (best >= 100) break;
      }
      if (best < 70 && e.fields.length > 1) best = Math.max(best, scoreWordsAcross(q, e.fields));
      if (best >= 30) hits.push({ item: e.item, score: best });
    }
    hits.sort((a, b) => b.score - a.score || (b.item.UserData?.PlayCount ?? 0) - (a.item.UserData?.PlayCount ?? 0));
    const limits: Record<string, number> = { Audio: 60, MusicAlbum: 24, MusicArtist: 24, Playlist: 12 };
    const counts: Record<string, number> = {};
    return hits.filter((h) => {
      const t = h.item.Type ?? "";
      counts[t] = (counts[t] ?? 0) + 1;
      return counts[t] <= (limits[t] ?? 12);
    }).map((h) => h.item);
  }
}

export const searchIndex = new SearchIndex();

/** Forgiving matches first, then anything extra Jellyfin's own search found. */
export function mergeResults(local: BaseItem[], server: BaseItem[]): BaseItem[] {
  const seen = new Set(local.map((i) => i.Id));
  return [...local, ...server.filter((i) => !seen.has(i.Id))];
}
