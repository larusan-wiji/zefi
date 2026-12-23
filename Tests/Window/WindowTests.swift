import SwiftUI
import AppKit

// Runs the real window, menus and Settings with a simulated Google, presses the buttons and saves pictures.
// The names match Tests/RELEASE-TEST.md. Use Tests/window.sh to run it.
@MainActor let output = URL(fileURLWithPath:ProcessInfo.processInfo.environment["OUT"]!), look = ProcessInfo.processInfo.environment["LOOK"]!
// Downloads, samples and the queue go to a temporary folder that window.sh removes.
@MainActor let work = URL(fileURLWithPath:ProcessInfo.processInfo.environment["WORK"]!)
@MainActor var opened: [URL] = []
final class Memory { var data: [String:Data] = [:]; lazy var store = CredentialStore(load:{ self.data[$0] },save:{ self.data[$0] = $1 },remove:{ self.data[$0] = nil }) }
@MainActor let services: Services = {
    let client = OAuthClient(client_id:"test.apps.googleusercontent.com",client_secret:"test"), config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FakeGoogle.self]
    let drive = DriveService(credentials:Memory().store,session:URLSession(configuration:config),bundled:client,openURL:{ opened.append($0) },retryDelay:{ _ in 0.2 })
    let queue = work.appendingPathComponent("queue-\(look).json")
    let manager = DownloadManager(drive:drive,storeURL:queue,protocolClasses:[FakeGoogle.self])
    manager.directory = work.appendingPathComponent("saved-\(look)-\(UUID().uuidString.prefix(4))").path
    return Services(drive:drive,manager:manager)
}()
@main struct WindowTests: App {
    @NSApplicationDelegateAdaptor(ZefiAppDelegate.self) private var appDelegate
    init() {
        setvbuf(stdout,nil,_IOLBF,0)
        UserDefaults.standard.set("grid",forKey:"zefi.view")
        DispatchQueue.main.async { NSApp.setActivationPolicy(.regular); NSApp.activate(); NSApp.appearance = NSAppearance(named:look == "dark" ? .darkAqua : .aqua); Task { await Run().all() } }
    }
    var body: some Scene { ZefiScenes(services:services,appDelegate:appDelegate) }
}
@MainActor final class Run {
    var failures: [String] = []
    let drive = services.drive, browser = services.browser, manager = services.manager, uploads = services.uploads, preview = services.preview
    var window: NSWindow! { NSApp.windows.first { $0.isVisible && $0.contentMinSize.width >= 800 } ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.resizable) } }

    func check(_ id: String,_ ok: Bool,_ what: String,_ detail: @autoclosure () -> String = "") { print("\(ok ? "PASS" : "FAIL"): \(id) \(what)" + (ok || detail().isEmpty ? "" : " — " + detail())); if !ok { failures.append(id) } }
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds:UInt64(seconds*1e9)) }
    func until(_ seconds: Double = 5,_ done: () -> Bool) async -> Bool { for _ in 0..<Int(seconds*20) { if done() { await pause(0.35); return true }; await pause(0.05) }; return done() }

    // Reading and pressing what a screen reader sees.
    func inside(_ root: AnyObject,_ depth: Int = 0) -> [AnyObject] { depth > 60 ? [] : [root] + (((root as? NSTableView).map { table in (0..<table.numberOfRows).compactMap { table.view(atColumn:0,row:$0,makeIfNecessary:false) } } ?? []) + ((root.accessibilityChildren?() ?? []) ?? [])).flatMap { inside($0 as AnyObject,depth + 1) } }
    var everything: [AnyObject] { NSApp.windows.filter(\.isVisible).flatMap { inside($0) } }
    func name(_ e: AnyObject) -> String {
        let label = (e.accessibilityLabel?() ?? nil) ?? ""
        // SwiftUI throws when a toolbar menu is asked for its title.
        return label.isEmpty && role(e) != .menuButton ? ((e.accessibilityTitle?() ?? nil) ?? "") : label
    }
    func role(_ e: AnyObject) -> NSAccessibility.Role? { e.accessibilityRole?() ?? nil }
    func value(_ e: AnyObject) -> String { let read = NSSelectorFromString("accessibilityValue"); guard let e = e as? NSObject, e.responds(to:read) else { return "" }; return e.perform(read)?.takeUnretainedValue() as? String ?? "" }
    func shows(_ text: String) -> Bool { everything.contains { name($0).contains(text) || value($0).contains(text) } }
    var pressable: [AnyObject] { everything.filter { [.button,.link,.radioButton,.menuButton,.popUpButton,.checkBox].contains(role($0)) } }
    func button(_ label: String) -> AnyObject? {
        // A toolbar item wraps the button inside it, so prefer the button.
        let same = pressable.filter { name($0) == label }
        return same.first { !($0 is NSView) } ?? same.first ?? pressable.first { name($0).hasPrefix(label + ",") }
    }
    func enabled(_ label: String) -> Bool { button(label)?.isAccessibilityEnabled?() ?? false }
    @discardableResult func press(_ label: String,wait: Double = 0.7) async -> Bool {
        guard let found = button(label) else { print("      no button “\(label)” among: " + Set(pressable.map(name)).sorted().joined(separator:" | ")); return false }
        _ = found.accessibilityPerformPress?(); await pause(wait); return true
    }
    func type(_ text: String) async {
        let sheet = window.attachedSheet ?? window!
        guard let field = inside(sheet).first(where:{ role($0) == .textField }) as? NSTextField ?? views(sheet.contentView).compactMap({ $0 as? NSTextField }).first(where:\.isEditable) else { print("      no text field"); return }
        sheet.makeFirstResponder(field); field.currentEditor()?.selectAll(nil); (field.currentEditor() as? NSTextView)?.insertText(text,replacementRange:NSRange(location:NSNotFound,length:0)); await pause(0.4)
    }
    // The words in the sidebar, from top to bottom.
    var sidebar: [String] {
        guard let table = views(window.contentView).compactMap({ $0 as? NSOutlineView }).first else { return [] }
        return (0..<table.numberOfRows).compactMap { row in table.view(atColumn:0,row:row,makeIfNecessary:true).flatMap { cell in inside(cell).flatMap { [name($0),value($0)] }.first { $0.contains { $0.isLetter } } } }
    }
    func views(_ view: NSView?) -> [NSView] { guard let view else { return [] }; return [view] + view.subviews.flatMap(views) }
    func key(_ code: UInt16,_ text: String,_ flags: NSEvent.ModifierFlags = [],wait: Double = 0.5) async {
        let target = window.attachedSheet ?? window!
        for kind in [NSEvent.EventType.keyDown,.keyUp] {
            if let event = NSEvent.keyEvent(with:kind,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:target.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code) { NSApp.sendEvent(event) }
        }
        await pause(wait)
    }
    func shortcut(_ code: UInt16,_ text: String,_ flags: NSEvent.ModifierFlags) async {
        guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code) else { return }
        if !window.performKeyEquivalent(with:event) { _ = NSApp.mainMenu?.performKeyEquivalent(with:event) }; await pause(0.5)
    }
    func menu(_ title: String) -> NSMenuItem? {
        func find(_ menu: NSMenu) -> NSMenuItem? { /* As when it opens. */ menu.delegate?.menuNeedsUpdate?(menu); menu.update(); for item in menu.items { if item.title == title { return item }; if let sub = item.submenu, let found = find(sub) { return found } }; return nil }
        return NSApp.mainMenu.flatMap(find)
    }
    func choose(_ title: String) async { if let item = menu(title), let parent = item.menu, item.isEnabled { parent.performActionForItem(at:parent.index(of:item)); await pause(0.8) } else { print("      menu item unavailable: \(title)") } }
    func picture(_ name: String) {
        let numbers = (NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.width > 60 && $0.level.rawValue < 24 }.sorted { a,_ in a.isSheet } + [window]).map { UnsafeRawPointer(bitPattern:UInt($0.windowNumber)) }; var list = numbers
        guard let array = CFArrayCreate(nil,&list,list.count,nil), let image = CGImage(windowListFromArrayScreenBounds:.null,windowArray:array,imageOption:[.nominalResolution]) else { print("      no picture of \(name)"); return }
        try? NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("\(look)-\(name).png"))
    }
    // Answers Google's page the way a browser would.
    func answer(_ code: String,at index: Int) async {
        guard opened.indices.contains(index) else { print("      Google's page did not open"); return }
        let items = URLComponents(url:opened[index],resolvingAgainstBaseURL:false)!.queryItems!
        func item(_ name: String) -> String { items.first { $0.name == name }!.value! }
        _ = try? await URLSession.shared.data(from:URL(string:item("redirect_uri") + "?state=" + item("state") + "&" + code)!); await pause(0.6)
    }

    func all() async {
        _ = await until { NSApp.windows.contains { $0.isVisible } }
        guard window != nil else { print("FAIL: W0 the window did not open: \(NSApp.windows.map { "\($0.frame) \($0.isVisible)" })"); exit(1) }
        window.setFrame(NSRect(x:200,y:120,width:1120,height:740),display:true); window.makeKeyAndOrderFront(nil)
        NSApp.accessibilitySetValue(true,forAttribute:NSAccessibility.Attribute(rawValue:"AXEnhancedUserInterface")); await pause(1)
        let movie = (try? await Samples.video(at:work.appendingPathComponent("clip-\(look)-\(UUID().uuidString.prefix(4)).mp4"))) ?? Data()
        let photo = Samples.image(1600,1000)
        FakeGoogle.provide(photo:photo,files:["photo":photo,"map":photo,"sunset":photo,"clip":movie,"paper":Samples.pdf("Itinerary"),"brief":Samples.pdf("Brief"),"inside":Samples.pdf("From a friend"),"sheet":Data("Item,Cost\nFlights,420\nHotel,610\nCar,180".utf8)])
        await signIn(); await browsing(); await adding(); await links(); await previews(); await downloads(); await uploading(); await settings(); await small(); await problems(); await leaving()
        check("S2",FakeGoogle.outside.isEmpty,"the window never sent a token outside Google","\(FakeGoogle.outside)")
        print(failures.isEmpty ? "WINDOW TEST PASSED (\(look))" : "WINDOW TEST FAILED (\(look)): " + failures.joined(separator:", ")); exit(failures.isEmpty ? 0 : 1)
    }
    func signIn() async {
        picture("01-welcome")
        check("W1",button("Sign in with Google") != nil && button("Open Link") == nil && button("Add") == nil && button("View") == nil,"signed out, the window offers only sign-in")
        check("M1",["New Folder in Drive","File Upload","Folder Upload","Open Link","Pause All Downloads","Resume All Downloads"].allSatisfy { menu($0)?.isEnabled == false } && menu("New Window") == nil,"menu items that cannot work are greyed out, and there is no New Window")
        browser.place = .downloads; await pause(0.5)
        check("W2",shows("No downloads yet") && button("Sign In") != nil,"Downloads works signed out and leads back to sign-in"); picture("02-downloads-empty")
        await press("Sign In")
        await press("Sign in with Google"); _ = await until { opened.count == 1 }
        check("W3",shows("Finish in your browser") && button("Cancel Sign-In") != nil,"signing in explains what to do next"); picture("03-signing-in")
        await press("Cancel Sign-In"); check("W4",button("Sign in with Google") != nil && !drive.signingIn,"sign-in can be cancelled")
        await press("Sign in with Google"); _ = await until { opened.count == 2 }; await answer("error=access_denied",at:1)
        check("W5",shows("Google did not give Zefi access"),"refusing on Google's page is explained in words"); picture("04-refused"); await press("OK")
        await press("Sign in with Google"); _ = await until { opened.count == 3 }; await answer("code=read",at:2)
        _ = await until { browser.files.count > 5 && drive.photo != nil }; await pause(1.2)
        check("W6",drive.connected && shows("Sam Taylor") && window.title == "My Drive" && window.subtitle == "12 items","signing in shows the account and My Drive","\(window.title) / \(window.subtitle)"); picture("05-grid")
    }
    func browsing() async {
        check("G1",button("Iceland trip") != nil && button("Waterfall.jpg") != nil && button("Drone clip.mp4") != nil,"folders and files are listed for a screen reader too")
        await press("Iceland trip"); _ = await until { browser.files.count == 2 }; await press("Day 1"); _ = await until { browser.title == "Day 1" && !browser.files.isEmpty }
        check("G2",button("My Drive") != nil && button("Iceland trip") != nil && button("Back") != nil,"inside folders there is a path and a Back button"); picture("06-inside-folder")
        await press("Back"); check("G3",browser.title == "Iceland trip","Back goes up one folder"); await press("Day 1"); await press("My Drive"); check("G4",browser.title == "My Drive" && browser.path.isEmpty,"the path jumps to any parent","\(browser.title)")
        await press("Empty folder"); _ = await until { !browser.loading }; check("G5",shows("This folder is empty"),"an empty folder says so"); picture("07-empty-folder"); await press("Back")
        browser.query = "water"; await pause(0.5); check("G6",browser.visible.map(\.id) == ["photo"] && window.subtitle == "1 of 12 items","search narrows the list and the count","\(window.subtitle)")
        browser.query = "zzz"; await pause(0.5); check("G7",shows("zzz"),"a search without results says so"); picture("08-no-results"); browser.query = ""
        browser.kind = .audio; await pause(0.4); check("G8",browser.visible.map(\.id) == ["long"],"filtering by kind works")
        browser.kind = nil; browser.order = [BrowserModel.bySize]; await pause(0.4); check("G9",browser.visible.first?.isFolder == true && browser.visible.first { !$0.isFolder }?.id == "huge","sorting by size keeps folders first"); browser.order = [BrowserModel.byName]
        browser.click("photo"); browser.click("paper",toggle:true); browser.click("trip",toggle:true); await pause(0.6)
        check("G10",shows("3 selected") && enabled("Download"),"selecting shows how many, how big, and where it goes"); picture("09-selection")
        await key(53,"\u{1b}"); check("G11",browser.selection.isEmpty,"Escape clears the selection")
        await shortcut(0,"a",.command); check("G12",browser.selection.count == 12,"Command-A selects everything","\(browser.selection.count)"); browser.selection = []
        browser.click("doc"); await pause(0.5); check("G13",!enabled("Download"),"Google files that cannot be saved cannot be downloaded"); browser.selection = []
        UserDefaults.standard.set("list",forKey:"zefi.view"); await pause(1); let table = views(window.contentView).compactMap { $0 as? NSTableView }.first { $0.tableColumns.count == 4 }
        check("G14",table?.numberOfRows == 12 && table?.tableColumns.map(\.title) == ["Name","Kind","Modified","Size"],"the list shows name, kind, date and size","\(table?.tableColumns.map(\.title) ?? [])"); picture("10-list"); UserDefaults.standard.set("grid",forKey:"zefi.view"); await pause(0.5)
        browser.place = .shared; _ = await until { browser.files.count == 3 }
        check("G15",button("Add") == nil && menu("File Upload")?.isEnabled == false,"Shared has no plus button"); check("L0",button("Open Link") != nil && !sidebar.contains("Open Link"),"Open Link is on the Shared page, not among the places"); picture("11-shared")
        browser.place = .drive; _ = await until { browser.files.count == 12 }; check("G16",button("Add") != nil && button("Open Link") == nil && menu("File Upload")?.isEnabled == true,"the plus button returns in My Drive","button \(button("Add") != nil), menu \(menu("File Upload")?.isEnabled ?? false)")
        FakeGoogle.mode = .slow; browser.open(DriveFile(id:"clients",name:"Client work",mimeType:FakeGoogle.folder)); await pause(0.5); check("G17",shows("Loading files"),"a slow folder shows that it is loading"); _ = await until { !browser.loading }; FakeGoogle.mode = .normal; browser.back(); await pause(0.5)
    }
    func adding() async {
        await press("Add"); check("P1",["New Folder","File Upload","Folder Upload"].allSatisfy { button($0) != nil },"the plus menu offers all three choices"); picture("12-plus-menu")
        await press("New Folder",wait:1); check("P2",shows("Let Zefi add files?") && !drive.canAdd,"the first time asks before Google does"); picture("13-permission")
        let before = opened.count; await press("Continue"); _ = await until { opened.count == before + 1 }
        check("P3",opened.last?.absoluteString.contains("drive.file") == true && shows("Finish in your browser"),"Continue asks Google for the extra permission"); await answer("code=add",at:before)
        check("P4",drive.canAdd && shows("New Folder") && !enabled("Create"),"after approval it goes straight to naming, and a name is required")
        await type("Field recordings"); picture("14-new-folder"); await press("Create",wait:1.2)
        check("P5",FakeGoogle.made.contains { $0["name"] as? String == "Field recordings" } && window.attachedSheet == nil && button("Field recordings") != nil,"the new folder is made and appears")
        // A file picker runs until it is answered, so a timer closes it.
        for (id,title) in [("P6","File Upload"),("P7","Folder Upload")] {
            var asked = ""; let timer = Timer(timeInterval:0.3,repeats:true) { _ in MainActor.assumeIsolated { if let panel = NSApp.modalWindow as? NSOpenPanel { asked = panel.message; panel.cancel(nil) } } }
            RunLoop.main.add(timer,forMode:.common); await choose(title); timer.invalidate()
            check(id,asked.contains("My Drive"),"\(title) in the File menu opens the picker and names the folder","“\(asked)”")
        }
        browser.open(DriveFile(id:"viewonly",name:"Sound effects",mimeType:FakeGoogle.folder,capabilities:.init(canAddChildren:false))); await pause(0.8)
        check("P8",button("Add") == nil,"view-only folders have no plus button"); browser.back(); await pause(0.5)
    }
    func links() async {
        browser.place = .shared; _ = await until { browser.files.count == 3 }; await press("Open Link"); check("L1",window.attachedSheet != nil && !enabled("Open"),"Open Link waits for a link")
        await type("https://example.com/x"); await press("Open"); check("L2",shows("Enter a Google Drive link."),"other websites are refused"); picture("15-link-refused")
        await type("https://drive.google.com/file/d/nothere/view"); await press("Open",wait:1); check("L3",shows("Nothing was found at this link"),"a dead link is explained"); picture("16-link-missing")
        await type("https://drive.google.com/drive/folders/linked"); await press("Open",wait:1.2)
        check("L4",window.attachedSheet == nil && window.title == "Final delivery files" && sidebar.contains("Linked"),"a folder link opens under its own name and stays in the sidebar as Linked","\(window.title) \(sidebar)")
        check("L6",sidebar == ["Google","My Drive","Shared","Linked","Mac","Downloads"] && sidebar.allSatisfy { $0.split(separator:" ").count <= 2 },"every sidebar name is one or two words","\(sidebar)"); picture("17-linked")
        await shortcut(37,"l",.command); await type("https://drive.google.com/file/d/photo/view"); await press("Open",wait:1.5)
        check("L5",preview.isOpen && preview.item?.file.id == "photo","a file link opens its preview"); await key(53,"\u{1b}"); browser.place = .drive; _ = await until { browser.files.count == 13 }
    }
    func show(_ id: String) async { if let file = browser.files.first(where:{ $0.id == id }) { services.open(file) }; _ = await until(8) { if case .loading = preview.content { return false }; return true }; await pause(0.6) }
    func previews() async {
        await press("Waterfall.jpg"); _ = await until(8) { if case .image = preview.content { return true }; return false }
        check("V1",window.title == "Waterfall.jpg" && shows("1600 × 1000") && button("Download") != nil,"a photo opens with its details and Download","\(everything.filter { role($0) == .staticText || role($0) == .group }.map { name($0) + "=" + value($0) }.filter { $0.count > 1 }.suffix(14))"); picture("18-photo")
        await press("Details"); check("V2",!shows("Dimensions"),"details can be hidden"); await press("Details")
        let index = preview.index; await key(124,"\u{F703}"); check("V3",preview.index == index + 1 || preview.items.count == index + 1,"the right arrow key moves on","\(index) to \(preview.index)"); await key(123,"\u{F702}")
        await key(49," "); check("V4",!preview.isOpen && window.title == "My Drive","Space closes the preview")
        await show("clip"); if case .media = preview.content { check("V5",true,"video plays in the window") } else { check("V5",false,"video plays in the window","\(preview.content)") }; await pause(0.6); picture("19-video")
        await show("paper"); if case .pdf = preview.content { check("V6",true,"a PDF opens") } else { check("V6",false,"a PDF opens") }; picture("20-pdf")
        await show("doc"); if case .pdf = preview.content { check("V7",!enabled("Download"),"a Google Doc opens, without offering a download") } else { check("V7",false,"a Google Doc opens") }
        await show("sheet"); await pause(0.8); picture("21-text"); if case .document = preview.content { check("V8",true,"text and Office files open") } else { check("V8",false,"text and Office files open") }
        await show("huge"); check("V9",shows("This preview needs the whole file."),"a very large preview asks first"); picture("22-large")
        await show("locked"); check("V10",shows("The owner has turned off downloads") && !enabled("Download"),"a protected file says why it cannot open"); picture("23-protected")
        await show("big"); check("V11",shows("Zefi can’t preview this kind of file."),"other files say so and can be downloaded"); await press("Close Preview"); check("V12",!preview.isOpen,"the back arrow closes the preview")
    }
    func downloads() async {
        for id in ["paper","photo","big","long"] { browser.click(id,toggle:true) }; await pause(0.5); await press("Download"); _ = await until { manager.jobs.count == 4 }
        check("D20",browser.selection.isEmpty && manager.jobs.count == 4 && shows("4 files added"),"Download queues the selection and confirms it"); picture("24-queued")
        _ = await until { manager.jobs.filter { $0.status == .completed }.count >= 2 }
        await manager.enqueue([DriveFile(id:"archive",name:"Sessions.zip",mimeType:"application/zip",size:String(FakeGoogle.big))])
        await choose("Pause All Downloads"); browser.place = .downloads; _ = await until { manager.activeCount == 0 }; await pause(0.4)
        check("D21",manager.jobs.contains { $0.status == .paused } && button("Resume All") != nil && button("Pause All") == nil,"Pause All in the menu pauses, and the page offers Resume All","\(manager.jobs.map { "\($0.file.id) \($0.status)" })")
        await press("Resume All",wait:1.6); check("D22",manager.jobs.contains { $0.status == .downloading } && button("Pause All") != nil && shows("/s"),"Resume All starts them, with speed and time left")
        manager.jobs.append(DownloadJob(file:DriveFile(id:"gone2",name:"Old notes.pages",mimeType:"application/zip",size:"200000"),path:manager.directory + "/Old notes.pages",status:.failed,total:200_000,error:"Drive denied the download or reached a quota. Check file permissions and try later."))
        manager.jobs.append(DownloadJob(file:DriveFile(id:"gone",name:"Old backup.zip",mimeType:"application/zip",size:"50000000"),path:manager.directory + "/Old backup.zip",status:.failed,received:9_000_000,total:50_000_000,error:"File not found or no longer shared with you.")); await pause(0.8); picture("25-downloads")
        check("D23",shows("In progress") && shows("Failed") && shows("Completed") && button("Try All Again") != nil && button("Clear List") != nil,"downloads are grouped by what they need")
        let big = manager.jobs.first { $0.file.id == "big" }!.id; await press("Pause"); check("D24",manager.jobs.contains { $0.status == .paused },"one download can pause alone"); await press("Resume")
        manager.pauseAll(); _ = await until { manager.activeCount == 0 }; let part = manager.jobs.first { $0.id == big }!.partial
        await press("Remove download"); check("D25",shows("Remove this download?"),"removing an unfinished download asks first"); picture("26-remove"); await press("Remove and Delete Partial File"); _ = await until { !manager.jobs.contains { $0.id == big } }
        check("D26",!manager.jobs.contains { $0.id == big } && !FileManager.default.fileExists(atPath:part.path),"removing deletes only that part")
        check("D28",button("Resume All") == nil && button("Resume") != nil,"with one download left, only its own buttons show")
        let kept = manager.jobs.filter { $0.status == .completed }.map(\.destination); await press("Clear List"); check("D27",!manager.jobs.contains { $0.status == .completed } && kept.count >= 2 && kept.allSatisfy { FileManager.default.fileExists(atPath:$0.path) },"Clear List keeps the files")
        browser.place = .drive; _ = await until { browser.files.count == 13 }
    }
    func uploading() async {
        let folder = work.appendingPathComponent("samples"); try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let sizes = [("Packing list.txt",900),("Holiday video.mov",14_000_000),("Beach photos.zip",6_000_000),("Song.mp3",6_000_000),("Tickets.pdf",3_000_000)]
        let files = sizes.map { name,size -> URL in let url = folder.appendingPathComponent(name); try? Data(count:size).write(to:url); return url }, missing = URL(fileURLWithPath:"/nonexistent/Old notes.pages")
        check("U10",button("Close") == nil,"the upload panel stays away until it is needed")
        services.upload(files + [missing]); await pause(2.5); check("U11",button("Close") != nil && shows("Uploading"),"adding files opens the panel"); picture("27-uploading")
        await press("Pause All"); let sent = uploads.jobs.map(\.sent); await pause(0.6); check("U12",UploadSummary(uploads.jobs).paused && uploads.jobs.map(\.sent) == sent && shows("Paused"),"Pause All stops every upload"); picture("28-upload-paused")
        await press("Resume All"); check("U13",!UploadSummary(uploads.jobs).paused,"Resume All starts them again")
        await press("Pause"); check("U14",uploads.jobs.filter { $0.status == .paused }.count == 1 && uploads.unfinished > 1,"one file can pause alone"); await press("Resume")
        let count = uploads.jobs.count; await press("Cancel upload"); check("U15",uploads.jobs.count == count - 1,"one file can be cancelled")
        await show("photo"); check("U16",button("Close") == nil && preview.isOpen,"the panel steps aside for a preview"); preview.close(); await pause(0.8); check("U17",button("Close") != nil,"and comes back after it")
        await press("Close"); check("U18",!uploads.showing && uploads.unfinished > 0 && button("Uploads") != nil,"closing keeps uploads going, with a button to bring it back"); await press("Uploads")
        check("U19",uploads.showing && button("Close") != nil,"the Uploads button brings the panel back")
        _ = await until(40) { uploads.unfinished == 0 }; check("U20",shows("not added") || shows("All done"),"the end result is clear"); picture("29-upload-done")
        await press("Close"); check("U21",uploads.jobs.isEmpty && button("Close") == nil && button("Uploads") == nil,"closing afterwards leaves nothing behind")
    }
    func settings() async {
        await choose("Settings…"); _ = await until { NSApp.windows.contains { $0.isVisible && $0 !== window && $0.frame.width > 400 } }
        check("T1",shows("sam@example.com") && shows("Google storage") && shows("2 TB used") && shows("Can add files") && shows("Save to") && button("Choose…") != nil,"Settings shows the account, storage, access and save folder")
        check("T2",!shows("Google client") && button("Import JSON…") == nil,"the client import is hidden in a configured build")
        let folder = manager.directory; manager.directory = defaultFolder; await pause(0.4)
        check("T5",everything.contains { value($0).hasPrefix("Downloads · ") && value($0).hasSuffix(" free") } && !shows("~/"),"the save folder is a simple name, not a path"); defer { manager.directory = folder }
        let panel = NSApp.windows.first { $0.isVisible && $0 !== window && $0.frame.width > 400 }
        panel?.setFrameOrigin(NSPoint(x:500,y:300)); await pause(0.3); picture("30-settings")
        await press("Sign Out…"); check("T3",shows("Sign out of Google Drive?") && shows("Unfinished uploads will stop"),"signing out asks first and says what stops"); picture("31-sign-out")
        await press("Cancel"); check("T4",drive.connected,"cancelling keeps the sign-in"); panel?.close(); await pause(0.4)
    }
    func small() async {
        window.setContentSize(NSSize(width:300,height:200)); await pause(0.8); let size = window.contentLayoutRect.size
        check("Z1",size.width >= 820 && window.frame.height >= 560,"the window cannot get too small to use","\(size)"); picture("32-small-grid")
        browser.click("photo"); browser.click("trip",toggle:true); await pause(0.5); picture("33-small-selection"); browser.selection = []
        await show("photo"); picture("34-small-preview"); preview.close(); await pause(0.4)
        services.upload([work.appendingPathComponent("samples/Holiday video.mov"),work.appendingPathComponent("samples/Song.mp3")]); await pause(1.5); picture("35-small-upload"); check("Z2",button("Add") != nil && button("Close") != nil,"the plus button and panel still fit at the smallest size")
        uploads.pauseAll(); uploads.jobs.map(\.id).forEach(uploads.remove); uploads.hide(); await pause(0.6)
        window.setFrame(NSRect(x:200,y:120,width:1120,height:740),display:true); await pause(0.6)
    }
    func problems() async {
        FakeGoogle.mode = .offline; browser.open(DriveFile(id:"trip2",name:"Iceland trip",mimeType:FakeGoogle.folder)); _ = await until { browser.error != nil }
        check("E1",shows("Couldn’t load this folder") && button("Try Again") != nil,"offline, a folder explains the problem"); picture("36-offline")
        FakeGoogle.mode = .normal; await press("Try Again",wait:1); check("E2",browser.error == nil,"Try Again works once the connection is back"); browser.back(); await pause(0.5)
        manager.message = "Your download queue could not be read. It was kept as queue-unreadable-1A2B.json."; await pause(0.5); picture("37-message"); await press("Dismiss"); check("E3",manager.message == nil,"problems stay until dismissed")
    }
    func leaving() async {
        services.upload([work.appendingPathComponent("samples/Holiday video.mov")]); await pause(0.8)
        // The quit question runs until it is answered, so a timer reads it and chooses Keep Uploading.
        var asked = ""; let timer = Timer(timeInterval:0.3,repeats:true) { _ in MainActor.assumeIsolated { if let panel = NSApp.modalWindow { asked = self.views(panel.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator:" "); NSApp.stopModal(withCode:.alertFirstButtonReturn) } } }
        RunLoop.main.add(timer,forMode:.common); let reply = (NSApp.delegate as? NSApplicationDelegate)?.applicationShouldTerminate?(NSApp); timer.invalidate()
        check("Q1",reply == .terminateCancel && asked.contains("Stop uploading and quit?"),"quitting during an upload asks first","“\(asked)”"); await pause(0.4)
        await choose("Settings…"); await press("Sign Out…"); await press("Sign Out",wait:1.2)
        check("Q2",!drive.connected && browser.files.isEmpty && !shows("Sam Taylor") && uploads.unfinished == 0 && button("Sign in with Google") != nil,"signing out clears the account, files and uploads"); picture("38-signed-out")
        check("Q3",FileManager.default.fileExists(atPath:manager.directory),"downloaded files stay on the Mac")
    }
}
