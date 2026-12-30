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
// What macOS hands to a view while something is dragged over it.
final class TestDrag: NSObject, NSDraggingInfo {
    weak var view: NSView?
    var draggingLocation = NSPoint.zero
    let draggingPasteboard = NSPasteboard.withUniqueName()
    @MainActor init(_ fill: (NSPasteboard) -> Void) { super.init(); draggingPasteboard.clearContents(); fill(draggingPasteboard) }
    var draggingDestinationWindow: NSWindow? { view?.window }
    let draggingSourceOperationMask: NSDragOperation = [.copy,.move,.generic]
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil, draggingSource: Any? = nil, draggingSequenceNumber = Int.random(in:1...1_000_000)
    var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions,for view: NSView?,classes: [AnyClass],searchOptions: [NSPasteboard.ReadingOptionKey:Any],using block: (NSDraggingItem,Int,UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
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
    // The checks name things in English. In another language they look for the translation, so the same steps can run.
    func local(_ english: String) -> String { Bundle.main.localizedString(forKey:english,value:english,table:nil) }
    func shows(_ text: String) -> Bool { let text = local(text); return everything.contains { name($0).contains(text) || value($0).contains(text) } }
    var pressable: [AnyObject] { everything.filter { [.button,.link,.radioButton,.menuButton,.popUpButton,.checkBox].contains(role($0)) } }
    func button(_ label: String) -> AnyObject? {
        let label = local(label)
        // A toolbar item wraps the button inside it, so prefer the button.
        let same = pressable.filter { name($0) == label }
        return same.first { !($0 is NSView) } ?? same.first ?? pressable.first { name($0).hasPrefix(label + ",") }
    }
    // Nothing in the files' toolbar sits to the right of this button. The panel's own buttons, further right, don't count.
    func toolbarLast(_ label: String) -> Bool {
        guard let target = button(label), let frame = target.accessibilityFrame?() else { return false }
        return !pressable.contains { other in
            guard name(other) != local(label), let f = other.accessibilityFrame?(), f.width > 0, abs(f.midY - frame.midY) < 14 else { return false }
            return f.minX >= frame.maxX - 1 && f.minX < frame.maxX + 40
        }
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
        func find(_ menu: NSMenu) -> NSMenuItem? { /* As when it opens. */ menu.delegate?.menuNeedsUpdate?(menu); menu.update(); for item in menu.items { if item.title == title || item.title == local(title) { return item }; if let sub = item.submenu, let found = find(sub) { return found } }; return nil }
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
        await signIn(); await browsing(); await adding(); await links(); await dragging(); await sharing(); await previews(); await downloads(); await uploading(); await settings(); await small(); await problems(); await leaving()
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
        check("G2",button("My Drive") != nil && button("Iceland trip") != nil && button("Back") != nil,"inside folders there is a path and a Back button"); picture("06-inside-folder"); check("G18",shows("This folder, Day 1"),"the path ends with the folder on screen")
        let deep = ["Photos","Selected by the whole family","Morning","Best","Prints"].map { DriveFile(id:"trip",name:$0,mimeType:FakeGoogle.folder) }; deep.forEach(browser.open); await pause(0.8); check("G19",pressable.contains { ($0.accessibilityHelp?() ?? nil) == "More folders" } && button("Morning") != nil && button("Photos") == nil,"a long path stays on one line"); picture("06b-deep"); browser.go(to:2); await pause(0.5)
        await press("Back"); check("G3",browser.title == "Iceland trip","Back goes up one folder"); await press("Day 1"); await press("My Drive"); check("G4",browser.title == "My Drive" && browser.path.isEmpty,"the path jumps to any parent","\(browser.title)")
        await press("Empty folder"); _ = await until { !browser.loading }; check("G5",shows("This folder is empty") && button("Choose Files…") != nil,"an empty folder says so, and offers to add files"); picture("07-empty-folder"); await press("Back")
        browser.query = "water"; await pause(0.5); check("G6",browser.visible.map(\.id) == ["photo"] && window.subtitle == "1 of 12 items","search narrows the list and the count","\(window.subtitle)")
        browser.query = "zzz"; await pause(0.5); check("G7",shows("zzz"),"a search without results says so"); picture("08-no-results"); browser.query = ""
        browser.kind = .audio; await pause(0.4); check("G8",browser.visible.map(\.id) == ["long"],"filtering by kind works")
        browser.kind = nil; browser.order = [BrowserModel.bySize]; await pause(0.4); check("G9",browser.visible.first?.isFolder == true && browser.visible.first { !$0.isFolder }?.id == "huge","sorting by size keeps folders first"); browser.order = [BrowserModel.byName]
        browser.click("photo"); browser.click("paper",toggle:true); browser.click("trip",toggle:true); await pause(0.6)
        check("G10",shows("3 selected") && enabled("Download"),"selecting shows how many, how big, and where it goes"); picture("09-selection")
        await key(53,"\u{1b}"); check("G11",browser.selection.isEmpty,"Escape clears the selection")
        await shortcut(0,"a",.command); check("G12",browser.selection.count == 12,"Command-A selects everything","\(browser.selection.count)"); browser.selection = []
        browser.click("doc"); await pause(0.5); check("G13",enabled("Download"),"a Google Doc can be downloaded, as a Word file"); browser.selection = []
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
        await type("Field recordings"); check("P10",button("Colour 16") != nil && button("Travel") != nil && button("No icon") != nil,"a new folder can have a colour and an icon"); await press("Colour 16"); await press("Travel"); picture("14-new-folder"); await press("Create",wait:1.2)
        check("P11",FakeGoogle.made.contains { $0["name"] as? String == "Field recordings" && $0["folderColorRgb"] as? String == "#4986e7" && ($0["appProperties"] as? [String:String])?["zefiSymbol"] == "airplane" },"the folder is made with them")
        check("P5",FakeGoogle.made.contains { $0["name"] as? String == "Field recordings" } && window.attachedSheet == nil && button("Field recordings") != nil,"the new folder is made and appears")
        // A file picker runs until it is answered, so a timer closes it.
        for (id,title) in [("P6","File Upload"),("P7","Folder Upload")] {
            var asked = ""; let timer = Timer(timeInterval:0.3,repeats:true) { _ in MainActor.assumeIsolated { if let panel = NSApp.modalWindow as? NSOpenPanel { asked = panel.message; panel.cancel(nil) } } }
            RunLoop.main.add(timer,forMode:.common); await choose(title); timer.invalidate()
            check(id,asked.contains("My Drive"),"\(title) in the File menu opens the picker and names the folder","“\(asked)”")
        }
        browser.open(DriveFile(id:"viewonly",name:"Sound effects",mimeType:FakeGoogle.folder,capabilities:.init(canAddChildren:false))); await pause(0.8)
        check("P8",button("Add") == nil,"view-only folders have no plus button"); browser.open(DriveFile(id:"empty",name:"Old sounds",mimeType:FakeGoogle.folder,capabilities:.init(canAddChildren:false))); await pause(0.8); check("P9",shows("only its editors can add files") && button("Choose Files…") == nil,"an empty view-only folder does not offer to add files"); picture("14b-empty-viewonly"); browser.back(); await pause(0.4); browser.back(); await pause(0.5)
    }
    // Drops things the way macOS does: it finds the view under the pointer and tells it what is over it.
    func dropView(_ point: NSPoint) -> NSView? {
        views(window.contentView).filter { view in !view.isHiddenOrHasHiddenAncestor && view.convert(view.bounds,to:nil).contains(point) && view.registeredDraggedTypes.contains { ["public.data","public.item","com.zefi.drive-items"].contains($0.rawValue) } }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
    func middle(_ label: String) -> NSPoint? {
        guard let frame = button(label)?.accessibilityFrame?(), frame.width > 0 else { print("      nothing to drop on: \(label)"); return nil }
        return window.convertPoint(fromScreen:NSPoint(x:frame.midX,y:frame.midY))
    }
    func over(_ drag: TestDrag,_ point: NSPoint?) async -> NSDragOperation {
        guard let point else { return [] }
        drag.draggingLocation = point; let view = dropView(point)
        if view !== drag.view { drag.view?.draggingExited(drag); drag.view = view; _ = view?.draggingEntered(drag) }
        let operation = view?.draggingUpdated(drag) ?? []; await pause(0.3); return operation
    }
    func letGo(_ drag: TestDrag) async {
        if let view = drag.view, view.draggingUpdated(drag) != [], view.prepareForDragOperation(drag) { _ = view.performDragOperation(drag); view.concludeDragOperation(drag) } else { drag.view?.draggingExited(drag) }
        drag.view = nil; await pause(1)
    }
    func pick(_ ids: String...) -> TestDrag {
        services.moves.startDrag(browser.files.filter { ids.contains($0.id) }) { false }; return TestDrag { $0.setData(Data([1]),forType:.init("com.zefi.drive-items")) }
    }
    func files(_ names: String...) -> TestDrag {
        let urls = names.map { name -> URL in let url = work.appendingPathComponent(name); try? Data(count:900).write(to:url); return url }; return TestDrag { $0.writeObjects(urls as [NSURL]) }
    }
    func dragging() async {
        // Files from the Mac.
        var drag = files("Dropped here.txt"); let page = NSPoint(x:700,y:60)
        var operation = await over(drag,page); check("X1",operation == .copy && services.drops.hover?.text == "Upload to My Drive","over the page, files from the Mac say where they will go","\(operation) \(String(describing:services.drops.hover))"); picture("40-drag-page")
        operation = await over(drag,middle("Iceland trip")); check("X2",operation == .copy && services.drops.hover?.text == "Upload to “Iceland trip”","over a folder, they will go into that folder","\(operation) \(String(describing:services.drops.hover))"); picture("41-drag-folder")
        await letGo(drag); check("X3",uploads.jobs.count == 1 && uploads.jobs[0].folder?.id == "trip" && services.drops.hover == nil,"dropping uploads into that folder","\(uploads.jobs.map { $0.folder?.id ?? "root" })"); _ = await until { uploads.unfinished == 0 }; uploads.hide(); await pause(0.6)
        // Moving, first without permission for existing files.
        drag = pick("photo"); operation = await over(drag,middle("Iceland trip")); check("X4",operation == .move && services.drops.hover?.text == "Move “Waterfall.jpg” to “Iceland trip”","a dragged file says where it will move","\(operation) \(String(describing:services.drops.hover))"); picture("42-drag-move")
        operation = await over(drag,page); check("X5",operation == [] && services.drops.hover == nil,"a file cannot be dropped where it already is"); _ = await over(drag,middle("Iceland trip")); await letGo(drag)
        check("X6",shows("Let Zefi make changes?") && shows("Moving files that were already there") && FakeGoogle.moved.isEmpty,"the first move explains full access before Google does"); picture("43-full-access")
        let before = opened.count; await press("Continue"); _ = await until { opened.count == before + 1 }; let scope = opened.last.flatMap { URLComponents(url:$0,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "scope" }?.value } ?? ""
        check("X7",scope.split(separator:" ").contains(Substring(DriveService.moveScope)),"Continue asks Google for full access"); await answer("code=move",at:before); _ = await until { FakeGoogle.moved["photo"] != nil }; await pause(0.6)
        check("X8",FakeGoogle.moved["photo"] == "trip" && button("Waterfall.jpg") == nil && shows("Moved “Waterfall.jpg” to “Iceland trip”") && button("Undo") != nil,"after approval the move finishes and can be undone"); picture("44-moved")
        await press("Undo"); _ = await until { FakeGoogle.moved["photo"] == "root" }; await pause(0.5); check("X9",button("Waterfall.jpg") != nil && button("Undo") == nil,"Undo brings it back")
        // Several at once, into a folder other people can open.
        browser.click("photo"); browser.click("paper",toggle:true); drag = pick("photo","paper"); _ = await over(drag,middle("Client work")); check("X10",services.drops.hover?.text == "Move 2 items to “Client work”","several files move together"); await letGo(drag)
        check("X11",shows("Move to a shared folder?") && FakeGoogle.moved["paper"] == nil,"moving into a shared folder asks first"); picture("45-share"); await press("Cancel"); check("X12",FakeGoogle.moved["paper"] == nil && button("Itinerary.pdf") != nil,"cancelling moves nothing"); browser.selection = []
        // Waiting on a folder opens it, and the drop goes to the folder now on screen.
        drag = pick("paper"); _ = await over(drag,middle("Empty folder")); await pause(1.2); _ = await until { !browser.loading }; check("X13",browser.title == "Empty folder","waiting over a folder opens it",browser.title)
        operation = await over(drag,NSPoint(x:650,y:300)); check("X14",operation == .move && shows("Move “Itinerary.pdf” to “Empty folder”"),"the empty folder says what will arrive","\(operation)"); picture("46-empty-drag"); await letGo(drag)
        check("X15",FakeGoogle.moved["paper"] == "empty" && browser.files.map(\.id) == ["paper"],"and it arrives there"); picture("47-arrived")
        drag = pick("paper"); operation = await over(drag,middle("Back")); drag.view?.draggingExited(drag); drag.view = nil; browser.back(); _ = await until { browser.files.count == 12 }
        browser.open(browser.files.first { $0.id == "empty" }!); browser.open(DriveFile(id:"day1",name:"Day 1",mimeType:FakeGoogle.folder)); _ = await until { browser.files.count == 1 }
        drag = pick("sunset"); operation = await over(drag,middle("My Drive")); check("X16",operation == .move && services.drops.hover?.text == "Move “Sunset.jpg” to My Drive","the path above the files takes drops too","\(operation) \(String(describing:services.drops.hover))"); picture("48-drag-path"); await letGo(drag)
        check("X17",FakeGoogle.moved["sunset"] == "root","and moves files up"); services.moves.undo(); await pause(1.2)
        browser.go(to:1); _ = await until { browser.title == "Empty folder" && browser.files.count == 1 }
        drag = pick("paper"); if let row = views(window.contentView).compactMap({ $0 as? NSOutlineView }).first { let frame = row.convert(row.rect(ofRow:1),to:nil); operation = await over(drag,NSPoint(x:frame.midX,y:frame.midY)) }
        check("X18",operation == .move && services.drops.hover?.text == "Move “Itinerary.pdf” to My Drive","My Drive in the sidebar takes drops","\(operation) \(String(describing:services.drops.hover))"); picture("49-drag-sidebar"); await letGo(drag); browser.place = .shared; browser.place = .drive
        _ = await until { browser.files.count == 13 }; check("X19",FakeGoogle.moved["paper"] == "root" && browser.files.count == 13,"and moves files there","\(FakeGoogle.moved)")
        UserDefaults.standard.set("list",forKey:"zefi.view"); browser.open(browser.files.first { $0.id == "trip" }!); _ = await until { browser.files.count >= 2 }; picture("53-list-inside"); UserDefaults.standard.set("grid",forKey:"zefi.view"); browser.back(); await pause(0.8)
        // Refusals.
        drag = pick("trip"); operation = await over(drag,middle("Iceland trip")); check("X20",operation == [] && services.drops.hover == nil,"a folder cannot go into itself"); await letGo(drag)
        drag = pick("locked"); _ = await over(drag,middle("Iceland trip")); await letGo(drag); check("X21",shows("You don’t have permission to move “Contract.docx” there.") && button("Contract.docx") != nil,"a refused file comes back with a reason"); picture("50-refused"); await press("Dismiss")
        browser.place = .shared; _ = await until { browser.files.count == 3 }; drag = files("Dropped here.txt"); operation = await over(drag,middle("Sound effects")); check("X22",operation == [] && services.drops.hover?.text == "You can’t add to “Sound effects”","a view-only folder says it cannot take files","\(operation) \(String(describing:services.drops.hover))"); picture("51-drag-viewonly"); await letGo(drag)
        browser.place = .drive; _ = await until { browser.files.count == 13 }
        // The list view.
        UserDefaults.standard.set("list",forKey:"zefi.view"); await pause(1); drag = pick("photo")
        if let table = views(window.contentView).compactMap({ $0 as? NSTableView }).first(where:{ $0.tableColumns.count == 4 }), let index = browser.visible.firstIndex(where:{ $0.id == "trip" }) {
            let frame = table.convert(table.rect(ofRow:index),to:nil); operation = await over(drag,NSPoint(x:frame.minX + 160,y:frame.midY)); picture("52-drag-list"); await letGo(drag)
            check("X23",FakeGoogle.moved["photo"] == "trip" && !browser.files.contains { $0.id == "photo" },"in the list, dropping on a folder's row moves there","\(operation) \(FakeGoogle.moved)")
        } else { check("X23",false,"in the list, dropping on a folder's row moves there") }
        if FakeGoogle.moved["photo"] == "trip" { await shortcut(6,"z",.command); await pause(1) }; check("X24",FakeGoogle.moved["photo"] == "root" && browser.files.count == 13,"Command-Z undoes a move","\(browser.files.count)")
        services.moves.notice = nil; UserDefaults.standard.set("grid",forKey:"zefi.view"); services.moves.endDrag(); await pause(0.6)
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
    func sharing() async {
        services.sharing = browser.files.first { $0.id == "paper" }; _ = await until { shows("Alex Morgan") }
        check("Y1",shows("Share “Itinerary.pdf”") && shows("Alex Morgan") && shows("Owner") && shows("General access") && button("Copy Link") != nil,"Share shows who can open a file"); picture("60-share")
        let old = NSPasteboard.general.string(forType:.string); await press("Copy Link"); check("Y2",NSPasteboard.general.string(forType:.string) == "https://drive.google.com/x/paper" && button("Link Copied") != nil,"Copy Link copies it"); NSPasteboard.general.clearContents(); if let old { NSPasteboard.general.setString(old,forType:.string) }
        await type("jo"); check("Y3",!enabled("Send"),"an unfinished address cannot be sent"); await type("jo@example.com"); picture("61-invite"); await press("Send",wait:1)
        check("Y4",FakeGoogle.people.contains { $0["emailAddress"] as? String == "jo@example.com" && $0["role"] as? String == "reader" } && shows("jo@example.com") && button("Done") != nil,"an invited person appears as a viewer"); picture("62-invited"); await press("Done")
        check("Y5",window.attachedSheet == nil && browser.files.first { $0.id == "paper" }?.shared == true,"the file then counts as shared")
        services.coloring = ColorRequest(folders:browser.files.filter { $0.id == "trip" }); await pause(0.8); check("Y6",shows("Colour & Icon") && button("Colour 3") != nil && button("Music") != nil && !enabled("Save"),"folder colours come from Google, with icons beside them"); await press("Colour 3"); await press("Music"); picture("63-colour"); await press("Save",wait:1)
        check("Y7",FakeGoogle.colors["trip"] == "#f83a22" && FakeGoogle.symbols["trip"] == "music.note" && browser.files.first { $0.id == "trip" }?.symbol == "music.note","the folder takes the new colour and icon"); picture("64-coloured")
    }
    func previews() async {
        await press("Waterfall.jpg"); _ = await until(8) { if case .image = preview.content { return true }; return false }
        check("V1",window.title == "Waterfall.jpg" && shows("1600 × 1000 · 1.6 MP") && shows("iPhone 16 Pro") && shows("ISO 80") && shows("1/250 s") && shows("ƒ/1.8") && button("Download") != nil,"a photo opens with its camera, lens, exposure and Download","\(everything.filter { role($0) == .staticText || role($0) == .group }.map { name($0) + "=" + value($0) }.filter { $0.count > 1 }.suffix(14))"); picture("18-photo")
        await press("Details"); check("V2",!shows("Dimensions"),"details can be hidden"); await press("Details")
        let index = preview.index; await key(124,"\u{F703}"); check("V3",preview.index == index + 1 || preview.items.count == index + 1,"the right arrow key moves on","\(index) to \(preview.index)"); await key(123,"\u{F702}")
        await key(49," "); check("V4",!preview.isOpen && window.title == "My Drive","Space closes the preview")
        await show("clip"); if case .media = preview.content { check("V5",true,"video plays in the window") } else { check("V5",false,"video plays in the window","\(preview.content)") }; await pause(0.6); _ = await until { preview.facts.values.contains { $0.video != nil } }; check("V13",shows("Codec") && shows("Frame rate") && shows("640 × 360"),"a video shows its codec, frame rate and resolution"); picture("19-video")
        await show("paper"); if case .pdf = preview.content { check("V6",true,"a PDF opens") } else { check("V6",false,"a PDF opens") }; picture("20-pdf")
        await show("doc"); if case .pdf = preview.content { check("V7",enabled("Download"),"a Google Doc opens, and offers a Word download") } else { check("V7",false,"a Google Doc opens") }
        await show("sheet"); await pause(0.8); picture("21-text"); if case .document = preview.content { check("V8",true,"text and Office files open") } else { check("V8",false,"text and Office files open") }
        await show("huge"); check("V9",shows("This preview needs the whole file."),"a very large preview asks first"); picture("22-large")
        await show("locked"); check("V10",shows("The owner has turned off downloads") && !enabled("Download"),"a protected file says why it cannot open"); picture("23-protected")
        await show("big"); check("V11",shows("Zefi can’t preview this kind of file."),"other files say so and can be downloaded"); await press("Close Preview"); check("V12",!preview.isOpen,"the back arrow closes the preview")
    }
    func downloads() async {
        for id in ["paper","photo","big","long"] { browser.click(id,toggle:true) }; await pause(0.5); await press("Download"); _ = await until { manager.jobs.count == 4 }
        check("D20",browser.selection.isEmpty && manager.jobs.count == 4 && button("Hide Transfers") != nil && shows("Downloading"),"Download queues the selection and opens the panel beside the files"); picture("24-queued")
        await press("Pause"); _ = await until { manager.activeCount == 0 }; check("D30",shows("Paused") && button("Resume") != nil,"a download can pause in the panel"); picture("24b-panel-paused"); await press("Resume")
        await press("Hide Transfers"); check("D31",button("Hide Transfers") == nil && toolbarLast("Show Transfers") && manager.jobs.count == 4 && button("Show Transfers") != nil,"closing keeps downloads going, with a button to bring the panel back"); await press("Show Transfers"); check("D32",button("Hide Transfers") != nil,"and the button does")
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
        browser.place = .drive; _ = await until { browser.files.count == 13 }; manager.hide(); await pause(0.6)
        check("H1",button("Itinerary.pdf").map { name($0).contains("on this Mac") } == true && button("Print layout.pdf").map { name($0).contains("on this Mac") } == false,"files already on this Mac are marked, even after clearing the list"); browser.click("paper"); await pause(0.4)
        check("H2",shows("already on this Mac"),"selecting one says so"); picture("26b-on-this-mac"); let count = manager.jobs.count; await press("Download",wait:1)
        check("H3",shows("“Itinerary.pdf” is already on this Mac") && manager.jobs.count == count && button("Show in Finder") != nil,"downloading it again asks first"); picture("26c-already-here"); await press("Skip"); check("H4",manager.jobs.count == count,"skipping downloads nothing")
        browser.click("paper"); await pause(0.4); await press("Download",wait:1); await press("Download Again"); _ = await until { manager.jobs.contains { $0.path.hasSuffix("Itinerary (2).pdf") && $0.status == .completed } }
        check("H5",manager.jobs.contains { $0.path.hasSuffix("Itinerary (2).pdf") } && kept.allSatisfy { FileManager.default.fileExists(atPath:$0.path) },"Download Again adds a second copy and keeps the first"); manager.hide(); manager.clearCompleted(); await pause(0.6)
    }
    func uploading() async {
        let folder = work.appendingPathComponent("samples"); try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let sizes = [("Packing list.txt",900),("Holiday video.mov",14_000_000),("Beach photos.zip",6_000_000),("Song.mp3",6_000_000),("Tickets.pdf",3_000_000)]
        let files = sizes.map { name,size -> URL in let url = folder.appendingPathComponent(name); try? Data(count:size).write(to:url); return url }, missing = URL(fileURLWithPath:"/nonexistent/Old notes.pages")
        check("U10",button("Hide Transfers") == nil,"the upload panel stays away until it is needed")
        services.upload(files + [missing]); await pause(2.5); check("U11",button("Hide Transfers") != nil && shows("Transferring"),"adding files opens the panel, beside a paused download"); picture("27-uploading")
        await press("Pause All"); let sent = uploads.jobs.map(\.sent); await pause(0.6); check("U12",UploadSummary(uploads.jobs).paused && uploads.jobs.map(\.sent) == sent && shows("Paused"),"Pause All stops every upload"); picture("28-upload-paused")
        await press("Resume All"); check("U13",!UploadSummary(uploads.jobs).paused,"Resume All starts them again")
        await press("Pause"); check("U14",uploads.jobs.filter { $0.status == .paused }.count == 1 && uploads.unfinished > 1,"one file can pause alone"); await press("Resume")
        let count = uploads.jobs.count; await press("Cancel upload"); check("U15",uploads.jobs.count == count - 1,"one file can be cancelled")
        await show("photo"); check("U16",button("Hide Transfers") == nil && preview.isOpen,"the panel steps aside for a preview"); preview.close(); await pause(0.8); check("U17",button("Hide Transfers") != nil,"and comes back after it")
        await press("Hide Transfers"); check("U18",!uploads.showing && uploads.unfinished > 0 && button("Show Transfers") != nil,"closing keeps uploads going, with a button to bring it back"); await press("Show Transfers")
        check("U19",uploads.showing && button("Hide Transfers") != nil,"Show Transfers brings the panel back")
        _ = await until(40) { uploads.unfinished == 0 }; check("U20",shows("not added") || shows("All done"),"the end result is clear"); picture("29-upload-done")
        await press("Hide Transfers"); check("U21",uploads.jobs.isEmpty && button("Hide Transfers") == nil && button("Show Transfers") == nil,"closing afterwards leaves nothing behind")
    }
    func settings() async {
        // macOS names this menu item itself, so in another language it is opened with Command-comma.
        if menu("Settings…") != nil { await choose("Settings…") } else { await shortcut(43,",",.command) }; _ = await until { NSApp.windows.contains { $0.isVisible && $0 !== window && $0.frame.width > 400 } }
        check("T1",shows("sam@example.com") && shows("Google storage") && shows("2 TB used") && shows("Full access") && shows("Save to") && button("Choose…") != nil,"Settings shows the account, storage, access and save folder")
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
        services.upload([work.appendingPathComponent("samples/Holiday video.mov"),work.appendingPathComponent("samples/Song.mp3")]); await pause(1.5); picture("35-small-upload"); check("Z2",button("Add") != nil && button("Hide Transfers") != nil && toolbarLast("Hide Transfers") && button("Grid View") != nil,"the plus button and panel still fit at the smallest size","add \(button("Add") != nil) hide \(button("Hide Transfers") != nil) last \(toolbarLast("Hide Transfers")) grid \(button("Grid") != nil) items \(pressable.compactMap { o -> String? in guard let f = o.accessibilityFrame?(), f.minY > window.frame.maxY - 70 else { return nil }; return name(o) + "@" + String(Int(f.minX)) + "-" + String(Int(f.maxX)) })")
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
