cask "oobrief" do
  version "1.0.0"
  sha256 "5d0604924724be773cac01590153c482c18e3b062eae77a2e1511c200a21cd2b"

  url "https://github.com/mandar-karhade/OOBrief/releases/download/v#{version}/OOBrief-#{version}-arm64.dmg"
  name "OO Brief"
  desc "Local macOS call recorder, single-pass MLX speaker diarizer, and executive briefs"
  homepage "https://onlyoffline.org/oobrief"

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "OOBrief.app"

  zap trash: [
    "~/Library/Application Support/OOBrief",
    "~/Library/Preferences/org.onlyoffline.oobrief.plist",
  ]
end
