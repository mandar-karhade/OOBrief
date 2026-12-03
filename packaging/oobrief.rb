cask "oobrief" do
  version "1.0.0"
  sha256 "a62994d5cb267489a6d2191c47ba88bfb3f094d3c38df450e9487a4f02d8d36d"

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
