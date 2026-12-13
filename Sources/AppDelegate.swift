import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: IslandController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let islandController = IslandController()
        islandController.start()
        controller = islandController

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak islandController] _ in
            islandController?.reposition()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }
}
