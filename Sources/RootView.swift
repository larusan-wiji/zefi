import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor final class Services: ObservableObject {
    let drive: DriveService, manager: DownloadManager, uploads: UploadManager, browser: BrowserModel, thumbnails: ThumbnailStore, preview: PreviewModel, moves: MoveManager, drops = DropState()
    init(drive: DriveService,manager: DownloadManager? = nil) {
        self.drive = drive; self.manager = manager ?? DownloadManager(drive:drive)
        uploads = UploadManager(drive:drive); browser = BrowserModel(drive:drive); thumbnails = ThumbnailStore(drive:drive)
        preview = PreviewModel(drive:drive,thumbnails:thumbnails); moves = MoveManager(drive:drive,browser:browser)
        // Marks for files already on this Mac follow the list, the queue, the save folder, and changes made in Finder.
        Publishers.MergeMany(browser.$files.map { _ in }.eraseToAnyPublisher(),self.manager.index.$status.map { _ in }.eraseToAnyPublisher(),self.manager.$directory.map { _ in }.eraseToAnyPublisher(),preview.$items.map { _ in }.eraseToAnyPublisher(),NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification).map { _ in }.eraseToAnyPublisher())
            .debounce(for:.milliseconds(150),scheduler:DispatchQueue.main).sink { [weak self] in self?.lookForCopies() }.store(in:&watching)
        uploads.finished = { [weak self] in self?.refresh($0.folder) }
        uploads.addedFolder = { [weak self] in self?.refresh($0) }
    }
    private var watching: Set<AnyCancellable> = []
    private func lookForCopies() { manager.local.look(for:browser.files + preview.items.map(\.file),in:manager.directory) }
    @Published var sharing: DriveFile?
    @Published var coloring: ColorRequest?
    // Files dropped before Google has allowed uploads wait here for the answer.
    private var dropped: (files: [URL],folder: DriveFile?,account: String)?
    func add(_ kind: Adding) {
        guard drive.connected, browser.canAddHere, !preview.isOpen else { return }
        dropped = nil
        if drive.canAdd && kind != .folder { choose(kind) } else { browser.adding = kind }
    }
    func upload(_ files: [URL]) { upload(files,to:browser.folder) }
    func upload(_ files: [URL],to folder: DriveFile?) {
        guard drive.canAdd else { dropped = (files,folder,drive.email); browser.adding = .files; return }
        uploads.add(files,to:folder)
    }
    func choose(_ kind: Adding) {
        // Another account may have been chosen on Google's page, and the folder belongs to the first one.
        if let waiting = dropped { dropped = nil; if waiting.account == drive.email { upload(waiting.files,to:waiting.folder) }; return }
        let folder = browser.folder, panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = kind == .wholeFolder; panel.canChooseFiles = kind == .files; panel.prompt = String(localized:"Upload"); panel.message = kind == .files ? String(localized:"Choose files to add to “\(browser.title)”") : String(localized:"Choose a folder to add to “\(browser.title)”")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        uploads.add(panel.urls,to:folder)
    }
    // Shows a change made by Zefi, if its folder is on screen.
    func refresh(_ folder: DriveFile?) { if browser.canAddHere, browser.folder?.id == folder?.id { browser.reload() } }
    func download(_ files: [DriveFile]) { Task { await manager.enqueue(files) } }
    func open(_ file: DriveFile) {
        if file.isFolder { browser.open(file); return }
        preview.open(browser.visible.filter { !$0.isFolder }.map { PreviewItem(file:$0) },at:file.id)
    }
    func openInDrive(_ file: DriveFile) {
        guard let link = file.webViewLink, let url = URL(string:link), url.scheme == "https", url.host?.hasSuffix(".google.com") == true else { return }
        NSWorkspace.shared.open(url)
    }
}
// One window: places on the left, one page on the right. A preview replaces the page until closed.
struct RootView: View {
    @ObservedObject var services: Services
    @ObservedObject private var drive: DriveService
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var preview: PreviewModel
    @ObservedObject private var moves: MoveManager
    @LegacyState private var showDetails = true
    @LegacyState private var showingTransfers = false
    @LegacyState private var hiddenTransfers = false
    @LegacyState private var filesWidth: CGFloat = 1000
    @LegacyState private var window: NSWindow?
    // The toolbar needs this much room. Below it, Search gets shorter.
    private static let roomy: CGFloat = 600
    private var compact: Bool { filesWidth < Self.roomy }
    @FocusState private var searching: Bool
    @AppStorage("zefi.view") private var viewMode = "grid"
    init(services: Services) { self.services = services; drive = services.drive; browser = services.browser; preview = services.preview; moves = services.moves }
    private var browsing: Bool { browser.place.showsFiles && drive.connected }
    var body: some View {
        NavigationSplitView {
            Sidebar(services:services).navigationSplitViewColumnWidth(min:190,ideal:210,max:280)
        } detail: {
            ZStack {
                page.frame(maxWidth:.infinity,maxHeight:.infinity).opacity(preview.isOpen ? 0 : 1).allowsHitTesting(!preview.isOpen).accessibilityHidden(preview.isOpen)
                if preview.isOpen { PreviewView(services:services,showDetails:$showDetails) }
            }
            .safeAreaInset(edge:.bottom,spacing:0) { Notices(manager:services.manager,moves:services.moves) }
            .onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) { filesWidth = $0 }
            .background { WindowReader { window = $0 } }
            .navigationTitle(preview.item?.file.name ?? (browsing || !browser.place.showsFiles ? browser.title : "Zefi"))
            .navigationSubtitle(subtitle)
            // The Transfers button is declared last, so it always sits at the far end, after Search.
            .toolbar {
                if preview.isOpen { previewTools }
                else {
                    if browsing { browserTools }
                    if showingTransfers || hiddenTransfers {
                        if #available(macOS 26,*) { ToolbarSpacer(.fixed,placement:.primaryAction) }
                        ToolbarItem(placement:.primaryAction) { TransfersButton(services:services,open:showingTransfers) }
                    }
                }
            }
        }
        .inspector(isPresented:Binding(get:{panelOpen},set:{ if !$0, !preview.isOpen, showingTransfers { services.uploads.hide(); services.manager.hide() } })) {
            TransferPanel(services:services,visible:panelOpen).inspectorColumnWidth(min:260,ideal:290,max:360)
        }
        .background { shortcuts }
        .alert("Google sign-in",isPresented:Binding(get:{drive.error != nil},set:{if !$0 {drive.error = nil}})) {
            Button("OK",role:.cancel){drive.error = nil}
        } message: { Text(drive.error ?? "") }
        .sheet(isPresented:$browser.askingForLink) { LinkSheet(services:services) }
        .sheet(item:$browser.adding) { AddSheet(services:services,kind:$0) }
        .sheet(item:$moves.asking) { MoveSheet(services:services,request:$0) }
        .sheet(item:$services.sharing) { ShareSheet(services:services,file:$0) }
        .sheet(item:$services.coloring) { ColorSheet(services:services,request:$0) }
        .modifier(RepeatQuestion(manager:services.manager))
        .onChange(of:drive.connected,initial:true) { _,connected in
            services.thumbnails.reset()
            if connected { browser.reload(fresh:true) }
            else { services.manager.pauseAll(); services.uploads.stopAll(); services.moves.forget(); browser.signedOut(); preview.close() }
        }
        .onChange(of:drive.email) { old,new in
            // Approving uploads signs in again, and another account may be chosen there.
            guard !old.isEmpty, !new.isEmpty else { return }
            services.uploads.stopAll(); services.moves.forget(); services.thumbnails.reset(); preview.close(); browser.signedOut(); browser.reload(fresh:true)
        }
        // Google's answers about what can be moved depend on the permission, so ask again.
        .onChange(of:drive.canMoveAnything) { _,allowed in if allowed { browser.reload() } }
        .onChange(of:browser.place) { _,_ in preview.close() }
        // Follows only what the window needs, so progress does not redraw the files.
        // The Downloads page already lists every download, so there the panel only shows uploads.
        .onReceive(services.uploads.$showing.combineLatest(services.uploads.$jobs).combineLatest(services.manager.$showing.combineLatest(services.manager.$recent,services.manager.$jobs),browser.$place).map { up,down,place -> [Bool] in
            let uploads = !up.1.isEmpty, open = place == .downloads || down.1.isEmpty ? [] : down.2.filter { down.1.contains($0.id) }
            let shown = (up.0 && uploads) || (down.0 && !open.isEmpty)
            return [shown,!shown && (uploads || open.contains { $0.status != .completed })]
        }.removeDuplicates()) { state in
            if state[0], !showingTransfers, drive.connected, !preview.isOpen { makeRoom(for:290) }
            withAnimation(.easeOut(duration:0.2)) { showingTransfers = state[0]; hiddenTransfers = state[1] }
        }
    }
    private var panelOpen: Bool { showingTransfers && drive.connected && !preview.isOpen }
    // Like Xcode's inspector: before the panel opens in a narrow window, the window grows so the files and toolbar keep their room, as far as the screen allows.
    // Growing first matters: macOS does not lay the toolbar out again after the window widens.
    private func makeRoom(for panel: CGFloat) {
        guard let window, !window.styleMask.contains(.fullScreen), let screen = window.screen?.visibleFrame else { return }
        let missing = Self.roomy + panel - filesWidth
        guard missing > 0 else { return }
        var frame = window.frame
        frame.size.width = min(screen.width,frame.width + missing)
        if frame.maxX > screen.maxX { frame.origin.x = max(screen.minX,screen.maxX - frame.width) }
        window.setFrame(frame,display:true,animate:false)
    }
    private var subtitle: String {
        if preview.isOpen { return preview.items.count > 1 ? String(localized:"\(preview.index + 1) of \(preview.items.count)") : "" }
        guard browsing, !browser.loading, browser.error == nil else { return "" }
        let shown = browser.visible.count, all = browser.files.count
        return shown == all ? String(localized:"\(all) items") : String(localized:"\(shown) of \(all) items")
    }
    @ViewBuilder private var page: some View {
        if browser.place == .downloads { DownloadsView(services:services) }
        else if drive.connected { BrowserView(services:services,list:viewMode == "list").modifier(PageDrop(services:services,browser:browser,drops:services.drops)) }
        else { WelcomeView(drive:drive) }
    }
    private var addButton: some View {
        AddButton { services.add($0) }.help("Add a folder or files to \(browser.title)")
    }
    @ToolbarContentBuilder private var browserTools: some ToolbarContent {
        ToolbarItem(placement:.navigation) {
            if !browser.path.isEmpty { Button { browser.back() } label: { Label("Back",systemImage:"chevron.left") }.keyboardShortcut("[").help("Back to the parent folder") }
        }
        // Only adds to the folder on screen, and is hidden where nothing can be added.
        // The button draws its own shape, so the toolbar's outline around it is hidden.
        // The padding restores the 8 points between the other controls.
        if browser.canAddHere {
            if #available(macOS 26,*) { ToolbarItem(placement:.primaryAction) { addButton.padding(.trailing,3.5) }.sharedBackgroundVisibility(.hidden) }
            else { ToolbarItem(placement:.primaryAction) { addButton } }
        }
        // A link is something shared with you, so it opens from the pages that show such files. File > Open Link works everywhere.
        if browser.path.isEmpty, browser.place == .shared || browser.place == .link {
            ToolbarItem(placement:.primaryAction) { Button { browser.askingForLink = true } label: { Label("Open Link",systemImage:"link").labelStyle(.titleAndIcon).padding(.horizontal,6) }.help("Open a file or folder someone sent you") }
        }
        ToolbarItemGroup(placement:.primaryAction) {
            Menu {
                Picker("Show",selection:$browser.kind) {
                    Text("Everything").tag(FileKind?.none)
                    ForEach(FileKind.allCases) { Text($0.title).tag(FileKind?.some($0)) }
                }.pickerStyle(.inline)
                Picker("Sort by",selection:Binding(get:{browser.order.first ?? BrowserModel.byName},set:{browser.order = [$0]})) {
                    Text("Name").tag(BrowserModel.byName); Text("Newest first").tag(BrowserModel.byDate); Text("Largest first").tag(BrowserModel.bySize)
                }.pickerStyle(.inline)
                Divider()
                Button("Refresh"){browser.reload()}.keyboardShortcut("r")
            } label: { Label("Show and Sort",systemImage:browser.kind == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }.help("Choose which files to show, and their order")
            Picker("View",selection:$viewMode) {
                Label("Grid",systemImage:"square.grid.2x2").tag("grid"); Label("List",systemImage:"list.bullet").tag("list")
            }.pickerStyle(.segmented).help("Grid or list")
            TextField(compact ? "Search" : "Search this folder",text:$browser.query).modifier(ToolbarSearchStyle()).frame(width:compact ? 110 : 162).padding(.horizontal,compact ? 6 : 12).focused($searching)
        }
    }
    @ToolbarContentBuilder private var previewTools: some ToolbarContent {
        ToolbarItem(placement:.navigation) { Button { preview.close() } label: { Label("Close Preview",systemImage:"chevron.left") }.help("Close preview") }
        ToolbarItemGroup(placement:.primaryAction) {
            Button { showDetails.toggle() } label: { Label("Details",systemImage:"info.circle") }.help(showDetails ? "Hide details" : "Show details")
            if let item = preview.item { DownloadButton(services:services,index:services.manager.index,local:services.manager.local,item:item) }
        }
    }
    // Keyboard access for actions that have no menu item. Off while typing in the search field.
    private var shortcuts: some View {
        Group {
            if preview.isOpen {
                Button("Close"){preview.close()}.keyboardShortcut(.cancelAction)
                if preview.item?.file.previewKind != .media { Button("Close"){preview.close()}.keyboardShortcut(.space,modifiers:[]) }
            } else if browsing {
                Button("Find"){searching = true}.keyboardShortcut("f")
                Button("Select All"){browser.selectAll()}.keyboardShortcut("a").disabled(searching)
                Button("Preview"){if let file = browser.selected.first(where:{!$0.isFolder}) {services.open(file)}}.keyboardShortcut(.space,modifiers:[]).disabled(searching || browser.selection.isEmpty)
                Button("Undo Move"){moves.undo()}.keyboardShortcut("z").disabled(searching || moves.last == nil)
                Button("Clear Selection"){browser.selection = []}.keyboardShortcut(.cancelAction).disabled(browser.selection.isEmpty || browser.askingForLink)
            }
        }.opacity(0).frame(width:0,height:0).accessibilityHidden(true)
    }
}
// Asks before downloading something that is already on this Mac.
private struct RepeatQuestion: ViewModifier {
    @ObservedObject var manager: DownloadManager
    func body(content: Content) -> some View {
        let files = manager.repeats?.files ?? [], one = files.count == 1 ? files[0] : nil
        content.alert(one.map { String(localized:"“\($0.file.name)” is already on this Mac") } ?? String(localized:"\(files.count) files are already on this Mac"),isPresented:Binding(get:{manager.repeats != nil},set:{ if !$0 { manager.repeats = nil } })) {
            Button("Skip",role:.cancel){manager.repeats = nil}
            if let one { Button("Show in Finder"){manager.repeats = nil; manager.reveal(one.path)} }
            Button("Download Again"){if let request = manager.repeats {manager.downloadAgain(request)}}
        } message: { Text(one.map { String(localized:"It’s in \(folderName(($0.path as NSString).deletingLastPathComponent)). Downloading it again adds a second copy. The first one stays as it is.") } ?? String(localized:"Downloading them again adds second copies. The first ones stay as they are.")) }
    }
}
struct DownloadButton: View {
    let services: Services
    @ObservedObject var index: QueueIndex
    @ObservedObject var local: LocalFiles
    var item: PreviewItem
    var body: some View {
        switch index.status[item.file.id] {
        case nil where saved != nil, .completed where saved != nil: Button("Show in Finder"){services.manager.reveal(saved!)}
        case .some(let status) where status != .failed: Button(status == .paused ? "Paused" : "Downloading…"){}.disabled(true)
        default: Button("Download"){services.download([item.file])}.disabled(!item.file.downloadable).help(item.file.downloadable ? item.file.downloadHelp : String(localized:"This file can’t be downloaded"))
        }
    }
    private var saved: String? { if case .current(let path) = local.copies[item.file.id] { path } else { nil } }
}
// From macOS 26 the toolbar draws a capsule around the field. Its own border and focus ring would sit inside that.
private struct ToolbarSearchStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26,*) { content.textFieldStyle(.plain).focusEffectDisabled() } else { content.textFieldStyle(.roundedBorder) }
    }
}
private struct ProminentButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26,*) { content.buttonBorderShape(.capsule).buttonStyle(.glassProminent) }
        else { content.buttonBorderShape(.capsule).buttonStyle(.borderedProminent) }
    }
}
private struct AddButton: View {
    let add: (Adding) -> Void
    @LegacyState private var choosing = false
    var body: some View {
        Button { choosing.toggle() } label: { Label("Add",systemImage:"plus").padding(.vertical,2) }.accessibilityHint("Opens a menu")
            .modifier(ProminentButton())
            .popover(isPresented:$choosing,arrowEdge:.bottom) {
                // The menu closes first, so a sheet or file picker can open.
                AddMenu { kind in choosing = false; DispatchQueue.main.async { add(kind) } }
            }
    }
}
// Drawn here because a standard menu does not allow room around its rows. The arrow keys and Return work as in one.
struct AddMenu: View {
    let choose: (Adding) -> Void
    @LegacyState var highlighted: Adding?
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing:2) {
            row(.folder)
            Divider().padding(.horizontal,10).padding(.vertical,4)
            row(.files)
            row(.wholeFolder)
        }
        .padding(8).frame(width:216)
        .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1) }.onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) { if let highlighted { choose(highlighted) }; return .handled }
    }
    private func move(_ step: Int) -> KeyPress.Result {
        let all = Adding.allCases, now = highlighted.flatMap(all.firstIndex) ?? (step > 0 ? -1 : all.count)
        highlighted = all[min(max(now + step,0),all.count - 1)]; return .handled
    }
    private func row(_ kind: Adding) -> some View {
        let on = highlighted == kind
        return Button { choose(kind) } label: {
            HStack(spacing:10) {
                Image(systemName:kind.symbol).font(.system(size:16,weight:.medium)).foregroundStyle(on ? Color.white : .accentColor).frame(width:26)
                Text(kind.title).font(.system(size:14)).foregroundStyle(on ? Color.white : .primary)
                Spacer(minLength:0)
            }
            .padding(.horizontal,10).frame(height:36)
            .background(on ? Color.accentColor : .clear,in:RoundedRectangle(cornerRadius:8,style:.continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { if $0 { highlighted = kind } else if highlighted == kind { highlighted = nil } }
    }
}
private struct Sidebar: View {
    let services: Services
    @ObservedObject private var drive: DriveService
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var index: QueueIndex
    @Environment(\.openSettings) private var openSettings
    init(services: Services) { self.services = services; drive = services.drive; browser = services.browser; index = services.manager.index }
    private var unfinished: Int { index.status.values.filter { $0 != .completed }.count }
    var body: some View {
        List(selection:Binding<Place?>(get:{browser.place},set:{if let place = $0 {browser.place = place}})) {
            Section("Google") {
                Label(Place.drive.title,systemImage:"externaldrive")
                    .modifier(SidebarDrop(services:services,open:{ if browser.place == .drive { browser.go(to:0) } else { browser.place = .drive } },drops:services.drops)).tag(Place.drive)
                Label(Place.shared.title,systemImage:"person.2").tag(Place.shared)
                if let linked = browser.linked { Label(Place.link.title,systemImage:"link").tag(Place.link).help("“\(linked.name)”, opened from a link") }
            }
            Section("Mac") {
                Label(Place.downloads.title,systemImage:"arrow.down.circle").badge(unfinished).tag(Place.downloads)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge:.bottom,spacing:0) {
            // While signed out, the sign-in page offers sign-in; the sidebar only does so beside Downloads.
            if drive.connected { account([drive.name,drive.email].first { !$0.isEmpty } ?? String(localized:"Google account"),"person.crop.circle.fill",drive.photo) { openSettings() }.help(drive.email.isEmpty ? "Account and download settings" : "\(drive.email) – account and download settings") }
            else if !browser.place.showsFiles { account(String(localized:"Sign In"),"person.crop.circle.badge.plus") { browser.place = .drive } }
        }
    }
    private func account(_ title: String,_ icon: String,_ photo: NSImage? = nil,action: @escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:8) {
                if let photo { AccountPhoto(photo:photo,size:30,ring:drive.storage?.isUpgraded == true) }
                else { Image(systemName:icon).font(.title2).foregroundStyle(.secondary) }
                Text(title).lineLimit(1).truncationMode(.tail); Spacer(minLength:0)
            }
        }.buttonStyle(AccountRowStyle())
    }
}
// Highlights and accepts clicks across the whole row, lined up with the rows above.
private struct AccountRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(label:configuration.label,pressed:configuration.isPressed) }
    private struct Row<Content: View>: View {
        let label: Content
        let pressed: Bool
        @LegacyState private var hovering = false
        var body: some View {
            label.padding(.horizontal,8).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .background(.primary.opacity(pressed ? 0.14 : hovering ? 0.08 : 0),in:RoundedRectangle(cornerRadius:8))
                .padding(.horizontal,10).padding(.vertical,8).contentShape(Rectangle())
                .onHover { hovering = $0 }.animation(.easeOut(duration:0.12),value:hovering)
        }
    }
}
struct WelcomeView: View {
    @ObservedObject var drive: DriveService
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        VStack(spacing:14) {
            ZefiMark(size:64).padding(.bottom,6)
            if drive.client == nil {
                Text("Set up Google sign-in").font(.title.weight(.semibold))
                Text("This copy of Zefi needs a Google client before you can sign in.").foregroundStyle(.secondary)
                Button("Open Settings"){openSettings()}.buttonStyle(.borderedProminent).controlSize(.large).padding(.top,6)
            } else if drive.signingIn {
                Text("Finish in your browser").font(.title.weight(.semibold))
                Text("Choose your Google account there, then come back to Zefi.").foregroundStyle(.secondary)
                Button("Cancel Sign-In"){drive.cancelSignIn()}.controlSize(.large).padding(.top,6)
            } else {
                Text("Open your Google Drive").font(.title.weight(.semibold))
                Text("Preview your files, then download the originals. Signing in only lets Zefi read your files.").foregroundStyle(.secondary)
                Button("Sign in with Google"){drive.signIn()}.buttonStyle(.borderedProminent).controlSize(.large).padding(.top,6)
            }
        }.multilineTextAlignment(.center).frame(maxWidth:420).frame(maxWidth:.infinity,maxHeight:.infinity).padding(30)
    }
}
struct ZefiMark: View {
    var size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius:size*0.25).fill(Color(red:0.13,green:0.37,blue:0.94).gradient)
            .overlay(Image(systemName:"bolt.horizontal.fill").font(.system(size:size*0.6,weight:.bold)).foregroundStyle(.white))
            .frame(width:size,height:size).accessibilityHidden(true)
    }
}
private struct Notices: View {
    @ObservedObject var manager: DownloadManager
    @ObservedObject var moves: MoveManager
    var body: some View {
        VStack(spacing:8) {
            if let message = manager.message {
                notice { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange); Text(message).lineLimit(3); Button { manager.message = nil } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss") }
            }
            switch moves.notice {
            case .moving(let text): notice { ProgressView().controlSize(.small); Text(text).lineLimit(1).truncationMode(.middle) }
            case .failed(let text): notice { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange); Text(text).lineLimit(3); Button { moves.notice = nil } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss") }
            case .moved(let text):
                notice { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green); Text(text).lineLimit(1).truncationMode(.middle); if moves.last != nil { Button("Undo"){moves.undo()}.buttonStyle(.link) } }
                    .task(id:text) { try? await Task.sleep(nanoseconds:10_000_000_000); if !Task.isCancelled { moves.notice = nil } }
            case nil: EmptyView()
            }
            if manager.preparing > 0 { notice { ProgressView().controlSize(.small); Text("Finding files to download…") } }
            else if let toast = manager.toast {
                notice { Text(toast) }.task(id:toast) { try? await Task.sleep(nanoseconds:4_000_000_000); if !Task.isCancelled { manager.toast = nil } }
            }
        }.padding(.bottom,manager.message != nil || manager.toast != nil || manager.preparing > 0 || moves.notice != nil ? 14 : 0)
    }
    private func notice<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing:10,content:content).font(.callout).padding(.horizontal,16).padding(.vertical,10)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.quaternary)).frame(maxWidth:560)
    }
}
private struct LinkSheet: View {
    let services: Services
    @LegacyState private var link = ""
    @LegacyState private var opening = false
    @LegacyState private var problem: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Open Link").font(.title3.weight(.semibold))
            TextField("https://drive.google.com/…",text:$link).textFieldStyle(.roundedBorder).controlSize(.large)
            if !services.drive.connected { Text("Sign in to Google Drive first.").font(.callout).foregroundStyle(.secondary) }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer()
                Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction)
                Button(opening ? "Opening…" : "Open"){open()}.keyboardShortcut(.defaultAction).disabled(opening || !services.drive.connected || link.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width:460)
    }
    private func open() {
        opening = true; problem = nil
        Task {
            defer { opening = false }
            do {
                let file = try await services.drive.resolve(link)
                dismiss()
                if file.isFolder { services.preview.close(); services.browser.openLinked(file) }
                else { services.preview.open([PreviewItem(file:file)],at:file.id) }
            } catch { problem = error.localizedDescription }
        }
    }
}
struct AccountPhoto: View {
    var photo: NSImage?
    var size: CGFloat
    // Marks an account with extra Google storage, like the ring Google shows on every paid plan.
    // The photo shrinks to make room, so layouts do not move.
    var ring = false
    private static let blue = Color(.displayP3,red:0.196,green:0.525,blue:1), lavender = Color(.displayP3,red:0.663,green:0.659,blue:1)
    private static let gradient = AngularGradient(stops:[.init(color:blue,location:0),.init(color:lavender,location:0.07),.init(color:lavender,location:0.2),.init(color:blue,location:0.28),.init(color:blue,location:1)],center:.center)
    private var line: CGFloat { max(2,size*0.06) }
    var body: some View {
        Group {
            if let photo { Image(nsImage:photo).resizable().scaledToFill().clipShape(Circle()) }
            else { Image(systemName:"person.crop.circle.fill").resizable().foregroundStyle(.secondary) }
        }
        .padding(ring ? line*2 : 0)
        .overlay {
            if ring { Circle().strokeBorder(Self.gradient,lineWidth:line).rotationEffect(.degrees(-100)) }
        }
        .frame(width:size,height:size).accessibilityHidden(true)
    }
}
struct SettingsView: View {
    @ObservedObject var drive: DriveService
    @ObservedObject var manager: DownloadManager
    @LegacyState private var problem: String?
    @LegacyState private var confirmSignOut = false
    @LegacyState private var freeSpace: Int64?
    @Environment(\.controlActiveState) private var windowState
    private var accountName: String { drive.connected ? [drive.name,drive.email].first { !$0.isEmpty } ?? String(localized:"Google account") : String(localized:"Not signed in") }
    private var accountDetail: String {
        if !drive.connected { return String(localized:"Sign in from the main window.") }
        return drive.name.isEmpty || drive.email.isEmpty ? String(localized:"Connected to Google Drive") : drive.email
    }
    private var storageDetail: String? {
        guard let storage = drive.storage, let used = storage.usedBytes else { return nil }
        let amount = used.formatted(.byteCount(style:.binary))
        return storage.limitBytes.map { String(localized:"\(amount) of \($0.formatted(.byteCount(style:.binary))) used") } ?? String(localized:"\(amount) used")
    }
    private var folderDetail: String {
        let name = folderName(manager.directory)
        return freeSpace.map { String(localized:"\(name) · \($0.formatted(.byteCount(style:.file))) free") } ?? name
    }
    var body: some View {
        Form {
            Section("Account") {
                HStack(spacing:12) {
                    AccountPhoto(photo:drive.photo,size:48,ring:drive.storage?.isUpgraded == true)
                    VStack(alignment:.leading,spacing:2) {
                        Text(accountName).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(accountDetail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer(minLength:12)
                    if drive.connected { Button("Sign Out…"){confirmSignOut = true} }
                }.padding(.vertical,4)
                if let storageDetail { row("internaldrive.fill",String(localized:"Google storage"),storageDetail) { EmptyView() } }
                if drive.connected { row("lock.fill",drive.canMoveAnything ? String(localized:"Full access") : drive.canAdd ? String(localized:"Can add files") : String(localized:"Read-only access"),(drive.canMoveAnything ? String(localized:"Zefi uses this only to add files and to move what you choose.") : drive.canAdd ? String(localized:"Zefi can add files, but can’t change or delete anything it didn’t add.") : String(localized:"Zefi can’t change or delete anything in your Drive.")) + " " + String(localized:"Your sign-in stays in this Mac’s Keychain.")) { EmptyView() } }
                if !drive.hasBundledClient {
                    LabeledContent("Google client") {
                        Text(drive.client == nil ? "Not set up" : "Ready").foregroundStyle(.secondary)
                        Button(drive.client == nil ? "Import JSON…" : "Replace…"){importClient()}.disabled(drive.signingIn || drive.connected || manager.activeCount > 0)
                    }
                    if drive.client == nil {
                        VStack(alignment:.leading,spacing:5) {
                            Text("1. In Google Cloud, create a project and turn on the Google Drive API.")
                            Text("2. Set up the consent screen and add yourself as a test user.")
                            Text("3. Create a Desktop app client, download its JSON file and import it here.")
                            Link("Open Google Cloud",destination:URL(string:"https://console.cloud.google.com/apis/credentials")!)
                        }.font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            Section("Downloads") {
                row("folder.fill",String(localized:"Save to"),folderDetail) { Button("Choose…"){manager.chooseDirectory()} }.help(manager.directory)
            }
        }.formStyle(.grouped).scrollDisabled(true).scrollIndicators(.never).frame(width:520).fixedSize(horizontal:false,vertical:true)
        .onChange(of:windowState,initial:true) { updateFreeSpace() }
        .onChange(of:manager.directory) { updateFreeSpace() }
        .confirmationDialog("Sign out of Google Drive?",isPresented:$confirmSignOut) { Button("Sign Out",role:.destructive){manager.pauseAll();drive.signOut()} } message: { Text("Downloads will pause and keep what they have. Unfinished uploads will stop.") }
    }
    private func row(_ icon: String,_ title: String,_ detail: String,@ViewBuilder control: () -> some View) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon).font(.title3).foregroundStyle(.secondary).frame(width:24).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:12)
            control()
        }.padding(.vertical,2)
    }
    private func updateFreeSpace() {
        // The folder may not exist until the first download, so ask about its closest existing parent.
        var folder = URL(fileURLWithPath:manager.directory)
        while !FileManager.default.fileExists(atPath:folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        let values = try? folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey,.volumeAvailableCapacityKey])
        // External drives can report zero for the first value.
        freeSpace = [values?.volumeAvailableCapacityForImportantUsage,values?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.first { $0 > 0 }
    }
    private func importClient() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.prompt = String(localized:"Import")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try drive.importClient(url); problem = nil } catch { problem = String(localized:"That file isn’t a Google Desktop client: \(error.localizedDescription)") }
    }
}

// Hands over the window a view is in.
struct WindowReader: NSViewRepresentable {
    var found: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView { let view = NSView(); DispatchQueue.main.async { if let window = view.window { found(window) } }; return view }
    func updateNSView(_ view: NSView,context: Context) {}
}
