import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let coordinator = AppCoordinator()
    application.delegate = coordinator
    withExtendedLifetime(coordinator) { application.run() }
}
