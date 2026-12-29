//! Native playback on Android. On Windows and Mac the app plays through the web view,
//! so this plugin only does something on Android.
use tauri::{
    plugin::{Builder, TauriPlugin},
    Runtime,
};

pub fn init<R: Runtime>() -> TauriPlugin<R> {
    Builder::new("sehra-audio")
        .setup(|_app, _api| {
            #[cfg(target_os = "android")]
            {
                let _ = _api.register_android_plugin("app.sehra.audio", "SehraAudioPlugin")?;
            }
            Ok(())
        })
        .build()
}
