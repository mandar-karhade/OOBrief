cask "oobrief" do
  version "1.0.0"
  sha256 "e8ae6e2cfe670b5bd1dc7be4e6ae41ff146d1118397215f3f0d220b4b7b690a4"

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
