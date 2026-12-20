const COMMANDS: &[&str] = &[
    "register_listener",
    "remove_listener",
    "load",
    "upcoming",
    "play",
    "pause",
    "seek",
    "repeat_one",
    "volume",
    "stop",
];

fn main() {
    tauri_plugin::Builder::new(COMMANDS).android_path("android").build();
}
