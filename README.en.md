<p align="center"><img src="docs/icon.png" width="96" alt=""></p>
<h1 align="center">DevDeck</h1>
<p align="center">
  <b>Build · Logs · Capture · Git</b> in one lightweight Mac window,<br>
  without opening Android Studio
</p>
<p align="center"><a href="README.md">한국어</a> · <b>English</b></p>

![An app built and installed on a device from DevDeck](docs/build.png)

## At a glance

| Feature | What you can do |
|---|---|
| **Build and run** | Pick a device and a configuration, then install and launch |
| **Logs** | Filter by app, level and text |
| **Capture** | Save screenshots and recordings, or copy them to the clipboard |
| **Git** | Commit, branch, merge and resolve conflicts |
| **Pinned projects** | Keep the ones you use most at the top |

Works with Android, iOS and Flutter projects. The app's interface is in Korean only for now.

## Why I made this

Most of my code is written with AI tools now, so I rarely use an IDE's editor. I still kept Android Studio open all day to read logs, take screenshots and switch branches.

That was a lot of memory for so little.

| | Memory |
|---|---|
| Android Studio | about 2.9 GB |
| **DevDeck** | **about 110 MB** |

<sub>Single measurements taken at the same time with <code>footprint</code> on an Apple silicon Mac with 16 GB of RAM. Gradle and Xcode use their own memory while building.</sub>

## Features

### Logs

![Logs](docs/logs.png)

- Android devices and emulators, USB-connected iPhones, and iOS simulators
- In search, `-word` excludes and `tag:name` matches tags
- Shows `println` output on iOS too
- Keeps the latest 50,000 lines on screen and saves the full log to a file

### Screenshots and recordings

![Preview a screenshot, then save or copy it](docs/capture.png)

- Captures and records the device screen at native resolution
- Preview, then save or copy to the clipboard
- Android recordings can run past the usual 3-minute limit

### Git

![Changed files and their diff](docs/git.png)

- Review diffs, stage by file and commit
- Fetch, pull and push
- Create, check out, merge and delete branches
- Resolve conflicts by choosing a side
- Stash changes and revert commits

### Build and run

- Reads the run configurations already saved by Android Studio and Xcode
- Opens the device's logs once the app is running
- Hot reload and hot restart for Flutter
- **오류 복사** (Copy errors) copies just the failing lines, ready to paste into an AI tool

| Shortcut | Action |
|---|---|
| ⌘R | Run, or hot reload while a Flutter app is running |
| ⇧⌘R | Hot restart |
| ⌘. | Stop |

<details>
<summary>Which configurations are read</summary>

<br>

| Project | Source |
|---|---|
| Android | Gradle configurations saved in `.run` and `.idea`, or `installDebug` if there are none |
| iOS | Xcode schemes and their build configuration |
| Flutter | `--dart-define` and flavor from saved configurations |

For Android, **안드로이드 빌드 종류 모두 불러오기** (Load all Android variants) in the ••• menu adds the remaining variants.

</details>

## Install

There is no prebuilt download yet. This builds from source and installs to `/Applications`:

```bash
git clone https://github.com/spicypunch/DevDeck.git
cd DevDeck
./scripts/build-app.sh --install
```

**Requirements**

| For | You need |
|---|---|
| Everything | macOS 14 or later, Xcode |
| Android | Android SDK, plus a JDK to build |
| iPhone | `brew install libimobiledevice` |
| Flutter | Flutter SDK |

## Good to know

- There is no debugger. Use Android Studio or Xcode for breakpoints and profiling.
- Running on an iPhone needs signing already set up in Xcode.
- Full logs stay in `~/Library/Caches/DevDeck/Logs` for 3 days. Be careful when sharing them.

<details>
<summary>More details</summary>

<br>

**Building**
- One project builds at a time. **Gradle 끄기** (Stop Gradle) in the ••• menu frees its memory afterwards.
- When `JAVA_HOME` is not set, DevDeck picks an installed JDK that your Gradle version supports.
- `adb` is looked up in `$ANDROID_HOME`, `~/Library/Android/sdk`, then Homebrew.

**iPhone**
- `println` output never reaches the system log. Press **앱 실행 + println** (Launch app + println) to restart the app and see it.
- macOS asks for camera permission to capture. The status bar always shows 9:41.
- If two connected iPhones have the same name, connect only one of them to capture.

**Logs**
- [Kermit](https://github.com/touchlab/Kermit) `println` output is shown with its real level and tag.

**Git**
- Discarding a change moves the current file to the Trash first.
- Force push and force-deleting unmerged branches are left out on purpose.

**Network and signing**
- DevDeck makes no network requests of its own. Only the Git commands and builds you run do.
- The build script signs with your Apple Development certificate if you have one, and ad hoc otherwise.

</details>

## Development

Written in Swift with SwiftUI and AppKit, with no third-party Swift packages.

```bash
swift test                                          # basic tests
DEVDECK_DEVICES=1 swift test --filter DeviceTests   # records from connected devices
```
