# DevDeck

**English** · [한국어](README.ko.md)

A lightweight native macOS app for the few things I still opened Android Studio for: **device logs, screenshots, screen recordings and Git**. Android and iOS, in one window.

![Git: resolving a merge conflict](docs/git.jpg)

## Why I made this

Most of my code is written with AI tools now, so I rarely need an IDE's editor. I still kept Android Studio open all day, just to:

- read Android and iOS logs
- take a screenshot or recording, then save it or copy it to the clipboard
- see changed files, check out branches and merge

That is a lot of memory for a small set of features. On my machine (an Apple silicon Mac with 16 GB of RAM), measured at the same time with `footprint`:

| | Memory |
|---|---|
| Android Studio | about 2.9 GB |
| DevDeck | about 110 MB |

These are single measurements, not a benchmark. Gradle, emulators and simulators still use their own memory.

## Features

**Logs**

- Android devices and emulators, USB-connected iPhones, and iOS simulators
- Filter by app, level and text. Separate words with spaces to require all of them, use `-word` to exclude, and `tag:name` to match tags
- Unpacks [Kermit](https://github.com/touchlab/Kermit) `println` output (`Debug: (Tag) message`) into its real level and tag
- Shows `println` output on iOS by launching the app attached to a console
- Keeps the latest 50,000 lines on screen and writes the rest to a file

**Screenshots and recordings**

- Works on Android, iPhone and the iOS simulator at native resolution
- Preview, then save or copy to the clipboard
- Android recordings can run past the 3-minute `screenrecord` limit and keep real time even when the screen is still

**Git**

- Changed files, diffs, staging by file, commit, amend
- Fetch, pull (fast-forward, merge or rebase) and push
- Check out, create, merge and delete branches
- Resolve conflicts by choosing a side, or continue or abort the merge
- Stash, history and revert commits

![Logs](docs/logs.jpg)

## Requirements

- macOS 14 or later
- Xcode, to build the app and for iOS features
- Android SDK platform-tools (`adb`) for Android
- [libimobiledevice](https://libimobiledevice.org) for iPhones: `brew install libimobiledevice`

## Build and run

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
- iPhone capture uses the same path as QuickTime. macOS asks for camera permission, and the status bar always shows 9:41.
- If two connected iPhones have the same name, connect only one of them to capture.
- Full logs stay in `~/Library/Caches/DevDeck/Logs` for 3 days. They contain whatever your app logs, so be careful when sharing them.
- Discarding a change moves the current file to the Trash first.
- Force push and force-deleting unmerged branches are left out on purpose.
- DevDeck makes no network requests of its own. Only the Git commands you run contact your remotes.

## Development

Written in Swift with SwiftUI and AppKit, with no third-party Swift packages.

```bash
swift test                                          # parsers, and Git against temporary repositories
DEVDECK_DEVICES=1 swift test --filter DeviceTests   # records from connected devices
```

| Path | Contents |
|---|---|
| `Sources/DevDeckCore` | Processes, log parsing, devices, capture, Git |
| `Sources/DevDeck` | The app's interface |
| `Tests` | Tests |
