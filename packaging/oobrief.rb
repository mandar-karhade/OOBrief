cask "oobrief" do
  version "1.0.0"
  sha256 "3076dc28961d5a9174eaed8d8d9a923c233508a73263a1d0abe47a891928f298"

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
