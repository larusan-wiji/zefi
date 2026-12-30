import SwiftUI
import AppKit
typealias LegacyState<Value> = SwiftUI.State<Value>

final class ZefiAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var uploads: UploadManager?
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let count = uploads?.unfinished, count > 0 else { return .terminateNow }
        let alert = NSAlert(); alert.messageText = String(localized:"Stop uploading and quit?")
        alert.informativeText = String(localized:"\(count) uploads have not finished and will need to start again.")
        alert.addButton(withTitle:String(localized:"Keep Uploading")); alert.addButton(withTitle:String(localized:"Quit"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    func applicationWillFinishLaunching(_ notification: Notification) { NSWindow.allowsAutomaticWindowTabbing = false }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = Bundle.main.url(forResource: "Zefi", withExtension: "icns"),
           let image = NSImage(contentsOf: icon) {
            NSApplication.shared.applicationIconImage = image
        }
    }
}
// The window, menus and Settings. Kept apart from ZefiApp so the window test can run them with a simulated Google.
struct ZefiScenes: Scene {
    let services: Services
    let appDelegate: ZefiAppDelegate
    var body: some Scene {
        WindowGroup("Zefi") { RootView(services:services).frame(minWidth:820,minHeight:560).onAppear { appDelegate.uploads = services.uploads } }
            .defaultSize(width:1120,height:740)
            .commands { ZefiCommands(services:services) }
        Settings { SettingsView(drive:services.drive,manager:services.manager) }
    }
}
// There is one window, so these take the place of New Window.
private struct ZefiCommands: Commands {
    let services: Services
    var body: some Commands { CommandGroup(replacing:.newItem) { FileMenu(services:services) } }
}
// Items that would do nothing are greyed out.
private struct FileMenu: View {
    let services: Services
    @ObservedObject private var drive: DriveService
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var preview: PreviewModel
    @ObservedObject private var index: QueueIndex
    init(services: Services) { self.services = services; drive = services.drive; browser = services.browser; preview = services.preview; index = services.manager.index }
    private func any(_ statuses: DownloadStatus...) -> Bool { index.status.values.contains { statuses.contains($0) } }
    var body: some View {
        let canAdd = drive.connected && browser.canAddHere && !preview.isOpen
        Button("New Folder in Drive"){services.add(.folder)}.keyboardShortcut("n",modifiers:[.command,.shift]).disabled(!canAdd)
        Button("File Upload"){services.add(.files)}.keyboardShortcut("u").disabled(!canAdd)
        Button("Folder Upload"){services.add(.wholeFolder)}.keyboardShortcut("u",modifiers:[.command,.shift]).disabled(!canAdd)
        Button("Open Link"){browser.askingForLink = true}.keyboardShortcut("l").disabled(!drive.connected)
        Divider()
        Button("Pause All Downloads"){services.manager.pauseAll()}.keyboardShortcut("p",modifiers:[.command,.shift]).disabled(!any(.queued,.downloading,.retrying))
        Button("Resume All Downloads"){services.manager.resumeAll()}.keyboardShortcut("r",modifiers:[.command,.shift]).disabled(!drive.connected || !any(.paused,.failed))
    }
}
