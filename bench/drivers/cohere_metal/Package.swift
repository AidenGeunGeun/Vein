// swift-tools-version: 6.0
import Foundation
import PackageDescription

let engine = ProcessInfo.processInfo.environment["COHERE_METAL"]!  // the checkout to link: stock or tuned
let package = Package(
    name: "driver", platforms: [.macOS("26.0")],
    dependencies: [.package(name: "cohere-metal", path: engine)],
    targets: [.executableTarget(name: "driver", dependencies: [.product(name: "CohereMetal", package: "cohere-metal")])],
    swiftLanguageModes: [.v5])
