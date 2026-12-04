cask "oobrief" do
  version "1.0.0"
  sha256 "a31f0c417a0216b30d6308adee684196cd60e0409bc6f50fa4d32b6d053760f2"

  url "https://github.com/onlyoffline-org/OOBrief/releases/download/v#{version}/OOBrief-#{version}-arm64.dmg"
  name "OO Brief"
  desc "Local macOS call recorder, speaker diarizer, global Read Aloud, and meeting briefs"
  homepage "https://www.onlyoffline.org/oobrief/"

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "OOBrief.app"

  zap trash: [
    "~/Library/Application Support/OOBrief",
    "~/Library/Preferences/org.onlyoffline.oobrief.plist",
  ]
end
