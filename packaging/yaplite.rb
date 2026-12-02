cask "yaplite" do
  version "0.1.0"
  sha256 :no_check # Replace with SHA-256 from dist/YapLite-0.1.0-arm64.dmg.sha256 on release

  url "https://github.com/mandar-karhade/YapLite/releases/download/v#{version}/YapLite-#{version}-arm64.dmg"
  name "YapLite"
  desc "Local macOS call recorder, single-pass MLX speaker diarizer, and AI CLI notes"
  homepage "https://github.com/mandar-karhade/YapLite"

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "YapLite.app"

  zap trash: [
    "~/Library/Application Support/YapLite",
    "~/Library/Preferences/io.github.mandar-karhade.yaplite.plist",
  ]
end
