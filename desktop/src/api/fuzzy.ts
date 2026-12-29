// Forgiving search, the same rules as the iOS app's FuzzySearch.swift.
//
// Jellyfin's own search only finds exact pieces of a name, so "8asle" never finds "8 Asle"
// and "pyar" never finds "Pyaar". Here every name is boiled down a few ways and compared:
//   1. squashed: lower case, no accents, no spaces or punctuation   ("8 Asle" -> "8asle")
//   2. words: every word you type starts a word in the song, artist or album, in any order
//   3. sound: a rough spelling-free key for Punjabi and Hindi names  ("Pyaar", "Piyar" -> "piar")
//   4. typos: up to 1 to 3 wrong letters, depending on how long the search is

export function squash(s: string): string {
  return s.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
}

export function words(s: string): string[] {
  return s.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
}

const SOUND_RULES: [RegExp, string][] = [
  [/ph/g, "f"], [/kh/g, "k"], [/gh/g, "g"], [/bh/g, "b"], [/dh/g, "d"], [/th/g, "t"], [/jh/g, "j"],
  [/sh/g, "s"], [/ch/g, "c"], [/ck/g, "k"], [/q/g, "k"], [/z/g, "j"], [/w/g, "v"], [/x/g, "ks"],
  [/ee/g, "i"], [/oo/g, "u"], [/ou/g, "u"], [/au/g, "o"], [/ai/g, "e"], [/ei/g, "e"], [/y/g, "i"],
];

/** A rough "how it sounds" key, so different English spellings of the same Punjabi word match. */
export function sound(squashed: string): string {
  let s = squashed;
  for (const [re, to] of SOUND_RULES) s = s.replace(re, to);
  if (s.length > 1) s = s[0] + s.slice(1).replace(/h/g, "");
  return s.replace(/(.)\1+/g, "$1");
}

/** Fewest letter changes needed to find `needle` somewhere inside `hay` (Sellers' algorithm). */
export function editDistanceInside(needle: string, hay: string, limit: number): number {
  const m = needle.length;
  if (m === 0) return 0;
  let prev = new Array<number>(m + 1);
  let cur = new Array<number>(m + 1);
  for (let i = 0; i <= m; i++) prev[i] = i;
  let best = prev[m];
  for (let j = 1; j <= hay.length; j++) {
    cur[0] = 0;
    const c = hay.charCodeAt(j - 1);
    let rowMin = 0;
    for (let i = 1; i <= m; i++) {
      const cost = needle.charCodeAt(i - 1) === c ? 0 : 1;
      cur[i] = Math.min(prev[i - 1] + cost, prev[i] + 1, cur[i - 1] + 1);
      if (cur[i] < rowMin) rowMin = cur[i];
    }
    if (cur[m] < best) best = cur[m];
    [prev, cur] = [cur, prev];
  }
  return best <= limit ? best : limit + 1;
}

function typoLimit(len: number) {
  if (len <= 4) return 0;
  if (len <= 7) return 1;
  if (len <= 11) return 2;
  return 3;
}

export interface Prepared { squashed: string; sound: string; words: string[] }

export function prepare(s: string | undefined): Prepared {
  const sq = squash(s ?? "");
  return { squashed: sq, sound: sound(sq), words: words(s ?? "") };
}

export interface PreparedQuery extends Prepared { limit: number; soundLimit: number }

export function prepareQuery(q: string): PreparedQuery {
  const p = prepare(q);
  return { ...p, limit: typoLimit(p.squashed.length), soundLimit: typoLimit(p.sound.length) };
}

/** 0 means no match. Higher is better, 100 is an exact match. */
export function scoreField(q: PreparedQuery, f: Prepared): number {
  if (!q.squashed || !f.squashed) return 0;
  if (f.squashed === q.squashed) return 100;
  if (f.squashed.startsWith(q.squashed)) return 92;
  if (f.squashed.includes(q.squashed)) return 82;
  if (q.words.length > 1 && q.words.every((w) => f.words.some((fw) => fw.startsWith(w)))) return 78;
  if (q.squashed.length < 3) return 0;
  if (f.sound === q.sound) return 74;
  if (f.sound.includes(q.sound)) return 68;
  if (q.limit > 0) {
    const d = editDistanceInside(q.squashed, f.squashed, q.limit);
    if (d <= q.limit) return 60 - d * 8;
  }
  if (q.soundLimit > 0) {
    const d = editDistanceInside(q.sound, f.sound, q.soundLimit);
    if (d <= q.soundLimit) return 52 - d * 8;
  }
  return 0;
}

function wordMatches(w: string, fw: string, loose: boolean): boolean {
  if (fw.startsWith(w)) return true;
  if (!loose || w.length < 3) return false;
  if (sound(fw).startsWith(sound(w))) return true;
  return w.length >= 4 && editDistanceInside(w, fw, 1) <= 1;
}

/** Every word of the search matches the start of some word of the name, artist or album, in any order. */
export function scoreWordsAcross(q: PreparedQuery, fields: Prepared[]): number {
  if (q.words.length < 2) return 0;
  const all = fields.flatMap((f) => f.words);
  if (q.words.every((w) => all.some((fw) => wordMatches(w, fw, false)))) return 72;
  if (q.words.every((w) => all.some((fw) => wordMatches(w, fw, true)))) return 62;
  return 0;
}
