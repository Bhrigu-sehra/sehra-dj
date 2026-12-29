#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        // Lets the app talk to the Jellyfin server at any address you type in, without browser CORS limits.
        .plugin(tauri_plugin_http::init())
        // Keeps a socket open to Jellyfin so it (and the Sehra voice assistant) can play, pause and skip here.
        .plugin(tauri_plugin_websocket::init())
        // Native playback on Android (background music, lock screen controls). Does nothing on Windows and Mac.
        .plugin(tauri_plugin_sehra_audio::init())
        .run(tauri::generate_context!())
        .expect("error while running Sehra DJ");
}
