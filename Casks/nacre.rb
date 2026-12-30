cask "nacre" do
  version "0.2.0"
  sha256 "ce27536bea4f9867bb4565fc1fbc5d1a64393d8e4a0fab08b01ce7270819bce8"

  url "https://github.com/pixlbs/nacre/releases/download/v#{version}/Nacre-#{version}.zip"
  name "Nacre"
  desc "Terminal for the hosts in your SSH config"
  homepage "https://github.com/pixlbs/nacre"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Nacre.app"

  uninstall quit: "be.pixel-labs.nacre"

  zap trash: [
    "~/Library/Caches/be.pixel-labs.nacre",
    "~/Library/Preferences/be.pixel-labs.nacre.plist",
    "~/Library/Saved Application State/be.pixel-labs.nacre.savedState",
  ]

  caveats <<~EOS
    This version isn't notarized by Apple yet, so macOS blocks it the first time.
    Try to open Nacre once, then allow it with "Open Anyway" in
    System Settings > Privacy & Security.
  EOS
end
