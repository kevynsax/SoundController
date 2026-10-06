# SoundTarget

macOS menu bar app for **per-application audio routing**: send each app's sound to a different output device, with its own volume. Example: your music keeps playing on your speakers while your son watches a video with sound going only to his earphones.

Requires **macOS 26 (Tahoe)** — set in `Package.swift`. The underlying Core Audio process-tap API needs 14.4+, but the project targets 26 to use the current SDK features (Liquid Glass controls, etc.).

## Project structure

```
Package.swift                  two targets: thin executable + library
Sources/SoundTarget/           executable: just SoundTargetApp.swift (entry point, MenuBarExtra)
Sources/SoundTargetKit/        library: all the real code
  AudioController.swift        central state: app list, device list, route configs
  AppRoute.swift               Core Audio plumbing: tap -> aggregate -> IO proc
  CoreAudioSupport.swift       property-reading helpers (CoreAudioUtils)
  Models.swift                 AudioApp, OutputDevice, RouteConfig
  ContentView.swift            the menu bar panel UI
  ButtonOnList.swift           reusable hoverable row button (footer links)
Resources/Info.plist           bundle metadata + audio-capture usage description
build-app.sh                   builds a standalone .app bundle
```

The executable/library split exists so **Xcode Previews work** (previews can't run on SPM executable targets).

## Development (Xcode)

```bash
open Package.swift
```

- **Run the app:** scheme `SoundTarget`, ⌘R. Xcode replaces the running instance, so no duplicate menu bar icons.
- **Live previews while styling:** scheme `SoundTargetKit`, open `ContentView.swift`, ⌥⌘↩ to show the canvas. Previews follow the scheme — the wrong scheme gives the `ENABLE_DEBUG_DYLIB` error.
- New views go in `Sources/SoundTargetKit/`. Only types the executable touches directly (`ContentView`, `AudioController`) need to be `public`.

## Standalone build

```bash
./build-app.sh --run
```

Builds `build/SoundController.app` (ad-hoc signed) and launches it through LaunchServices, quitting any running copy first. Do not run `build/SoundController.app/Contents/MacOS/SoundController` directly: macOS then attributes System Audio Recording permission to the terminal, and app routing is denied. To keep it permanently, drag it into `/Applications` and add it to Login Items.

## First use

The first time you route an app, macOS asks for **System Audio Recording** permission — required to capture an app's audio (that's how rerouting works). Grant it in the prompt, or later in System Settings → Privacy & Security → Screen & System Audio Recording. Relaunch after granting if needed.

## Usage

Click the menu bar icon:

- Every open (Dock-visible) app is listed; background processes appear only while playing.
- The dropdown picks the output device for that app. "Default" = follow the system output. The current default device is hidden from the list (it's what "Default" means).
- Virtual devices (e.g. loopback drivers) are filtered out, matching the system sound widget.
- The slider sets that app's individual volume.
- Footer links open Sound Settings and Audio MIDI Setup.

Apps set to "Default" at full volume play normally (untouched). Pick another device or lower the volume and SoundTarget taps that app's audio, mutes its normal output, and replays it on the chosen device with your gain applied. If the app isn't playing yet, the route starts automatically when it does.

## How it works

- `CATapDescription` + `AudioHardwareCreateProcessTap` create a tap on the app's audio processes with `.mutedWhenTapped` (silences the original output).
- A private aggregate device combines the tap with the chosen output device.
- One realtime IO proc copies tap input → device output, applying the volume gain.
- Helper processes are grouped under their parent app (prefix match plus an alias table — e.g. Safari's audio actually comes from `com.apple.WebKit.GPU`) and mixed into one stereo tap.

## Limitations

- **Chrome PWAs (e.g. Jellyfin installed from Chrome) are not separable**: Chrome plays all audio — every tab and PWA — through one shared audio process, so routing it routes *all* of Chrome. Workarounds: route all of Chrome and browse elsewhere, or use the Jellyfin desktop app / Firefox, which are independently routable.
- Apps protected by DRM-related restrictions may not allow tapping.
- If the tap's sample rate and the target device's rate differ a lot, you may hear artifacts; setting both devices to the same rate in Audio MIDI Setup fixes it.
- Unsigned ad-hoc build: Gatekeeper may warn on first launch (right-click → Open).
