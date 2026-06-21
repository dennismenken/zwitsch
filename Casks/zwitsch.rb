# Example Homebrew cask for a personal tap (e.g. OWNER/homebrew-zwitsch).
#
# Replace the placeholders before publishing:
#   OWNER, REPO  GitHub owner and repository that hosts the release.
#   version      The release version, matching the GitHub Release tag.
#   sha256       The SHA-256 of Zwitsch.zip, printed by scripts/release.sh.
#
# This cask installs a non-notarized, ad-hoc-signed build. macOS quarantines
# the download and Gatekeeper blocks the first launch; see the caveats below.
cask "zwitsch" do
  version "1.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/OWNER/REPO/releases/download/v#{version}/Zwitsch.zip",
      verified: "github.com/OWNER/REPO/"
  name "Zwitsch"
  desc "Menu bar app for switching between named CLAUDE.md profiles"
  homepage "https://github.com/OWNER/REPO"

  depends_on macos: ">= :tahoe"

  app "Zwitsch.app"

  zap trash: [
    "~/Library/Application Support/de.init4.Zwitsch",
  ]

  caveats <<~EOS
    Zwitsch is signed ad-hoc and is not notarized. macOS quarantines the
    download, so Gatekeeper will block the first launch.

    To allow it, either right-click Zwitsch.app in /Applications and choose
    "Open", or clear the quarantine attribute from the terminal:

      xattr -dr com.apple.quarantine "#{appdir}/Zwitsch.app"

    Zwitsch runs in the menu bar only and has no Dock icon.
  EOS
end
