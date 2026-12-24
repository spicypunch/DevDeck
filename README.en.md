# DevDeck

[한국어](README.md) · **English**

A lightweight native macOS app for the few things I still opened Android Studio for: **build and run, device logs, screenshots, screen recordings and Git**. Android, iOS and Flutter, in one window.

![A failed build, with Copy errors](docs/build.jpg)

## Why I made this

Most of my code is written with AI tools now, so I rarely need an IDE's editor. I still kept Android Studio open all day, just to:

- read Android and iOS logs
- take a screenshot or recording, then save it or copy it to the clipboard
- see changed files, check out branches and merge
- press Run

That is a lot of memory for a small set of features. On my machine (an Apple silicon Mac with 16 GB of RAM), measured at the same time with `footprint`:

| | Memory |
|---|---|
| Android Studio | about 2.9 GB |
| DevDeck | about 110 MB |

These are single measurements, not a benchmark. Gradle, emulators and simulators still use their own memory.

## Features

**Build and run**

- Reads the run configurations you already have, so there is nothing to set up:
  - Android: Gradle configurations saved by Android Studio (`.run`, `.idea`). Without any, it offers `installDebug` and can ask Gradle for every variant
  - iOS: Xcode schemes, including their build configuration
  - Flutter: saved configurations with their `--dart-define` and flavor, plus debug, profile and release modes
- Pick a device and a configuration. The last choice is remembered per project and platform
- Builds, installs, launches, then opens that device's logs
- Hot reload and hot restart for Flutter
- Shortcuts: ⌘R to run or hot reload, ⇧⌘R to hot restart, ⌘. to stop
- **오류 복사** (Copy errors) copies just the failing lines, ready to paste into an AI tool

**Logs**

- Android devices and emulators, USB-connected iPhones, and iOS simulators
- Filter by app, level and text. Separate words with spaces to require all of them, use `-word` to exclude, and `tag:name` to match tags
- Unpacks [Kermit](https://github.com/touchlab/Kermit) `println` output (`Debug: (Tag) message`) into its real level and tag
- Shows `println` output on iOS by launching the app attached to a console
- Keeps the latest 50,000 lines on screen and writes the full log to a file

![Logs](docs/logs.jpg)

**Screenshots and recordings**

- Works on Android, iPhone and the iOS simulator at native resolution
- Preview, then save or copy to the clipboard
- Android recordings can run past the 3-minute `screenrecord` limit and keep real time even when the screen is still

**Project list**

- Pin the projects you open most to the top, and drag to reorder. Unpinning puts a project back where it was

**Git**

- Changed files, diffs, staging by file, commit, amend
- Fetch, pull (fast-forward, merge or rebase) and push
- Check out, create, merge and delete branches
- Resolve conflicts by choosing a side, or continue or abort the merge
- Stash, history and revert commits

![Git: resolving a merge conflict](docs/git.jpg)

## Requirements

- macOS 14 or later
- Xcode, to build the app and for iOS features
- Android SDK for Android. Building also needs a JDK; when `JAVA_HOME` is not set, DevDeck picks an installed one that your Gradle version supports, starting with the one inside Android Studio
- Flutter SDK for Flutter projects
- [libimobiledevice](https://libimobiledevice.org) for iPhones: `brew install libimobiledevice`

## Install

There is no prebuilt download yet. Build it from source:

```bash
git clone https://github.com/spicypunch/DevDeck.git
cd DevDeck
./scripts/build-app.sh
open dist/DevDeck.app
```

Add `--install` to also copy the app to `/Applications`. The script signs with your Apple Development certificate if you have one, and falls back to ad-hoc signing.

`adb` is looked up in `$ANDROID_HOME`, `~/Library/Android/sdk`, then Homebrew.

## Good to know

- The app's interface is in Korean only for now.
- iOS `println` output never reaches the system log. Press **앱 실행 + println** (Launch app + println) to restart the app with a console attached.
- Building runs `gradlew`, `xcodebuild` and `flutter run`, so it uses as much memory as those tools do. One project builds at a time, and **Gradle 끄기** (Stop Gradle) in the ••• menu frees Gradle's memory afterwards.
- There is no debugger. Use Android Studio or Xcode for breakpoints and profiling.
- Running on an iPhone needs signing already set up in Xcode.
- iPhone capture uses the same path as QuickTime. macOS asks for camera permission, and the status bar always shows 9:41.
- If two connected iPhones have the same name, connect only one of them to capture.
- Full logs stay in `~/Library/Caches/DevDeck/Logs` for 3 days. They contain whatever your app logs, so be careful when sharing them.
- Discarding a change moves the current file to the Trash first.
- Force push and force-deleting unmerged branches are left out on purpose.
- DevDeck makes no network requests of its own. Only the Git commands and builds you run do.

## Development

Written in Swift with SwiftUI and AppKit, with no third-party Swift packages.

```bash
swift test                                          # run configurations, log parsing, and Git in temporary repositories
DEVDECK_DEVICES=1 swift test --filter DeviceTests   # records from connected devices
```

| Path | Contents |
|---|---|
| `Sources/DevDeckCore` | Processes, builds, log parsing, devices, capture, Git |
| `Sources/DevDeck` | The app's interface |
| `Tests` | Tests |
