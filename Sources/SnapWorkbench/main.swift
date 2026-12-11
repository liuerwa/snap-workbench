import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    if CommandLine.arguments.contains("--verify-update-setup") {
        application.setActivationPolicy(.prohibited)
        AppUpdates.shared.start()
        let expectedFeed = "https://github.com/liuerwa/snap-workbench-releases/releases/latest/download/appcast.xml"
        let valid = AppUpdates.shared.isStarted && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String == expectedFeed
        if valid { print("Update configuration verified: \(AppUpdates.versionLabel)") }
        else { fputs("Update configuration failed: \(AppUpdates.shared.statusMessage)\n", stderr) }
        exit(valid ? 0 : 1)
    }
    let coordinator = AppCoordinator()
    application.delegate = coordinator
    withExtendedLifetime(coordinator) { application.run() }
}
