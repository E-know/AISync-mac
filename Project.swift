import ProjectDescription

let project = Project(
    name: "AISync",
    // TOMLKit 0.6.0: pin the approved tag commit so a moved tag cannot change the build.
    packages: [.remote(url: "https://github.com/LebJe/TOMLKit", requirement: .revision("ec6198d37d495efc6acd4dffbd262cdca7ff9b3f"))],
    // Public OAuth identifier for AISync; Device Flow does not use a client secret.
    settings: .settings(base: ["SWIFT_VERSION": "6.0", "CODE_SIGNING_ALLOWED": "NO", "GITHUB_OAUTH_CLIENT_ID": "Ov23li49y55bsM7vjYXL"]),
    targets: [
        .target(name: "AISync", destinations: .macOS, product: .app, bundleId: "dev.aisync.app", deploymentTargets: .macOS("26.0"), infoPlist: .extendingDefault(with: ["CFBundleShortVersionString": "1.0.1", "CFBundleVersion": "2", "LSApplicationCategoryType": "public.app-category.developer-tools", "GitHubOAuthClientID": "$(GITHUB_OAUTH_CLIENT_ID)"]), sources: ["AISync/Sources/**"], resources: ["AISync/Resources/**", "LICENSE"], dependencies: [.package(product: "TOMLKit")], settings: .settings(base: ["ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon", "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": ""], release: ["ARCHS": "arm64"])),
        .target(name: "AISyncTests", destinations: .macOS, product: .unitTests, bundleId: "dev.aisync.tests", deploymentTargets: .macOS("26.0"), infoPlist: .default, sources: ["AISync/Tests/**"], dependencies: [.target(name: "AISync")]),
        .target(name: "AISyncUITests", destinations: .macOS, product: .uiTests, bundleId: "dev.aisync.uitests", deploymentTargets: .macOS("26.0"), infoPlist: .default, sources: ["AISync/UITests/**"], dependencies: [.target(name: "AISync")])
    ],
    schemes: [.scheme(name: "AISyncUI", shared: true, buildAction: .buildAction(targets: ["AISync"]), testAction: .targets(["AISyncUITests"])), .scheme(name: "AISync", shared: true, buildAction: .buildAction(targets: ["AISync"]), testAction: .targets(["AISyncTests"], options: .options(coverage: true)), runAction: .runAction(executable: "AISync"))]
)
