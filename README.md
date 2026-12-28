# ClipsMemojiFix

Small Objective-C runtime tweak adapted from `AnimojiStudio`'s `MemojiSupport.m` to:
1. Redirect `AvatarPersistence` from the private `avatard` XPC daemon to a local CoreData store (`Documents/MemojiStore/`), preventing the 10-second `NSXPCStore` freeze / `0x8BADF00D` watchdog kill.
2. Disable CloudKit mirroring for AvatarPersistence.
3. Fall back to `+[AVTAnimoji animojiNamed:]` inside `-[JFXAnimojiEffectRenderer createNewRendererForPuppet:]` for built-in Animojis (`fox`, `chicken`, `unicorn`, `robot`, `alien`, etc.).

## How to build on GitHub Actions (no Mac required)
1. Create a new repository on GitHub (public or private).
2. Upload these files preserving the folder structure:
   - `ClipsMemojiFix.m`
   - `.github/workflows/build.yml`
3. Open the **Actions** tab → click **Build ClipsMemojiFix.dylib** → wait ~30 seconds.
4. Click the finished run → download the **ClipsMemojiFix** artifact and unzip `ClipsMemojiFix.dylib`.

## How to inject on Windows
Use **Sideloadly** with the IPA that has the Memoji tab enabled (e.g. `Clips_3_1_7_localfx.ipa` or an audio-fixed build with the Memoji tab kept enabled):
- Open Sideloadly → expand **Advanced Options** → **Inject dylibs/frameworks** → select `ClipsMemojiFix.dylib` → sideload!

## Note on iOS 27
Every hook uses `NSClassFromString` and logs via `os_log` (`subsystem: "com.clipsmemojifix"`), so if Apple renamed any private selector in iOS 27 it safely logs the missing selector instead of crashing.
