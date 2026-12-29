// Song requests, the same format as the iOS app's SongRequests.swift.
//
// Each person's requests are saved on the Jellyfin server under their own account
// (display preferences "sehradj-requests", key "requests", a JSON list). The owner's
// account is a Jellyfin administrator, so the owner's app can read everyone's list
// and mark a request as added.

import { JellyfinClient } from "./jellyfin";

export interface SongRequest {
  id: string;
  song: string;
  artist?: string;
  note?: string;
  at: string;            // ISO date
  status: "waiting" | "added";
  by?: string;           // who asked (filled in when reading)
  userId?: string;       // whose list it lives in (filled in when reading)
}

const PREFS_ID = "sehradj-requests";
const KEY = "requests";

function parse(prefs: Record<string, unknown>): SongRequest[] {
  const custom = (prefs.CustomPrefs ?? {}) as Record<string, string | null>;
  try {
    const list = JSON.parse(custom[KEY] ?? "[]");
    return Array.isArray(list) ? (list as SongRequest[]).filter((r) => r && r.id && r.song) : [];
  } catch { return []; }
}

async function update(client: JellyfinClient, userId: string, change: (list: SongRequest[]) => SongRequest[]) {
  const prefs = await client.getPrefs(PREFS_ID, userId);
  const list = change(parse(prefs)).map(({ by: _by, userId: _u, ...r }) => r);
  const custom = { ...((prefs.CustomPrefs ?? {}) as Record<string, string | null>), [KEY]: JSON.stringify(list) };
  await client.setPrefs(PREFS_ID, { ...prefs, CustomPrefs: custom }, userId);
}

export async function sendRequest(client: JellyfinClient, r: { song: string; artist?: string; note?: string }) {
  const req: SongRequest = {
    id: crypto.randomUUID(),
    song: r.song.trim(),
    artist: r.artist?.trim() || undefined,
    note: r.note?.trim() || undefined,
    at: new Date().toISOString(),
    status: "waiting",
  };
  await update(client, client.userId!, (list) => [req, ...list]);
}

/** Your own requests, or everybody's when you are the owner (administrator). */
export async function loadRequests(client: JellyfinClient, admin: boolean, myName?: string): Promise<SongRequest[]> {
  const people = admin ? await client.users() : [{ Id: client.userId!, Name: myName }];
  const lists = await Promise.all(people.map(async (p) => {
    try {
      return parse(await client.getPrefs(PREFS_ID, p.Id)).map((r) => ({ ...r, by: p.Name ?? "Someone", userId: p.Id }));
    } catch { return []; }
  }));
  return lists.flat().sort((a, b) => (a.status === b.status ? b.at.localeCompare(a.at) : a.status === "waiting" ? -1 : 1));
}

export function setRequestStatus(client: JellyfinClient, r: SongRequest, status: SongRequest["status"]) {
  return update(client, r.userId ?? client.userId!, (list) => list.map((x) => (x.id === r.id ? { ...x, status } : x)));
}

export function deleteRequest(client: JellyfinClient, r: SongRequest) {
  return update(client, r.userId ?? client.userId!, (list) => list.filter((x) => x.id !== r.id));
}
