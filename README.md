# Cleanori

A small macOS cleaner for developers. Cleanori finds caches and builds that tools can regenerate, big files you have
not opened in a while, and shows where your disk space goes.

- **Developer Junk**: Xcode DerivedData, `node_modules`, npm / pnpm / Yarn / Bun / Cargo / Go caches, Gradle caches and
  old wrappers, project builds (Android, iOS, `.next`, `.expo`, Rust `target`, Flutter, Swift `.build`), CocoaPods,
  Homebrew and other tool caches, unavailable iOS simulators, and (unticked by default) browser, Electron and app
  caches, Hugging Face models, old SDKs, DeviceSupport, Archives and Android emulators.
- **Large Files**: files of 100 MB or more in your home folder, oldest-opened first. Nothing is ticked until you choose.
- **Duplicates**: files of 1 MB or more with exactly the same content, whatever their names. Nothing is ticked until you
  choose, and one copy always stays.
- **Uninstaller**: your apps with what each keeps in your home folder. Remove one together with the leftovers you choose.
- **Disk Map**: the biggest folders as bubbles; click one to look inside. It only shows sizes.

## Install

```bash
brew install --cask ahmadanshori/tap/cleanori
```

Cleanori needs macOS 15 Sequoia or later, on Apple Silicon or Intel.

### Opening it the first time

Cleanori is not notarized by Apple, so macOS blocks it the first time you open it:

1. Open Cleanori. macOS says it cannot check it for malicious software; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to "Cleanori was blocked…" and click **Open Anyway**.

If you would rather not do that, build it yourself (see below).

### Full Disk Access

Open Cleanori's **Settings** (⌘,) and click **Open…** beside Full Disk Access. The same button shows up wherever the
permission is missing. Up to macOS 27.2 it opens the page itself; turn Cleanori on there, then quit and reopen it. macOS 27.3
no longer lets an app open that page, so Cleanori opens **Privacy & Security** and shows the steps in a small window:

1. Click **Full Disk Access** in the list.
2. Turn on **Cleanori**, or click **+** and choose it in Applications.
3. Click **Bypass System Protections**, confirm each line, then **Turn On Full Disk Access**. (**Choose Folders** gives
   Cleanori only those folders; it skips what else macOS protects.)
4. Click **Quit & Reopen**.

Removing an app may need **App Management** too; its button opens that page directly.

Without it, macOS asks for each protected folder and some sizes are only estimates (marked `≈`), and the Uninstaller
cannot move what sandboxed apps keep in `~/Library/Containers` and `Group Containers`; its confirmation says so.

## What it deletes

- Only what its built-in catalog finds inside your home folder, and only after you confirm the list. The one thing it
  touches outside your home folder is an app you remove with the Uninstaller.
- Caches and builds that tools download or rebuild on their own are deleted permanently. Unavailable simulators are
  deleted with `xcrun simctl`. Things that cannot be rebuilt or may not be (Archives, SDKs, Android emulators, app
  caches, Hugging Face models) and every Large File go to the Trash.
- The Uninstaller only ever uses the Trash: the app first, then the leftovers you ticked. If the app cannot be moved, its
  leftovers stay. Only what carries the app's own bundle ID starts ticked. Quit an app before you remove
  it. Apps that need an administrator (many from the App Store) or sit in a folder of their own inside Applications
  cannot be removed here; use Finder for those.
- Duplicates only ever uses the Trash. Right before a copy goes, the one that stays is read again; if it changed or is
  gone, nothing of that file is moved. Library, hidden folders, project folders, Python and Conda environments,
  Zotero and Calibre folders and other volumes are not searched, and what is only in iCloud is not downloaded.
  Copies in Pictures and in the Music, iTunes and TV libraries are listed but locked. Copies that macOS stores only once
  (Duplicate in Finder) are marked "shares space": removing one frees little or nothing.
- Anything an app is still using (DerivedData while Xcode runs, a browser's cache while it is open, Gradle caches while a
  Gradle daemon runs) is locked and left alone.
- A folder in `~/Library/Caches` is listed only when it is named after an installed app, a bundle ID or a known tool.
- Every action is written to `~/Library/Logs/Cleanori/clean-YYYY-MM-DD.jsonl`.

Look over the list before you press **Clean**. Cleanori comes with no warranty (see the license).

## Build from source

You need Xcode 26 (Swift 6.2) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
open Cleanori.xcodeproj
```

The core logic lives in the `CleanoriCore` Swift package and has its own tests:

```bash
swift test --package-path Packages/CleanoriCore
```

`scripts/make-release.sh` builds a universal (Apple Silicon and Intel) release and zips it for a GitHub release.
`scripts/make-app-icon.swift` redraws the app icon.

## License

MIT. See [LICENSE](LICENSE).
