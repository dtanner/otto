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

  # In the background: until this block ends, an upgrade keeps the menu bar app closed, and Ctrl-C would leave it half
  # finished.
  postflight do
    system_command "/bin/sh",
                   args:         ["-c", '"$0" download-models --quick >/dev/null 2>&1 </dev/null &',
                                  "#{appdir}/Otto.app/Contents/MacOS/meetcap"],
                   must_succeed: false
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

    Otto is downloading its speech models in the background, about 1 GB the first time.
    To see how far it is, run: otto download-models
    Details: https://github.com/dtanner/otto#first-time-setup

    Meetings in ~/Meetings are never removed by Homebrew.
  EOS
end
