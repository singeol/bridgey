cask "bridgey" do
  version "0.7.0"
  sha256 "8d2baa6a8c4e349a1acbe195e7e5586578a108d0e81da9bfefa0135ef70178b1"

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
