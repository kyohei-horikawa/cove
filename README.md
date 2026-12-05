# Cove

A native macOS file manager for photo culling and development work. *Cove* means a small inlet. This is a personal 0.1.0 preview.

[日本語のREADME](README.ja.md)

## Features

- Browse with Finder, using 1, 2, or 4 panes, per-pane tabs, and named workspaces
- Switch list and tile views, with Material Icon Theme icons, asynchronous photo thumbnails, and an inspector
- Navigate with a path field, breadcrumbs, name search, kind filters (RAW / JPEG / image / video / folder / XMP), column sorting, and display density
- Save favorites, Finder-style color tags (stored only by Cove, not in file xattrs), and presets that reopen a layout plus a set of folders
- Search commands and locations from a palette (`⇧⌘P` / `⌘P`)
- Copy with SHA-256 verification, and move regular files only after that verification (items go to Trash, not permanent deletion)
- Ingest verified ARW files from a camera card into an event folder on an external volume
- Share and AirDrop from menus, the toolbar, and the command palette
- Use Quick Look, Open With (per-extension apps pinned inside Cove only), and optionally set Cove as the default file browser
- Switch the UI between Japanese and English, and between system, light, and dark appearance
- Open the current folder in [Ghostty](https://ghostty.org/) when it is installed
- Use the `cove` launcher and the `cove-files` CLI for listing, stats, metadata, hashing, and thumbnails

RAW thumbnails use an embedded preview when one is available. Cove does not fully develop RAW files.

### Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Path field / parent folder / back and forward | `⌘L` / `⌘↑` / `⌘[` · `⌘]` |
| Move along the breadcrumb | `⌥←` · `⌥→` |
| Search this folder / close search | `⌘F` / `Esc` |
| Command and location palette / location only | `⇧⌘P` / `⌘P` |
| Save workspace | `⇧⌘S` |
| Save current panes as a preset / recall presets 1–9 | `⌃⌘S` / `⌃⇧1`–`9` |
| Zoom in / out / reset | `⌘+` (`⌘=` also works) / `⌘-` / `⌘0` |
| List view / tile view | `⌥⌘1` / `⌥⌘2` |
| New tab / close tab / reopen / previous and next tab | `⌘T` / `⌘W` / `⇧⌘T` / `⇧⌘[` · `⇧⌘]` |
| New folder / rename / Move to Trash | `⇧⌘N` / `Return` / `⌘Delete` (no confirmation) |
| Create a new tag | `⌃⌘T` |
| Copy / paste / move copied items | `⌘C` / `⌘V` / `⌥⌘V` (move asks for confirmation) |
| Copy / move to the opposite pane | `F5` / `F6` (move asks for confirmation) |
| Quick Look / hidden files / copy path | `Space` / `⇧⌘.` / `⌥⌘C` |
| Toggle split view / inspector | `⌘2` / `⌥⌘I` |
| Jump to panes 1–4 / next pane | `Control`+`1`–`4` / `Control`+`Tab` |
| Folder statistics / history / limited undo | `⇧⌘I` / `⇧⌘H` / `⌘Z` |

A longer usage description, including sidebar, tags, presets, and Open With, is in the [Japanese README](README.ja.md#使い方).

## Screenshots

<!-- TODO: add screenshots of the multi-pane browser, inspector, and card-ingest sheet once they are captured for this public repository. The repo does not currently include app screenshots. -->

## Requirements

- macOS 14.0 or later
- Apple Silicon
- Xcode / Swift 6 (developed with Xcode 27.2 and Swift 6.4.2)
- The only external package dependency is [Apple Swift Argument Parser](https://github.com/apple/swift-argument-parser) 1.8.2, fetched on the first build
- File and folder icons include pre-generated PNGs from [Material Icon Theme](https://github.com/material-extensions/vscode-material-icon-theme) v5.40.0 (MIT). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)

## Build and run

```sh
./scripts/build-app.sh
open build/Cove.app
```

The built app is `build/Cove.app`. `./scripts/build-app.sh` signs with a valid `Apple Development` identity from the keychain when one is available (this reduces TCC prompts on rebuild) and falls back to ad-hoc signing (`-`). Override the identity with `COVE_CODESIGN_IDENTITY`. The build is for local use and is not notarized.

Install the `cove` launcher after building (existing files are not overwritten):

```sh
./scripts/install-cli.sh
cove .
cove /path/to/file.ARW
```

The file-operations CLI is named `cove-files` so it does not clash with other project CLIs:

```sh
swift run cove-files list . --search swift
swift run cove-files stats .
swift run cove-files metadata /path/to/photo.ARW
swift run cove-files hash /path/to/file
swift test --package-path Packages/CoveCore
swift test
```

`swift test` covers GUI translation resources, icons, external open, and drop-input behavior. Open `Package.swift` in Xcode to work in the IDE. User state and audit logs are stored in `~/Library/Application Support/Cove/`.

## Architecture

`Packages/CoveCore` is a standalone Swift package that does not import AppKit or SwiftUI. It owns directory listing, file operations, metadata, search, thumbnails, tags, volumes, trash, and card ingest.

`Sources/Cove` is the AppKit + SwiftUI application: windows, split views, list and grid, menus, drag and drop, and Quick Look. Each pane keeps its own navigation, tabs, selection, and filters. Listings refresh through FSEvents.

`Sources/CoveCLI` and `Sources/CoveBench` share the same core for a read-only CLI and synthetic benchmarks.

See [ARCHITECTURE.md](ARCHITECTURE.md) (Japanese) for the full design, plus [REQUIREMENTS.md](REQUIREMENTS.md), [TECH_STACK.md](TECH_STACK.md), [IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md), [docs/VERIFICATION.md](docs/VERIFICATION.md), and [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

## Privacy

Cove does not send local files to a network service. It does not edit original RAW files or third-party catalogs. Tags are stored only in `~/Library/Application Support/Cove/tags.json` and are not written as file extended attributes. RAW thumbnails use an embedded preview when one exists; Cove does not fully develop RAW.

## Status

Personal 0.1.0 preview. Cove is meant to coexist with Finder, not replace it. There is no App Store build and no notarization.

Implemented highlights include multi-pane browsing, workspaces, presets, tags, verified ARW card ingest, Share/AirDrop, and bounded thumbnail caching. Still unimplemented, among other items: a gallery view, related-file grouping (RAW/JPEG/XMP), full event-folder templates beyond card ingest, batch rename, EXIF-criteria search and smart folders, copy undo, in-flight transfer cancel, and a transfer or backup queue. See [docs/KNOWN_LIMITATIONS.md](docs/KNOWN_LIMITATIONS.md).

Folder and symlink moves are not supported. `⌘Delete` moves items to Trash without confirmation; the File menu and context-menu Delete commands ask first.

## License

MIT. See [LICENSE](LICENSE).
