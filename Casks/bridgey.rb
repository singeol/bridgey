cask "bridgey" do
  version "0.11.0"
  sha256 "c60ec6280d4b359c57dd8da419fd2adeebd89f26bbb932bf8c442da2b421e69d"

  url "https://github.com/singeol/bridgey/releases/download/v#{version}/Bridgey-macOS.zip"
  name "Bridgey"
  desc "Connect Android and Mac over Wi-Fi, Bluetooth or a self-hosted relay"
  homepage "https://bridgey.ai/"

  livecheck do
    url "https://github.com/singeol/bridgey/releases/latest"
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "Bridgey.app"
end
