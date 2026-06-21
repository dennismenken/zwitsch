# Distribution

This document explains, honestly, how Zwitsch is distributed and what that
means for the people who install it. The short version: Zwitsch ships through
a personal Homebrew tap that downloads a zipped app bundle from GitHub
Releases, and because the build is not notarized, macOS Gatekeeper will block
the first launch until the user clears it manually.

## What you get and what you do not

Zwitsch is built with an ad-hoc code signature (`CODE_SIGN_IDENTITY = "-"` in
`project.yml`, applied by `make app`). An ad-hoc signature is not the same as a
Developer ID signature, and the build is not notarized. Notarization requires a
paid Apple Developer Program membership (99 USD per year). This project does not
assume you have one, so the distribution path below works without an Apple
Developer account at all.

What this trade-off costs:

- On Apple Silicon, an ad-hoc signature is enough for the app to launch at all.
  Unsigned arm64 binaries are refused outright by the system, so the ad-hoc
  signature is not optional, it is the minimum that lets the app run.
- The ad-hoc signature does not satisfy Gatekeeper for downloaded apps. macOS
  attaches a quarantine attribute (`com.apple.quarantine`) to anything fetched
  from the internet, and Gatekeeper blocks the first launch of a quarantined,
  non-notarized app. The quarantine attribute, not the signature, is the real
  hurdle the user has to clear.

None of this is a security claim about the app. It is simply how Gatekeeper
treats software that has not been through Apple's notarization service.

## Hosting: GitHub Releases

GitHub Releases hosts the release artifact (`Zwitsch.zip`). It is free, needs
no Apple account, and serves the file over HTTPS, which is all a Homebrew cask
requires. The release workflow is:

1. Run `scripts/release.sh` to produce a signed `Zwitsch.zip` and its SHA-256
   checksum. The script reuses the same build path as `make app`.
2. Create a GitHub Release for the new version tag and attach `Zwitsch.zip`.
3. Update the cask (`Casks/zwitsch.rb` in the tap repository) with the new
   `version` and `sha256`, then push the tap.

## Delivery: a personal Homebrew tap

A "tap" is just a Git repository of Homebrew formulae and casks. You do not need
Homebrew's permission to publish one, and you do not need to meet the standards
of the official `homebrew/cask` repository. By convention the repository is
named `homebrew-<name>`, for example `homebrew-zwitsch` or `homebrew-tap`, so
that Homebrew can address it with the short form `OWNER/zwitsch` (or
`OWNER/tap`).

Once the tap exists, users install with:

```sh
brew tap OWNER/zwitsch
brew install --cask zwitsch
```

The cask in this repository (`Casks/zwitsch.rb`) is a working example. It
downloads `Zwitsch.zip` from the GitHub Release, installs `Zwitsch.app` into
`/Applications`, and defines a `zap` stanza that removes the application support
directory (`~/Library/Application Support/de.init4.Zwitsch`) on
`brew uninstall --zap`.

### Why a personal tap and not homebrew/cask

The official `homebrew/cask` repository generally requires that apps be signed
with a Developer ID and notarized, precisely so that Gatekeeper does not block
them after a Homebrew install. Zwitsch is neither, so it would not be accepted
there. A personal tap has no such requirement: it will happily serve a
non-notarized cask. The cost is moved to the user, who has to clear quarantine
once (see below). This is a deliberate, documented trade-off, not a workaround
that hides the issue.

## Clearing Gatekeeper on first launch

Because the downloaded app is quarantined and not notarized, the first launch is
blocked. There are two ways to clear it.

Option 1, from the Finder (no terminal):

1. Open `/Applications` in Finder.
2. Right-click (or Control-click) `Zwitsch.app` and choose "Open".
3. In the dialog that appears, confirm "Open" again. macOS remembers the
   decision, so subsequent launches are normal.

Depending on the macOS version, the confirmation may instead live under
System Settings, Privacy and Security, where a button labelled "Open Anyway"
appears after the first blocked attempt.

Option 2, from the terminal, by stripping the quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/Zwitsch.app
```

After either step, Zwitsch launches normally and the menu bar item appears.
There is no Dock icon because the app runs as an `LSUIElement` (menu bar only).

The cask's `caveats` block repeats the Option 2 command so the user sees it
right after `brew install`.

## Summary of the honest trade-off

| Concern | Status |
| --- | --- |
| Apple Developer account required | No |
| Code signature | Ad-hoc (required for launch on Apple Silicon) |
| Notarized | No |
| Gatekeeper blocks first launch | Yes, user clears quarantine once |
| Hosting cost | None (GitHub Releases) |
| Accepted into official homebrew/cask | No (notarization expected there) |
| Works via a personal tap | Yes |

If you later obtain an Apple Developer account, the same artifact pipeline can
be extended to sign with a Developer ID and notarize, at which point the
quarantine prompt disappears and the cask could be a candidate for
`homebrew/cask`. Nothing in this setup blocks that upgrade path.
