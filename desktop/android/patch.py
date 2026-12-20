"""Adjusts the Android project that `tauri android init` generates (run in CI after init).

- allows plain http, since Jellyfin at home usually isn't https
- signs release builds with the sideload key, so every new .apk installs over the old one
- swaps in our MainActivity (keeps the app out from under the status and navigation bars)
"""
import pathlib, re, shutil, sys

here = pathlib.Path(__file__).resolve().parent
gen = here.parent / "src-tauri" / "gen" / "android"
gradle = gen / "app" / "build.gradle.kts"
s = gradle.read_text()

s = s.replace('manifestPlaceholders["usesCleartextTraffic"] = "false"', 'manifestPlaceholders["usesCleartextTraffic"] = "true"')

signing = f'''
    signingConfigs {{
        create("release") {{
            storeFile = file("{(here / 'sehradj.keystore').as_posix()}")
            storePassword = "sehradj-sideload"
            keyAlias = "sehradj"
            keyPassword = "sehradj-sideload"
        }}
    }}
'''
s = s.replace("android {\n", "android {\n" + signing, 1)
s = s.replace('getByName("release") {', 'getByName("release") {\n            signingConfig = signingConfigs.getByName("release")', 1)
gradle.write_text(s)

acts = list((gen / "app" / "src" / "main" / "java").rglob("MainActivity.kt"))
if len(acts) != 1:
    sys.exit(f"expected one MainActivity.kt, found {acts}")
shutil.copy(here / "MainActivity.kt", acts[0])
print("patched", gradle, acts[0])
