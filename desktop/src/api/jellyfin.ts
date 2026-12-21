// A small hand-written Jellyfin client, mirroring the iOS app's JellyfinClient.swift.
// Inside the desktop app, requests go through Tauri's HTTP plugin (no CORS limits).
// In a plain browser (the NAS-hosted version), they use the normal fetch.

export interface NameId { Name?: string; Id: string }

export interface BaseItem {
  Id: string;
  Name?: string;
  Type?: string;
  Album?: string;
  AlbumId?: string;
  AlbumArtist?: string;
  Artists?: string[];
  ArtistItems?: NameId[];
  AlbumArtists?: NameId[];
  RunTimeTicks?: number;
  IndexNumber?: number;
  ParentIndexNumber?: number;
  ProductionYear?: number;
  ChildCount?: number;
  ImageTags?: Record<string, string>;
  AlbumPrimaryImageTag?: string;
  UserData?: { IsFavorite?: boolean; PlayCount?: number; LastPlayedDate?: string };
}

export interface LyricLine { Text?: string; Start?: number }

export const title = (i: { Name?: string }) => i.Name || "Unknown";
export const artistLine = (i: BaseItem) =>
  i.Artists?.length ? i.Artists.join(", ") : i.AlbumArtist || "Unknown artist";
export const durationOf = (i: BaseItem) => (i.RunTimeTicks ? i.RunTimeTicks / 10_000_000 : undefined);
export const imageItemId = (i: BaseItem): string | undefined => {
  if (i.ImageTags?.Primary !== undefined) return i.Id;
  if (i.AlbumPrimaryImageTag && i.AlbumId) return i.AlbumId;
  if (i.Type === "Audio") return i.AlbumId;
  return i.Id;
};
export const firstArtist = (i: BaseItem) => i.AlbumArtists?.[0] ?? i.ArtistItems?.[0];
export const artistStub = (id: string, name?: string): BaseItem => ({
  Id: id, Name: name, Type: "MusicArtist", ImageTags: { Primary: "" },
});

export const isTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

let tauriFetch: typeof fetch | null = null;
async function doFetch(input: string, init: RequestInit): Promise<Response> {
  if (isTauri) {
    if (!tauriFetch) tauriFetch = (await import("@tauri-apps/plugin-http")).fetch as typeof fetch;
    return tauriFetch(input, init);
  }
  return fetch(input, init);
}

export class JellyfinError extends Error {
  constructor(public status: number) {
    super(
      status === 401
        ? "Jellyfin rejected the sign-in. Check the username and password."
        : `The server answered with error ${status}.`,
    );
  }
}

const CLIENT = "Sehra DJ";
const VERSION = "1.0.0";
const PREFS_CLIENT = "sehradj";

export function normalizeServer(raw: string): string | null {
  let s = raw.trim();
  if (!s) return null;
  if (!/^https?:\/\//i.test(s)) s = "http://" + s;
  s = s.replace(/\/+$/, "");
  try { new URL(s); return s; } catch { return null; }
}

function deviceName() {
  const p = navigator.userAgent;
  if (/Windows/i.test(p)) return "Windows PC";
  if (/Mac/i.test(p)) return "Mac";
  return "Desktop";
}

type Query = Record<string, string | number | boolean | undefined>;

export class JellyfinClient {
  constructor(
    public baseURL: string,
    public deviceId: string,
    public token?: string,
    public userId?: string,
  ) {}

  private get authHeader() {
    let h = `MediaBrowser Client="${CLIENT}", Device="${deviceName()}", DeviceId="${this.deviceId}", Version="${VERSION}"`;
    if (this.token) h += `, Token="${this.token}"`;
    return h;
  }

  url(path: string, q: Query = {}) {
    const u = new URL(`${this.baseURL}/${path}`);
    for (const k of Object.keys(q).sort()) {
      const v = q[k];
      if (v !== undefined) u.searchParams.set(k, String(v));
    }
    return u.toString();
  }

  private async request(path: string, method = "GET", q: Query = {}, body?: unknown): Promise<Response> {
    const headers: Record<string, string> = { Authorization: this.authHeader, Accept: "application/json" };
    if (body !== undefined) headers["Content-Type"] = "application/json";
    const res = await doFetch(this.url(path, q), {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!res.ok) throw new JellyfinError(res.status);
    return res;
  }

  private async get<T>(path: string, q: Query = {}): Promise<T> {
    return (await this.request(path, "GET", q)).json() as Promise<T>;
  }

  private uid() {
    if (!this.userId) throw new Error("You're not signed in.");
    return this.userId;
  }

  // Auth

  publicInfo() { return this.get<{ ServerName?: string; Version?: string }>("System/Info/Public"); }

  async signIn(username: string, password: string) {
    const res = await this.request("Users/AuthenticateByName", "POST", {}, { Username: username, Pw: password });
    const auth = (await res.json()) as { AccessToken: string; User: { Id: string; Name?: string } };
    this.token = auth.AccessToken;
    this.userId = auth.User.Id;
    return auth;
  }

  async signOut() { try { await this.request("Sessions/Logout", "POST"); } catch { /* ignore */ } }

  // Library

  private itemQuery(extra: Query): Query {
    return {
      userId: this.uid(), Recursive: true, EnableUserData: true, EnableImageTypes: "Primary",
      ImageTypeLimit: 1, Fields: "ChildCount,PrimaryImageAspectRatio", ...extra,
    };
  }

  async items(extra: Query): Promise<BaseItem[]> {
    return (await this.get<{ Items: BaseItem[] }>("Items", this.itemQuery(extra))).Items;
  }

  albums(sortBy = "SortName", order = "Ascending", limit?: number) {
    return this.items({ IncludeItemTypes: "MusicAlbum", SortBy: sortBy, SortOrder: order, Limit: limit });
  }

  async artists(): Promise<BaseItem[]> {
    const r = await this.get<{ Items: BaseItem[] }>("Artists/AlbumArtists", {
      userId: this.uid(), SortBy: "SortName", SortOrder: "Ascending",
      EnableImageTypes: "Primary", ImageTypeLimit: 1, EnableUserData: true,
    });
    return r.Items;
  }

  /** Every artist, including ones that only appear as featured artists. Used by search. */
  async allArtists(): Promise<BaseItem[]> {
    const r = await this.get<{ Items: BaseItem[] }>("Artists", {
      userId: this.uid(), SortBy: "SortName", EnableImageTypes: "Primary", ImageTypeLimit: 1, EnableUserData: false,
    });
    return r.Items;
  }

  playlists() { return this.items({ IncludeItemTypes: "Playlist", SortBy: "SortName", SortOrder: "Ascending" }); }

  songs(o: { limit?: number; start?: number; sortBy?: string; order?: string; artistId?: string; favoritesOnly?: boolean } = {}) {
    return this.items({
      IncludeItemTypes: "Audio", SortBy: o.sortBy ?? "SortName", SortOrder: o.order ?? "Ascending",
      Limit: o.limit ?? 500, StartIndex: o.start ?? 0, ArtistIds: o.artistId,
      Filters: o.favoritesOnly ? "IsFavorite" : undefined,
    });
  }

  albumTracks(albumId: string) {
    return this.items({ ParentId: albumId, IncludeItemTypes: "Audio", SortBy: "ParentIndexNumber,IndexNumber,SortName" });
  }

  async playlistTracks(id: string) {
    return (await this.get<{ Items: BaseItem[] }>(`Playlists/${id}/Items`, {
      userId: this.uid(), EnableUserData: true, EnableImageTypes: "Primary", ImageTypeLimit: 1,
    })).Items;
  }

  artistAlbums(artistId: string) {
    return this.items({ AlbumArtistIds: artistId, IncludeItemTypes: "MusicAlbum", SortBy: "ProductionYear,SortName", SortOrder: "Descending" });
  }

  artistSongs(artistId: string, sortBy: string, order: string, limit = 300) {
    return this.items({ ArtistIds: artistId, IncludeItemTypes: "Audio", SortBy: sortBy, SortOrder: order, Limit: limit });
  }

  randomSongs(limit = 200) { return this.items({ IncludeItemTypes: "Audio", SortBy: "Random", Limit: limit }); }

  recentlyPlayedSongs(limit = 60) {
    return this.items({ IncludeItemTypes: "Audio", SortBy: "DatePlayed", SortOrder: "Descending", Filters: "IsPlayed", Limit: limit });
  }

  mostPlayedSongs(limit = 400) {
    return this.items({ IncludeItemTypes: "Audio", SortBy: "PlayCount", SortOrder: "Descending", Filters: "IsPlayed", Limit: limit });
  }

  recentlyAddedAlbums(limit = 20) { return this.albums("DateCreated", "Descending", limit); }

  favorites(types = "MusicAlbum,Playlist,Audio", limit = 50) {
    return this.items({ IncludeItemTypes: types, Filters: "IsFavorite", SortBy: "SortName", Limit: limit });
  }

  search(term: string) {
    return this.items({ searchTerm: term, IncludeItemTypes: "Audio,MusicAlbum,MusicArtist,Playlist", Limit: 60 });
  }

  async setFavorite(id: string, fav: boolean) {
    await this.request(`UserFavoriteItems/${id}`, fav ? "POST" : "DELETE", { userId: this.uid() });
  }

  async lyrics(id: string): Promise<LyricLine[]> {
    return (await this.get<{ Lyrics?: LyricLine[] }>(`Audio/${id}/Lyrics`)).Lyrics ?? [];
  }

  async item(id: string): Promise<BaseItem | undefined> { return (await this.items({ Ids: id }))[0]; }

  async addToPlaylist(playlistId: string, ids: string[]) {
    await this.request(`Playlists/${playlistId}/Items`, "POST", { ids: ids.join(","), userId: this.uid() });
  }

  async createPlaylist(name: string, ids: string[]) {
    await this.request("Playlists", "POST", {}, { Name: name, Ids: ids, UserId: this.uid(), MediaType: "Audio" });
  }

  async instantMix(id: string, limit = 100) {
    return (await this.get<{ Items: BaseItem[] }>(`Items/${id}/InstantMix`, {
      userId: this.uid(), Limit: limit, EnableImageTypes: "Primary", ImageTypeLimit: 1, EnableUserData: true,
    })).Items;
  }

  // Account

  /** True when the signed-in user is a Jellyfin administrator (the owner). */
  async isAdmin(): Promise<boolean> {
    const u = await this.get<{ Policy?: { IsAdministrator?: boolean } }>(`Users/${this.uid()}`);
    return !!u.Policy?.IsAdministrator;
  }

  /** All users on the server. Only works for administrators. */
  users() { return this.get<{ Id: string; Name?: string }[]>("Users"); }

  // Small per-user storage on the server. Jellyfin keeps "display preferences" for each user and app,
  // with a free-form CustomPrefs list of text values. Song requests live there, so nothing new
  // has to run on the NAS. An administrator can read and write any user's copy.

  async getPrefs(id: string, userId = this.uid()): Promise<Record<string, unknown>> {
    return this.get<Record<string, unknown>>(`DisplayPreferences/${id}`, { userId, client: PREFS_CLIENT });
  }

  async setPrefs(id: string, prefs: Record<string, unknown>, userId = this.uid()) {
    await this.request(`DisplayPreferences/${id}`, "POST", { userId, client: PREFS_CLIENT }, prefs);
  }

  // Media URLs

  imageURL(id: string | undefined, size = 600) {
    if (!id) return undefined;
    return this.url(`Items/${id}/Images/Primary`, { fillWidth: size, fillHeight: size, quality: 90 });
  }

  /** Original file when the web view can play it, otherwise an MP3 transcode over plain HTTP. */
  streamURL(id: string) {
    return this.url(`Audio/${id}/universal`, {
      UserId: this.userId ?? "", DeviceId: this.deviceId, api_key: this.token ?? "",
      Container: playableContainers(), TranscodingContainer: "mp3", TranscodingProtocol: "http",
      AudioCodec: "mp3", MaxStreamingBitrate: 320_000_000, EnableRedirection: true, EnableRemoteMedia: false,
    });
  }

  // Remote control: lets Jellyfin (and Sehra, through Jellyfin) send this app play/pause/next/volume commands.

  /** 0 to 100, sent with every playback report so remote controllers see the current volume. */
  volumeLevel = 80;
  isMuted = false;

  postCapabilities() {
    return this.report("Sessions/Capabilities/Full", {
      PlayableMediaTypes: ["Audio"],
      SupportedCommands: ["VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute", "SetVolume", "DisplayMessage"],
      SupportsMediaControl: true,
      SupportsPersistentIdentifier: true,
    });
  }

  socketURL() {
    const u = new URL(this.url("socket", { api_key: this.token ?? "", deviceId: this.deviceId }));
    u.protocol = u.protocol === "https:" ? "wss:" : "ws:";
    return u.toString();
  }

  // Playback reporting (so Jellyfin's play counts, "recently played" and top artists stay right)

  private async report(path: string, body: unknown) { try { await this.request(path, "POST", {}, body); } catch { /* ignore */ } }

  reportStart(id: string, ticks: number, paused: boolean) {
    return this.report("Sessions/Playing", { ItemId: id, PositionTicks: ticks, IsPaused: paused, CanSeek: true, PlayMethod: "DirectStream", VolumeLevel: this.volumeLevel, IsMuted: this.isMuted });
  }
  reportProgress(id: string, ticks: number, paused: boolean) {
    return this.report("Sessions/Playing/Progress", { ItemId: id, PositionTicks: ticks, IsPaused: paused, CanSeek: true, PlayMethod: "DirectStream", EventName: "timeupdate", VolumeLevel: this.volumeLevel, IsMuted: this.isMuted });
  }
  reportStopped(id: string, ticks: number) {
    return this.report("Sessions/Playing/Stopped", { ItemId: id, PositionTicks: ticks });
  }
}

let containers: string | null = null;
function playableContainers() {
  if (containers) return containers;
  const a = document.createElement("audio");
  const ok = (t: string) => a.canPlayType(t) !== "";
  const list = ["mp3", "aac", "m4a|aac", "m4b|aac"];
  if (ok("audio/flac")) list.push("flac");
  if (ok('audio/mp4; codecs="alac"')) list.push("m4a|alac", "alac");
  if (ok('audio/ogg; codecs="vorbis"')) list.push("ogg|vorbis");
  if (ok('audio/ogg; codecs="opus"')) list.push("ogg|opus", "opus");
  if (ok('audio/webm; codecs="opus"')) list.push("webm|opus", "webma|opus");
  if (ok("audio/wav")) list.push("wav");
  containers = list.join(",");
  return containers;
}
