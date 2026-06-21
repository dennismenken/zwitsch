# Contributing to Zwitsch

Thank you for your interest in improving Zwitsch. This document explains how to
set up the project, run the test suite, follow the coding conventions, and
submit changes.

By participating in this project you agree to abide by the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Prerequisites

- macOS 26.0 or newer
- Xcode 26.2 or newer (ships the Swift 6.2 toolchain)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), installed via Homebrew:

  ```sh
  brew install xcodegen
  ```

The Xcode project (`Zwitsch.xcodeproj`) is generated from `project.yml` by
XcodeGen and is therefore not checked into version control. Generate it before
opening the project in Xcode.

The only third-party dependency is [apple/swift-markdown](https://github.com/apple/swift-markdown)
(branch `release/6.0`). It is declared in `project.yml` and resolved
automatically by Swift Package Manager during the build, so there is nothing to
install by hand.

## Building

The `Makefile` is the canonical entry point. Each target is self-contained.

```sh
make generate   # Generate Zwitsch.xcodeproj from project.yml via XcodeGen
make build      # Debug build through scripts/build.sh
make test       # Run the Swift Testing suite
make app        # Release build, ad-hoc codesign, copy the .app to ./build
make clean      # Remove the generated project and build artifacts
```

Under the hood `make build` and `make test` call `scripts/build.sh`, which
regenerates the project, then invokes `xcodebuild` for the `Zwitsch` scheme. If
[xcbeautify](https://github.com/cpisciotta/xcbeautify) is on your `PATH` the
script uses it for readable output; otherwise it falls back to a filtered
`xcodebuild` stream. xcbeautify is optional.

You can also call the build script directly:

```sh
bash scripts/build.sh         # Debug build
bash scripts/build.sh --test  # Run the tests
```

To produce a runnable bundle, `make app` performs a Release build, copies
`Zwitsch.app` into `./build`, and ad-hoc signs it (`codesign --sign -`). The app
is a menu bar agent (`LSUIElement`); it has no Dock icon and runs without the
App Sandbox.

## Formatting and linting

The project uses [swift-format](https://github.com/swiftlang/swift-format),
Apple's official formatter and linter. It ships with the Xcode toolchain, so
there is nothing extra to install. The configuration lives in `.swift-format` at
the repository root (4-space indentation, a 120-column line length).

```sh
make lint     # report style issues (read-only; exits non-zero on any finding)
make format   # apply formatting in place
```

Run `make format` before committing and keep `make lint` clean. The line-length
rule may still flag a few long user-facing string literals that cannot be
wrapped; do not introduce new violations beyond those.

## Running the tests

Zwitsch uses [Swift Testing](https://developer.apple.com/documentation/testing)
(`import Testing`). The suite currently contains 151 tests across 10 test files
in `Tests/`, covering the model layer, the active-file activation and drift
logic, the version store, the file watcher, and the Markdown renderer, source
map, and editor commands.

Run the full suite with:

```sh
make test
```

Please make sure the suite passes before opening a pull request, and add tests
that cover any behavior you change or introduce.

## Coding conventions

- **Swift 6.** The targets build in Swift 6 language mode with
  `SWIFT_STRICT_CONCURRENCY` set to `complete`. Code must compile cleanly under
  complete concurrency checking, without data-race warnings.
- **Concurrency and the main actor.** Annotate UI-facing types and any code
  that touches AppKit or SwiftUI with `@MainActor`. Do not bridge across actor
  boundaries with unchecked or unsafe constructs to silence the compiler;
  resolve the underlying isolation instead.
- **Canonical model.** The literal Markdown string is the single source of
  truth. The `Markdown` module is used for read-only parsing (rendering,
  highlighting, position mapping) only. Do not introduce lossy re-serialization
  from the AST back into source text.
- **No emojis in code.** Do not use emojis in source code, comments, commit
  messages, or documentation. This is a hard rule for the whole repository.
- **Use real punctuation.** Write dashes as the actual dash character or
  rephrase; do not approximate an em dash or en dash with two hyphens.
- **Naming and style.** Follow the conventions already present in `Sources/`.
  Keep names descriptive, prefer clarity over brevity, and match the existing
  file and module layout (`App`, `Model`, `MenuBar`, `Editor`, `Versioning`).
- **No new dependencies without discussion.** The project deliberately depends
  on a single package. Open an issue before proposing another one.

## Commit messages

Commits follow the [Conventional Commits](https://www.conventionalcommits.org/)
specification:

```
type(optional scope): short summary in the imperative mood
```

Common types are `feat`, `fix`, `docs`, `refactor`, `test`, `build`, `chore`,
and `ci`. Examples:

```
feat(editor): map preview clicks back to the source range
fix(model): back up the active file before atomic replacement
docs: document the make targets in the README
```

Keep the summary line concise and write it in English.

## Submitting a pull request

1. Fork the repository and create a topic branch off the default branch.
2. Make your change. Add or update tests, and keep the diff focused.
3. Run `make test` and confirm the build is clean under complete concurrency
   checking. Run `make format` and `make lint` so the diff stays consistently
   formatted.
4. Make sure no generated artifacts are committed. `Zwitsch.xcodeproj`, the
   `build/` directory, `DerivedData`, `.DS_Store`, and the project-local
   `.claude/` directory are intentionally excluded from version control.
5. Open a pull request with a clear description of the change and the reasoning
   behind it. Reference any related issues.
6. Be ready to discuss and iterate during review.

## Reporting bugs and proposing features

Please open an issue. For bug reports, include your macOS and Xcode versions,
the steps to reproduce, what you expected, and what actually happened. For
feature proposals, describe the use case before the implementation.

For security issues, do not open a public issue. Follow the process described in
[SECURITY.md](SECURITY.md) instead.
