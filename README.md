<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="Cleanori's icon">
</p>

<h1 align="center">Cleanori</h1>

<p align="center">
  A small macOS cleaner for developers. It finds caches and builds that tools can regenerate, big and duplicate files,<br>
  and what apps leave behind, and shows where your disk space goes.
</p>

## Install

Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/ahmadanshori/cleanori/main/install.sh | bash
```

Cleanori needs macOS 15 Sequoia or later, on Apple Silicon or Intel.

| | |
|---|---|
| **Update** | Quit Cleanori and run the same command again. Your settings and permissions stay. |
| **Install elsewhere** | Put `CLEANORI_APP_DIR=~/Applications` before `bash` in the command. The folder has to exist. |
| **Remove** | Quit Cleanori and move it from Applications to the Trash. Its logs are in `~/Library/Logs/Cleanori`. |

[install.sh](install.sh) downloads the [latest release](https://github.com/ahmadanshori/cleanori/releases/latest), checks
that it carries Cleanori's own signature and was not changed since, and puts it in `/Applications`, without `sudo`. If
anything is wrong it stops, and the copy you have stays as it was.

Cleanori is **not notarized by Apple**. macOS usually does not say so, because it only checks apps that a browser
downloaded; the signature check above is what stands in for it. If you download the zip from the releases page yourself,
macOS blocks the first start: open **System Settings → Privacy & Security** and click **Open Anyway**. If you would rather
trust neither, [build it yourself](#build-from-source).

## Give it Full Disk Access

Open Cleanori's **Settings** (⌘,) and click **Open…** beside Full Disk Access. The same button shows up wherever the
permission is missing. Up to macOS 27.2 it opens the page itself; turn Cleanori on there, then quit and reopen it. macOS
27.3 no longer lets an app open that page, so Cleanori opens **Privacy & Security** and shows the steps in a small window:

1. Click **Full Disk Access** in the list.
2. Turn on **Cleanori**, or click **+** and choose it in Applications.
3. Click **Bypass System Protections**, confirm each line, then **Turn On Full Disk Access**. (**Choose Folders** gives
   Cleanori only those folders; it skips what else macOS protects.)
4. Click **Quit & Reopen**.

Cleanori works without it, but macOS then asks for each protected folder, some sizes are only estimates (marked `≈`), and
the Uninstaller cannot move what sandboxed apps keep in `~/Library/Containers` and `Group Containers`. Removing an app may
need **App Management** too; its button opens that page directly.

## What it does

- **Developer Junk**: caches and builds of the tools you use.
  - *Projects*: `node_modules`, Android and iOS builds, `.next`, `.expo`, Rust `target`, Flutter, Swift `.build`
  - *Tools*: Xcode DerivedData, npm, pnpm, Yarn, Bun, Cargo, Go, Gradle, CocoaPods, pip and other tool caches,
    unavailable iOS simulators
  - *Never ticked for you*: browser, Electron and app caches, Hugging Face models, old SDKs, DeviceSupport, Archives,
    Android emulators
- **Large Files**: files of 100 MB or more in your home folder, oldest-opened first.
- **Duplicates**: files of 1 MB or more with exactly the same content, whatever their names. One copy always stays.
- **Uninstaller**: your apps with what each keeps in your home folder. Remove one together with the leftovers you choose.
- **Disk Map**: the biggest folders as bubbles; click one to look inside. It only shows sizes.

Projects are searched in `~/Developer`, `~/Projects`, `~/Code` and similar folders that exist. Choose your own in
**Settings → Project folders**.

## What it deletes

Nothing goes before you have seen the list and confirmed it. Cleanori comes with no warranty (see the license), so look the
list over first.

| | How | What stays |
|---|---|---|
| **Caches and builds that tools make again** | Deleted permanently | Builds of projects you worked on recently start unticked |
| **Archives, SDKs, emulators, app caches, models** | Trash | |
| **Large Files** | Trash | Nothing is ticked until you choose |
| **Duplicates** | Trash | One copy of every file; it is read again right before the others go |
| **Apps and their leftovers** | Trash, the app first | If the app cannot be moved, its leftovers stay |

- It works only inside your home folder. The one exception is an app you remove with the Uninstaller.
- What an app is still using is locked: DerivedData while Xcode runs, a browser's cache while it is open, Gradle caches
  while a Gradle daemon runs, an app that has not quit.
- **Developer Junk** lists a folder in `~/Library/Caches` only when it is named after an installed app, a bundle ID or a
  known tool. Unavailable simulators are deleted with `xcrun simctl`.
- **Uninstaller** ticks only leftovers that carry the app's own bundle ID. Apps that need an administrator (many from the
  App Store) or sit in a folder of their own inside Applications cannot be removed here; use Finder for those.
- **Duplicates** does not search Library, hidden folders, project folders, Python and Conda environments, Zotero and
  Calibre folders or other volumes, and does not download what is only in iCloud. Copies in Pictures and in the Music,
  iTunes and TV libraries are listed but locked. Copies that macOS stores only once (Duplicate in Finder) are marked
  "shares space": removing one frees little or nothing.
- Every action is written to `~/Library/Logs/Cleanori/clean-YYYY-MM-DD.jsonl`.

## Build from source

You need Xcode 26 (Swift 6.2) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ahmadanshori/cleanori.git
cd cleanori
xcodegen generate
open Cleanori.xcodeproj
```

The core logic lives in the `CleanoriCore` Swift package and has its own tests:

```bash
swift test --package-path Packages/CleanoriCore
```

| Script | |
|---|---|
| `scripts/make-release.sh` | Builds a universal (Apple Silicon and Intel) release, signs it and zips it for a GitHub release |
| `scripts/test-install.sh` | Tests `install.sh` with that zip in a temporary folder |
| `scripts/make-app-icon.swift` | Redraws the app icon |

## License

MIT. See [LICENSE](LICENSE).
