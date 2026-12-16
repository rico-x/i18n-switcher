// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "i18n-switcher",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "i18n-switcher", targets: ["I18NSwitcher"]),
        .executable(name: "i18n-bench", targets: ["i18n-bench"]),
        .executable(name: "i18n-eval", targets: ["i18n-eval"]),
        .executable(name: "i18n-dict", targets: ["i18n-dict"]),
        .library(name: "I18NCore", targets: ["I18NCore"]),
    ],
    targets: [
        // Pure Swift, no AppKit: builds and tests on Linux too.
        .target(name: "I18NCore"),
        .executableTarget(
            name: "I18NSwitcher",
            dependencies: ["I18NCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .executableTarget(name: "i18n-bench", dependencies: ["I18NCore"]),
        // Accuracy on real text: swift run -c release i18n-eval
        .executableTarget(name: "i18n-eval", dependencies: ["I18NCore"]),
        // Builds Resources/dict/*.i18nd from frequency lists: swift run -c release i18n-dict
        .executableTarget(name: "i18n-dict", dependencies: ["I18NCore"]),
        .testTarget(name: "I18NCoreTests", dependencies: ["I18NCore"]),
        .testTarget(name: "I18NEvalTests", dependencies: ["i18n-eval", "I18NCore"]),
        .testTarget(name: "I18NSwitcherTests", dependencies: ["I18NSwitcher", "I18NCore"]),
    ]
)
