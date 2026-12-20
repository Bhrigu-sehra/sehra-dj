// Talks to the native Android player (src-tauri/plugins/sehra-audio). Only used on Android,
// where music has to keep playing with the screen off and show lock screen controls.

import { addPluginListener, invoke } from "@tauri-apps/api/core";
import { isTauri } from "../api/jellyfin";

export const isAndroid = isTauri && /Android/i.test(navigator.userAgent);

export interface NativeItem { id: string; src: string; title: string; artist: string; album?: string; artwork?: string }
export interface NativeState { id?: string; playing: boolean; wantsToPlay: boolean; buffering: boolean; ended: boolean; position: number; duration: number }

const call = (cmd: string, args?: Record<string, unknown>) =>
  invoke(`plugin:sehra-audio|${cmd}`, args).catch((e) => console.warn("sehra-audio", cmd, e));

export const native = {
  load: (items: NativeItem[], position: number, play: boolean) => call("load", { items, position, play }),
  upcoming: (items: NativeItem[]) => call("upcoming", { items }),
  play: () => call("play"),
  pause: () => call("pause"),
  seek: (position: number) => call("seek", { position }),
  repeatOne: (on: boolean) => call("repeat_one", { on }),
  volume: (value: number) => call("volume", { value }),
  stop: () => call("stop"),
  on<T>(event: "state" | "advanced" | "action" | "error", fn: (p: T) => void) {
    return addPluginListener<T>("sehra-audio", event, fn);
  },
};
