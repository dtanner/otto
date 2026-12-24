cask "otto" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/dtanner/otto/releases/download/#{version}/otto-#{version}.dmg"
  name "Otto"
  desc "Live meeting assistant with on-device transcription and Claude Code"
  homepage "https://github.com/dtanner/otto"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Otto.app"
  binary "#{appdir}/Otto.app/Contents/Resources/otto/otto"

  # A failed download must not fail the install; the app and the next meeting try again.
  postflight do
    system_command "#{appdir}/Otto.app/Contents/MacOS/meetcap", args: ["download-models"], must_succeed: false
  end

  uninstall quit: "com.dantanner.meetcap.menu"

  zap trash: [
    "~/.config/otto",
    "~/Library/Caches/com.dantanner.meetcap",
    "~/Library/Preferences/com.dantanner.meetcap.plist",
    "~/Library/Preferences/com.dantanner.meetcap.menu.plist",
  ]

  caveats <<~EOS
    Needs macOS 14.4 or later, and Claude Code installed and logged in.

    Before your first meeting:
      1. Open Otto once from Applications. It adds a menu bar item with your recent summaries.
      2. Trust the meetings folder: mkdir -p ~/Meetings && cd ~/Meetings && claude
         Accept, then quit.
      3. Run: otto start "setup"
         It asks for permissions.
    If the speech models (about 1 GB) could not be downloaded just now, opening Otto tries again.
    Details: https://github.com/dtanner/otto#first-time-setup

    Meetings in ~/Meetings are never removed by Homebrew.
  EOS
end
