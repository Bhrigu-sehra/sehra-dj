// The same five themes as the iOS app (Theme.swift), as CSS variables.

export type ThemeKind = "darkBlue" | "whiteLavender" | "aurora" | "dusk" | "midnight";

export interface Theme {
  label: string;
  bg: string[];
  card: string;
  cardStrong: string;
  text: string;
  subtext: string;
  accent: string;
  onAccent: string;
  line: string;
  isDark: boolean;
}

const glassCard = "rgba(255,255,255,0.13)";
const glassStrong = "rgba(15,18,48,0.55)";

export const THEMES: Record<ThemeKind, Theme> = {
  darkBlue: {
    label: "Dark and Blue", bg: ["#0A0F1E", "#0A0F1E"], card: "#16203A", cardStrong: "#1C2747",
    text: "#EEF2FF", subtext: "#A3AED0", accent: "#4D8DFF", onAccent: "#06101F", line: "rgba(255,255,255,0.12)", isDark: true,
  },
  whiteLavender: {
    label: "White and Lavender", bg: ["#FFFFFF", "#FFFFFF"], card: "#F1EBFD", cardStrong: "#E6DCFB",
    text: "#1C1530", subtext: "#5F5675", accent: "#7C3AED", onAccent: "#FFFFFF", line: "rgba(28,21,48,0.12)", isDark: false,
  },
  aurora: {
    label: "Gradient: Aurora", bg: ["#2B0F63", "#1D3A8F", "#0E7C74"], card: glassCard, cardStrong: glassStrong,
    text: "#FFFFFF", subtext: "rgba(255,255,255,0.8)", accent: "#7AF2DE", onAccent: "#0B1026", line: "rgba(255,255,255,0.2)", isDark: true,
  },
  dusk: {
    label: "Gradient: Dusk", bg: ["#2E0A5E", "#7A1E6C", "#C9513A"], card: glassCard, cardStrong: glassStrong,
    text: "#FFFFFF", subtext: "rgba(255,255,255,0.8)", accent: "#FFC98A", onAccent: "#0B1026", line: "rgba(255,255,255,0.2)", isDark: true,
  },
  midnight: {
    label: "Gradient: Midnight", bg: ["#070B24", "#1B2F86", "#178FB0"], card: glassCard, cardStrong: glassStrong,
    text: "#FFFFFF", subtext: "rgba(255,255,255,0.8)", accent: "#8BE6FF", onAccent: "#0B1026", line: "rgba(255,255,255,0.2)", isDark: true,
  },
};

export function applyTheme(kind: ThemeKind) {
  const t = THEMES[kind] ?? THEMES.aurora;
  const r = document.documentElement.style;
  r.setProperty("--bg", `linear-gradient(135deg, ${t.bg.join(", ")})`);
  r.setProperty("--bg-solid", t.bg[0]);
  r.setProperty("--card", t.card);
  r.setProperty("--card-strong", t.cardStrong);
  r.setProperty("--text", t.text);
  r.setProperty("--subtext", t.subtext);
  r.setProperty("--accent", t.accent);
  r.setProperty("--on-accent", t.onAccent);
  r.setProperty("--line", t.line);
  // Surfaces for menus, the player bar and the sidebar, tuned per theme.
  r.setProperty("--panel", t.isDark ? (t.bg.length > 2 ? "rgba(8,10,30,0.42)" : "rgba(255,255,255,0.03)") : "#FAF7FF");
  r.setProperty("--popover", t.isDark ? "#17172A" : "#FFFFFF");
  r.setProperty("--hover", t.isDark ? "rgba(255,255,255,0.08)" : "rgba(28,21,48,0.06)");
  r.setProperty("--soft", t.isDark ? t.card : "#EEF0F7");
  r.setProperty("--np-bg", t.isDark ? `linear-gradient(135deg, ${t.bg.join(", ")})` : "#EEF0F7");
  r.setProperty("--shadow", t.isDark ? "0 10px 30px rgba(0,0,0,0.45)" : "0 10px 30px rgba(60,40,120,0.16)");
  document.documentElement.dataset.dark = String(t.isDark);
  document.documentElement.style.colorScheme = t.isDark ? "dark" : "light";
}

export function formatTime(t: number | undefined) {
  if (t === undefined || !Number.isFinite(t) || t < 0) return "0:00";
  const s = Math.floor(t);
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}
