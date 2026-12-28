cask "bridgey" do
  version "0.6.0"
  sha256 "e4aa9f277ee3c7ad2e085de0a0807220ff9e4717b70b487b2d842cda30b3333b"

  url "https://github.com/singeol/bridgey/releases/download/v#{version}/Bridgey-macOS.zip"
  name "Bridgey"
  desc "Connect an Android phone to a Mac over the local network"
  homepage "https://bridgey.ai/"

  livecheck do
    url "https://github.com/singeol/bridgey/releases/latest"
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "Bridgey.app"
end
