// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "MacGauge", platforms: [.macOS(.v14)],
                      products: [.executable(name: "MacGauge", targets: ["MacGauge"])],
                      targets: [.executableTarget(name: "MacGauge")])
