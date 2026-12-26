# Development

The app uses SwiftUI, AVFoundation, Vision and Core Image, with no third-party libraries.

## Project layout

| Folder | What it holds |
|---|---|
| `CameraCore` | The camera, beauty effects and interface, shared by the app and the Lock Screen camera |
| `BeautyCam` | The app, its Shortcuts actions, and its page in the Settings app |
| `BeautyCamCapture` | The camera that opens while the iPhone is locked |
| `BeautyCamControls` | The Lock Screen and Control Center button |
| `CameraIntent` | The action that opens the camera and the translations, needed by all three |
| `Config` | Name, bundle ID, team, icon and version |

## Your own settings

`Config/App.xcconfig` holds the defaults. Values in `Config/Local.xcconfig`, which git ignores, replace them.

To use your own icons without committing them, put them in `BeautyCam/Personal.xcassets`, also ignored, and set `APP_ICON_NAME`.
`scripts/refresh.sh` uses `AppIcon18`, `AppIcon26` or `AppIcon27` from there if one matches the iPhone's iOS version.
`scripts/generate-icon.swift` draws the standard icon, and `scripts/generate-hero.swift` the README picture.
The person in `docs/images` was made with AI and isn't real.

## Translations

The app is in English and Spanish. Text in code goes in `CameraIntent/Localizable.xcstrings`, permission messages in each
`InfoPlist.xcstrings`, and Siri phrases in `BeautyCam/AppShortcuts.xcstrings`. String catalogs don't work in `Settings.bundle`,
so its page uses a `Root.strings` file for each language.

## Testing

Press <kbd>⌘</kbd> <kbd>U</kbd>, or run:

```sh
xcodebuild test -project BeautyCam.xcodeproj -scheme BeautyCam -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'
```

The simulator has no camera and can't outline people, so check the live preview, blur, zoom and recording on a device.
These environment variables work in the simulator:

| Variable | Effect |
|---|---|
| `BEAUTYCAM_SAMPLE` | Shows the photo at this path as the preview |
| `BEAUTYCAM_STYLE` | `classic`, `glass` or `strip`: the iOS 18, 26 or 27 layout |
| `BEAUTYCAM_MODE` | `photo`, `portrait`, `video`, `slowMotion`, `timeLapse` or `cinematic` |
| `BEAUTYCAM_FRONT` | Shows the front camera's options |
| `BEAUTYCAM_PANEL` | Opens a control, such as `beauty` |
| `BEAUTYCAM_COMPARE` | With `BEAUTYCAM_PANEL`, turns on Compare |

## Renew free signing

A free Apple Account signs apps for 7 days. Your Mac can renew the app without losing its settings:

1. Set up `Config/Local.xcconfig` as described in the [README](../README.md#run-it-on-your-iphone), and pair the iPhone with Xcode.
2. Create `Config/refresh.local` containing `DEVICE="Your iPhone's name"`.
3. Run `scripts/refresh.sh` to install or renew now. `--status` shows the time left.
4. Run `scripts/install-refresh-agent.sh` to check every day and renew when 3 days or fewer remain. `--uninstall` turns it off.

The Mac must be on, and the iPhone unlocked and on the same Wi-Fi or connected by cable.

## Good to know

- Photos with beauty or a crop are saved without HDR. With both off, the camera's original file is saved.
- Video with beauty records in HD at up to 30 fps. Slo-mo and Cinematic have no beauty effects.
- If a camera doesn't offer the chosen video speed, the closest one is used. For example, front cameras with only 120 fps slo-mo use that when 240 is chosen.
- Background blur uses Apple's `CIDepthBlurEffect`. It needs depth, which limits zoom. When there is a person, the live preview uses their outline
  instead, because live depth trails behind the picture. Saved photos use the full depth.
- Triple cameras measure depth without their telephoto, so at its zoom the app changes to the wide and telephoto pair, which rebuilds the session.
- Portrait photos are saved sharp with their depth, and the blurred picture is added as an edit, so Revert in Photos gives back the sharp one.
  EXIF `CustomRendered` 8 (Portrait) gives them the Portrait label. iOS refuses edits in Photos' own format from other apps, so in its editor
  Portrait can't start on. In Photo mode, blur is part of the picture.
- Square front cameras call a much closer view 1x than Apple's Camera does, so theirs is matched to the usual front view.
- iOS has no way to open one photo in the Photos app, so `LastShotViewer.swift` shows the latest ones.
- Lighten matches the skin color of each face within the outline of the people in the picture, so necks and hands follow.
- Defaults in `Settings.bundle` must match `Preferences.swift`. A test checks this.
