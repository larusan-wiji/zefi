import SwiftUI

@main struct ZefiApp: App {
    @NSApplicationDelegateAdaptor(ZefiAppDelegate.self) private var appDelegate
    @StateObject private var services = Services(drive:DriveService())
    var body: some Scene { ZefiScenes(services:services,appDelegate:appDelegate) }
}
