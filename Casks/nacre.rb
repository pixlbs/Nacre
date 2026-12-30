cask "nacre" do
  version "0.1.0"
  sha256 "7ff840cbf65a4df3cb359bc83caae9258e361fc1912632966b96edcf0e6a8423"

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
