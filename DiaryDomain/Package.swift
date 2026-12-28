// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DiaryDomain",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "DiaryDomain", targets: ["DiaryDomain"])],
    targets: [
        .target(name: "DiaryDomain"),
        .testTarget(name: "DiaryDomainTests", dependencies: ["DiaryDomain"])
    ]
)
