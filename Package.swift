// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NextTerm",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "NextTerm", targets: ["NextTerm"]),
    ],
    dependencies: [
        // Within 1.20: a newer SwiftTerm changes the terminal view's API (1.99 removes getTerminal()), so it comes in on purpose.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", .upToNextMinor(from: "1.20.0")),
        // TextMate grammars (as in VS Code), tokenized natively. Exact: 0.x and one author, so updates are
        // reviewed by hand. Only its engine ships; grammars come from Resources/Highlighting (licence-checked).
        .package(url: "https://github.com/fayazara/shiki-swift.git", exact: "0.1.2"),
        // SVG file icons. Exact: 0.25+ needs SwiftUI preview macros the Command Line Tools lack.
        .package(url: "https://github.com/swhitty/SwiftDraw.git", exact: "0.24.0"),
    ],
    targets: [
        // sqlite3_db_config, which takes variable arguments that Swift can't pass, behind one plain C function.
        .target(name: "SQLiteConfig", linkerSettings: [.linkedLibrary("sqlite3")]),
        // Platform-neutral logic (tab status, command classification). No AppKit, but not ready for iOS as it
        // is: iOS has no Process (how Git.swift runs git) and no homeDirectoryForCurrentUser.
        .target(name: "NextTermCore", dependencies: ["SQLiteConfig"], linkerSettings: [.linkedLibrary("sqlite3")]),
        // A terminal's screen read as text (SwiftTerm's buffer lines), apart from the app so the tests run it on a
        // terminal of their own.
        .target(name: "NextTermScreen", dependencies: ["NextTermCore", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .executableTarget(
            name: "NextTerm",
            dependencies: [
                "NextTermCore",
                "NextTermScreen",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Shiki", package: "shiki-swift"),
                .product(name: "SwiftDraw", package: "SwiftDraw"),
            ]
        ),
        // Fixtures: hand-written config files of other apps for the import tests, read from the source tree.
        .testTarget(name: "NextTermCoreTests", dependencies: ["NextTermCore"], exclude: ["Fixtures"]),
        .testTarget(name: "NextTermScreenTests", dependencies: ["NextTermScreen", .product(name: "SwiftTerm", package: "SwiftTerm")]),
    ],
    swiftLanguageModes: [.v5]
)
