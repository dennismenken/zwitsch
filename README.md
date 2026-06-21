# Zwitsch

A native macOS menu bar app for managing multiple named CLAUDE.md profiles and switching the active one with a single click.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: macOS 26+](https://img.shields.io/badge/Platform-macOS%2026%2B-lightgrey.svg)](#build-from-source)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://www.swift.org)

Switch your CLAUDE.md without making a tweet about it. It is pronounced switch; the spelling is what happens when a German says it and a bird interrupts. More on that in [About the name](#about-the-name).

<img src="Sources/App/Assets.xcassets/AppIcon.appiconset/icon_1024.png" alt="Zwitsch icon" width="128" />

## Features

- Keep multiple named CLAUDE.md profiles and switch the active one from the menu bar. Activating a profile writes it to `~/.claude/CLAUDE.md` atomically and backs up the previous contents first.
- Version every profile with built-in snapshots. Compare any two snapshots with an inline diff and restore an earlier one when you need it.
- Detect drift: when the active file is changed outside the app, Zwitsch notices and offers to adopt the external content or discard it and restore its own version.
- Edit profiles in a native split Markdown editor: source on the left with line numbers and syntax highlighting, a live preview on the right, a floating bubble toolbar to format the current selection, and click-to-caret mapping that moves the cursor in the source when you click in the preview.
- Launch at login via `SMAppService`, toggleable from the settings sheet.

## Installation

### Build from source

Requirements:

- macOS 26.0 or newer
- Xcode 26.2 (Swift 6.2)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

The Xcode project is generated from `project.yml`, so it is not checked in. XcodeGen produces it on demand and Swift Package Manager resolves the single dependency (`apple/swift-markdown`) automatically.

```sh
make build   # generate the project and run a Debug build
make test    # run the test suite
make app     # Release build, ad-hoc codesign, copy Zwitsch.app into ./build
```

`make build` and `make test` call `scripts/build.sh` (pass `--test` to run the suite). When the build finishes, the app bundle from `make app` lives at `build/Zwitsch.app`; move it into `/Applications` if you want to keep it.

### Homebrew tap

A Homebrew tap is the intended distribution channel. See [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) for the tap name and install command.

The released build is signed ad hoc and is not notarized. On first launch macOS Gatekeeper will refuse to open it directly. Open it once through Finder with right-click and Open, or clear the quarantine attribute manually:

```sh
xattr -dr com.apple.quarantine /Applications/Zwitsch.app
```

After that it launches normally.

## Usage

Zwitsch runs as a menu bar item with no Dock icon (`LSUIElement`). Click the Zwitsch icon in the menu bar to open the panel. From there you can:

- Select a profile to make it active. The chosen profile is written to `~/.claude/CLAUDE.md`.
- Create, rename, and remove profiles.
- Open a profile's version history to diff and restore snapshots.
- Open the editor for the selected profile.
- Reach the settings sheet to toggle launch at login, drift watching, and a confirmation prompt before activating a profile.

When the active file is changed outside the app, a drift banner appears in the panel with a choice to adopt the external content into the active profile or discard it and restore the app's version.

In the editor:

- Type on the left. The source pane is the single source of truth.
- Select text on the right and the bubble toolbar appears above the selection to apply formatting.
- Click anywhere in the preview to move the caret to the matching position in the source.

## How it works

The literal Markdown string is the single source of truth. The `Markdown` module (`apple/swift-markdown`) parses that string for read-only purposes: rendering the preview, syntax highlighting, and building a position map between source and preview. There is no lossy re-serialization back from the AST, so your source text is never rewritten behind your back.

Profiles live under `~/Library/Application Support/de.init4.Zwitsch/`, with a `library.json` index at the root and a `profiles/` directory containing one subdirectory per profile, each holding `current.md` and a `versions/` folder. Each snapshot is stored as its own immutable Markdown file alongside an ordered index, and snapshots are append-only; restoring one simply loads its literal content.

Activation writes to `~/.claude/CLAUDE.md` through a temporary file and `FileManager.replaceItemAt`, so the destination is never observed in a half-written state, and the previous contents are preserved in a timestamped backup sidecar before each overwrite. A `DispatchSource` file watcher on the active file surfaces external changes as drift.

## Development

The project is defined in `project.yml` and generated with XcodeGen; the generated `Zwitsch.xcodeproj` and the `build/` directory are not tracked. Run `make generate` to produce the project, or just use `make build`.

Project structure:

```
Sources/App         App entry point, AppDelegate, Info.plist, entitlements, assets
Sources/Model       Profile, ProfileLibrary, VersionStore, ActiveFileManager,
                    FileWatcher, LoginItem, Settings
Sources/MenuBar     Menu bar panel, profile rows, dialogs and sheets
Sources/Editor      Split editor, renderer, highlighter, source map, commands,
                    sync engine, bubble toolbar, text views, window controller
Sources/Versioning  Version history and diff views
Tests               Swift Testing suites
tools               icongen.swift, the icon generator
```

Tests use [Swift Testing](https://github.com/swiftlang/swift-testing) (`import Testing`): 151 tests across 10 test files. Run them with `make test`.

The app and tray icons are generated from `Zwitsch.svg` by `tools/icongen.swift`, a self-contained generator that parses the SVG path data into Core Graphics paths with no external renderer. It produces the coral squircle app icon and the template tray icon. The 1024 px preview committed to the repository lives at `Sources/App/Assets.xcassets/AppIcon.appiconset/icon_1024.png`.

The app targets macOS 26.0, is not sandboxed, and ships as a menu bar agent (`LSUIElement`). Its only dependency is `apple/swift-markdown`.

## About the name

Zwitsch is German and is pronounced like the English word switch, /swɪtʃ/. It also echoes zwitschern, the chirping of birds, so the name lands somewhere between a switch and a tweet. The app is a profile switcher that happens to sound like a bird. That is the whole joke; the menu bar itself just shows the Zwitsch Z mark.

## License

Zwitsch is released under the MIT License. Copyright 2026 Dennis Menken (dennis@init-4.de), init4. See [LICENSE](LICENSE) for the full text.
