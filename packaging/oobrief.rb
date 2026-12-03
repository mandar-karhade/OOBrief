cask "oobrief" do
  version "0.1.0"
  sha256 "3827a2c38708a690919348f40d53de223fd77915b9f01ac1422808ad9c9d9aee"

  url "https://github.com/mandar-karhade/YapLite/releases/download/v#{version}/OOBrief-#{version}-arm64.dmg"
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
