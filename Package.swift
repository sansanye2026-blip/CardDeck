// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CardDeck",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CardDeck", targets: ["CardDeck"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.21.0")
    ],
    targets: [
        .executableTarget(
            name: "CardDeck",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .testTarget(name: "CardDeckTests", dependencies: ["CardDeck"])
    ]
)
