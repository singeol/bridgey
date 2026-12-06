cask "bridgey" do
  version "0.5.0"
  sha256 "c3f1be39ff599eb83d27e09985f2d806ed1393c266b37f4b649e50e7185fbe02"

  url "https://github.com/singeol/bridgey/releases/download/v#{version}/Bridgey-macOS.zip",
      verified: "github.com/singeol/bridgey/"
  name "Bridgey"
  desc "Connect an Android phone to a Mac over the local network"
  homepage "https://bridgey.ai/"

  livecheck do
    url "https://github.com/singeol/bridgey/releases/latest"
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "Bridgey.app"
end
