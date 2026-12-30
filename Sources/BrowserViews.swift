import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FileIcon: View {
    var file: DriveFile
    var body: some View {
        if file.isFolder { FolderIcon(color:file.color,symbol:file.symbol) }
        else if let symbol { Image(systemName:symbol.0).resizable().scaledToFit().foregroundStyle(symbol.1).fontWeight(.light) }
        else { Image(nsImage:NSWorkspace.shared.icon(for:file.type ?? .data)).resizable().scaledToFit() }
    }
    private var symbol: (String,Color)? {
        guard file.isNative else { return nil }
        switch file.mimeType {
        case "application/vnd.google-apps.document": return ("doc.text",.blue)
        case "application/vnd.google-apps.spreadsheet": return ("tablecells",.green)
        case "application/vnd.google-apps.presentation": return ("play.rectangle",.orange)
        case "application/vnd.google-apps.shortcut": return ("arrowshape.turn.up.right",.secondary)
        default: return ("doc",.secondary)
        }
    }
}
// Shows the whole image rather than cropping it, and falls back to the file's icon.
struct Thumbnail: View {
    var file: DriveFile
    var local: URL? = nil
    var store: ThumbnailStore
    var iconSize: CGFloat = 52
    @LegacyState private var image: NSImage?
    var body: some View {
        ZStack {
            if let image = image ?? store.cached(file,local:local) { Image(nsImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:4)) }
            else { FileIcon(file:file).frame(width:iconSize,height:iconSize) }
        }
        .task(id:file.id + (file.modifiedTime ?? "") + (local?.path ?? "")) { image = nil; image = await store.image(file,local:local) }
        .accessibilityHidden(true)
    }
}
// Whether a file is on its way to this Mac, or already here.
struct QueueMark: View {
    var status: DownloadStatus?
    var copy: LocalCopy?
    var body: some View {
        switch status {
        case .failed: Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.white,.red).help("Download failed").accessibilityLabel("Download failed")
        case .paused: Image(systemName:"pause.circle.fill").foregroundStyle(.white,.gray).help("Download paused").accessibilityLabel("Download paused")
        case .queued, .downloading, .retrying: Image(systemName:"arrow.down.circle.fill").foregroundStyle(.white,Color.accentColor).help("Downloading").accessibilityLabel("Downloading")
        case .completed, nil:
            switch copy {
            case .current: Image(systemName:"checkmark.circle.fill").foregroundStyle(.white,.green).help("On this Mac").accessibilityLabel("On this Mac")
            case .outdated: Image(systemName:"arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.white,.orange).help("Changed in Drive since you downloaded it").accessibilityLabel("Changed in Drive since you downloaded it")
            case nil: EmptyView()
            }
        }
    }
}
private struct SharedMark: View {
    var file: DriveFile
    var body: some View { if file.shared == true { Image(systemName:"person.2.fill").font(.system(size:10)).foregroundStyle(.secondary).help("Shared with other people").accessibilityHidden(true) } }
}
struct BrowserView: View {
    let services: Services
    var list: Bool
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var index: QueueIndex
    @ObservedObject private var local: LocalFiles
    @ObservedObject private var preview: PreviewModel
    @ObservedObject private var moves: MoveManager
    init(services: Services,list: Bool) { self.services = services; self.list = list; browser = services.browser; index = services.manager.index; local = services.manager.local; preview = services.preview; moves = services.moves }
    private func dragged(_ file: DriveFile) -> Bool { moves.dragging.contains { $0.id == file.id } }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if !browser.path.isEmpty { PathBar(services:services,browser:browser) }
            if browser.loading { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity).accessibilityLabel("Loading files") }
            else if let error = browser.error, browser.files.isEmpty {
                ContentUnavailableView { Label("Couldn’t load this folder",systemImage:"wifi.exclamationmark") } description: { Text(error) } actions: { Button("Try Again"){browser.reload(fresh:true)} }
            }
            else if browser.visible.isEmpty { empty }
            else if list { table }
            else { grid }
        }
        .safeAreaInset(edge:.bottom,spacing:0) { if !browser.selection.isEmpty && !preview.isOpen { SelectionBar(services:services,browser:browser,manager:services.manager,local:local) } }
    }
    @ViewBuilder private var empty: some View {
        if !browser.query.isEmpty { ContentUnavailableView.search(text:browser.query) }
        else if let kind = browser.kind, !browser.files.isEmpty { ContentUnavailableView { Label(kind.nothingHere,systemImage:"line.3.horizontal.decrease.circle") } actions: { Button("Show Everything"){browser.kind = nil} } }
        else { EmptyFolder(services:services,browser:browser,drops:services.drops) }
    }
    private var grid: some View {
        let folders = browser.visible.filter(\.isFolder), files = browser.visible.filter { !$0.isFolder }
        // Folders and files share the same columns, so they line up.
        return ScrollView {
            VStack(alignment:.leading,spacing:20) {
                if !folders.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:168,maximum:260),spacing:16)],spacing:12) { ForEach(folders) { FolderTile(services:services,file:$0,selected:browser.selection.contains($0.id),dragged:dragged($0)) } }
                }
                if !files.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:168,maximum:260),spacing:16,alignment:.top)],spacing:18) { ForEach(files) { FileTile(services:services,file:$0,selected:browser.selection.contains($0.id),dragged:dragged($0),status:index.status[$0.id],copy:local.copies[$0.id]) } }
                }
            }.padding(20).padding(.top,browser.path.isEmpty ? 0 : -8).frame(maxWidth:.infinity,minHeight:200,alignment:.topLeading)
            .background { Color.clear.contentShape(Rectangle()).onTapGesture { browser.selection = [] } }
        }
    }
    private var table: some View {
        Table(of:DriveFile.self,selection:$browser.selection,sortOrder:$browser.order) {
            TableColumn("Name",sortUsing:BrowserModel.byName) { file in
                HStack(spacing:10) {
                    Thumbnail(file:file,store:services.thumbnails,iconSize:24).frame(width:36,height:28)
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    QueueMark(status:index.status[file.id],copy:local.copies[file.id])
                    if browser.place != .shared { SharedMark(file:file) }
                }
            }.width(min:220,ideal:420)
            TableColumn("Kind") { Text($0.kindName).foregroundStyle(.secondary).lineLimit(1) }.width(min:80,ideal:130)
            TableColumn("Modified",sortUsing:BrowserModel.byDate) { Text($0.modified?.formatted(date:.abbreviated,time:.omitted) ?? "—").foregroundStyle(.secondary) }.width(min:90,ideal:110)
            TableColumn("Size",sortUsing:BrowserModel.bySize) { Text(bytes($0.bytes)).monospacedDigit().foregroundStyle(.secondary) }.width(min:70,ideal:80)
        } rows: {
            let movable = browser.canMoveFromHere
            ForEach(browser.visible) { file in
                if file.isFolder && browser.allowsAdding(file) { TableRow(file).itemProvider { movable ? services.drag(file) : nil }.dropDestination(for:RowDrop.self) { services.drop($0,on:file) } }
                else { TableRow(file).itemProvider { movable ? services.drag(file) : nil } }
            }
        }
        .contextMenu(forSelectionType:String.self) { ids in FileActions(services:services,files:browser.visible.filter { ids.contains($0.id) }) }
        primaryAction: { ids in if let file = browser.visible.first(where:{ids.contains($0.id)}) { services.open(file) } }
    }
}
// Where this folder is, from the place in the sidebar down to the folder on screen. Each name opens that folder and takes drops.
private struct PathBar: View {
    let services: Services
    @ObservedObject var browser: BrowserModel
    var body: some View {
        // Long paths keep the start and the last three; the menu holds the rest.
        let folders = browser.path, hidden = folders.count > 4 ? folders.count - 3 : 0
        HStack(spacing:1) {
            let top = PathStep(name:browser.place == .link ? browser.linked?.name ?? "" : browser.place.title,symbol:browser.place == .drive ? "externaldrive" : browser.place == .shared ? "person.2" : "link") { browser.go(to:0) }
            // The Shared list is not a folder, so nothing can be dropped on it.
            if browser.place == .shared { top } else { top.modifier(PathDrop(services:services,folder:browser.place == .link ? browser.linked : nil,open:{browser.go(to:0)},drops:services.drops)) }
            if hidden > 0 {
                arrow
                Menu { ForEach(Array(folders.prefix(hidden).enumerated()),id:\.offset) { depth,folder in Button(folder.name){browser.go(to:depth + 1)} } } label: { Label("More folders",systemImage:"ellipsis").labelStyle(.iconOnly) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary).padding(.horizontal,6).help("More folders")
            }
            ForEach(Array(folders.enumerated()).dropFirst(hidden),id:\.offset) { depth,folder in
                arrow
                if depth == folders.count - 1 { PathName(name:folder.name,color:folder.color).fontWeight(.medium).padding(.horizontal,6).layoutPriority(1).accessibilityElement(children:.ignore).accessibilityLabel("This folder, \(folder.name)") }
                else { PathStep(name:folder.name,color:folder.color) { browser.go(to:depth + 1) }.modifier(PathDrop(services:services,folder:folder,open:{browser.go(to:depth + 1)},drops:services.drops)) }
            }
            Spacer(minLength:0)
        }.font(.callout).frame(height:26).padding(.horizontal,14).padding(.top,6).padding(.bottom,4)
    }
    private var arrow: some View { Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
}
private struct PathName: View {
    var name: String
    var symbol: String?
    var color: String?
    var body: some View {
        HStack(spacing:5) {
            if let symbol { Image(systemName:symbol).font(.system(size:11)) } else { FolderIcon(color:color).frame(width:15,height:15) }
            Text(name).lineLimit(1).truncationMode(.middle)
        }
    }
}
private struct PathStep: View {
    var name: String
    var symbol: String?
    var color: String?
    var open: () -> Void
    @LegacyState private var hovering = false
    var body: some View {
        Button(action:open) {
            PathName(name:name,symbol:symbol,color:color).foregroundStyle(hovering ? .primary : .secondary).padding(.horizontal,6).frame(height:24)
                .background(.quaternary.opacity(hovering ? 0.8 : 0),in:RoundedRectangle(cornerRadius:6)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }.help("Open \(name)").accessibilityLabel(name)
    }
}
private struct FileActions: View {
    let services: Services
    var files: [DriveFile]
    var body: some View {
        if files.count == 1, let file = files.first {
            Button(file.isFolder ? "Open" : "Preview"){services.open(file)}
            Button("Download"){services.download(files)}.disabled(!file.isFolder && !file.downloadable)
            if case .current(let path) = services.manager.local.copies[file.id] { Button("Show in Finder"){services.manager.reveal(path)} }
            Divider()
            Button("Share…"){services.sharing = file}
            moveMenu
            if file.isFolder { Button("Colour & Icon…"){services.coloring = ColorRequest(folders:files)} }
            if file.webViewLink != nil { Divider(); Button("Open in Google Drive"){services.openInDrive(file)} }
        } else if !files.isEmpty { Button("Download \(files.count) Items"){services.download(files)}; Divider(); moveMenu; if files.allSatisfy(\.isFolder) { Button("Colour & Icon…"){services.coloring = ColorRequest(folders:files)} } }
    }
    // The same moves without dragging.
    @ViewBuilder private var moveMenu: some View {
        let source = services.browser.folder, folders = services.browser.nearby.filter { services.moves.accepts(files,from:source,into:$0) }
        if !folders.isEmpty {
            Menu("Move To") { ForEach(folders,id:\.?.id) { folder in Button(folder?.name ?? Place.drive.title){services.moves.move(files,from:source,to:folder)} } }
        }
    }
}
private struct TileBehaviour: ViewModifier {
    let services: Services
    var file: DriveFile
    var selected: Bool
    var dragged: Bool
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            // One recogniser for both: separate single and double taps compete, and drop clicks.
            .onTapGesture {
                let event = NSApp.currentEvent, keys = event?.modifierFlags ?? []
                if let event, event.type == .leftMouseUp, event.clickCount == 2, keys.isDisjoint(with:[.command,.shift]) { services.open(file) }
                else { services.browser.click(file.id,toggle:keys.contains(.command),extend:keys.contains(.shift)) }
            }
            .modifier(Draggable(services:services,file:file,enabled:services.browser.canMoveFromHere))
            .opacity(dragged ? 0.4 : 1)
            .contextMenu { FileActions(services:services,files:selected ? services.browser.selected : [file]) }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel([file.name,file.kindName,file.bytes == nil ? "" : bytes(file.bytes),{ if case .current = services.manager.local.copies[file.id] { String(localized:"on this Mac") } else { "" } }()].filter { !$0.isEmpty }.joined(separator:", "))
            .accessibilityAddTraits(selected ? [.isButton,.isSelected] : .isButton)
            .accessibilityAction { services.open(file) }
            .accessibilityAction(named:selected ? "Deselect" : "Select") { services.browser.click(file.id,toggle:true) }
            .accessibilityAction(named:"Download") { services.download([file]) }
    }
}
private struct SelectMark: View {
    let services: Services
    var id: String
    var selected: Bool
    var body: some View {
        Button { services.browser.click(id,toggle:true) } label: {
            Image(systemName:selected ? "checkmark.circle.fill" : "circle").font(.system(size:18)).foregroundStyle(selected ? Color.white : .secondary,selected ? Color.accentColor : .secondary)
                .background(selected ? AnyShapeStyle(.clear) : AnyShapeStyle(.regularMaterial),in:Circle())
        }.buttonStyle(.plain).help(selected ? "Deselect" : "Select")
    }
}
// Redraws a folder only when the drop highlight reaches or leaves it.
private struct FolderLight<Content: View>: View {
    var id: String
    let drops: DropState
    @ViewBuilder var content: (Bool) -> Content
    @LegacyState private var lit = false
    var body: some View { content(lit).onReceive(drops.$hover.map { $0?.folder == id && $0?.allowed == true }.removeDuplicates()) { lit = $0 } }
}
private struct FolderTile: View {
    let services: Services
    var file: DriveFile
    var selected: Bool
    var dragged: Bool
    @LegacyState private var hovering = false
    var body: some View {
        FolderLight(id:file.id,drops:services.drops) { lit in tile(lit) }
    }
    private func tile(_ lit: Bool) -> some View {
        HStack(spacing:10) {
            FileIcon(file:file).frame(width:28,height:28)
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:0)
        }
        .padding(.leading,12).padding(.trailing,hovering || selected || (file.shared == true && services.browser.place != .shared) ? 34 : 10).frame(height:48)
        .background(lit ? AnyShapeStyle(Color.accentColor.opacity(0.28)) : selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.5)),in:RoundedRectangle(cornerRadius:10))
        .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(Color.accentColor,lineWidth:selected || lit ? 2 : 0) }
        .scaleEffect(lit ? 1.03 : 1).animation(.easeOut(duration:0.12),value:lit)
        .modifier(TileBehaviour(services:services,file:file,selected:selected,dragged:dragged))
        .onDrop(of:FolderDrop.types,delegate:FolderDrop(services:services,folder:file,open:{ if services.browser.files.contains(where:{ $0.id == file.id }) { services.browser.open(file) } }))
        .overlay(alignment:.trailing) { if hovering || selected { SelectMark(services:services,id:file.id,selected:selected).padding(.trailing,10) } else if services.browser.place != .shared { SharedMark(file:file).padding(.trailing,12).allowsHitTesting(false) } }
        .onHover { hovering = $0 }
    }
}
private struct FileTile: View {
    let services: Services
    var file: DriveFile
    var selected: Bool
    var dragged: Bool
    var status: DownloadStatus?
    var copy: LocalCopy?
    @LegacyState private var hovering = false
    private var caption: String {
        let ext = (file.name as NSString).pathExtension.uppercased()
        let kind = file.isNative ? file.kindName : ext.isEmpty || ext.count > 5 ? file.kindName : ext
        return file.bytes == nil ? kind : "\(kind) · \(bytes(file.bytes))"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Thumbnail(file:file,store:services.thumbnails).padding(10).frame(maxWidth:.infinity).frame(height:136)
                .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.5)),in:RoundedRectangle(cornerRadius:10))
                .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(Color.accentColor,lineWidth:selected ? 2 : 0) }
                .overlay(alignment:.bottomLeading) {
                    if file.kind == .video { Label(file.duration ?? String(localized:"Video"),systemImage:"play.fill").font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white).padding(.horizontal,6).padding(.vertical,3).background(.black.opacity(0.65),in:Capsule()).padding(8) }
                }
            VStack(alignment:.leading,spacing:2) {
                Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                HStack(spacing:4) { Text(caption).foregroundStyle(.secondary).lineLimit(1); QueueMark(status:status,copy:copy); if services.browser.place != .shared { SharedMark(file:file) } }.font(.callout)
            }.padding(.horizontal,2)
        }
        .modifier(TileBehaviour(services:services,file:file,selected:selected,dragged:dragged))
        .overlay(alignment:.topLeading) { if hovering || selected { SelectMark(services:services,id:file.id,selected:selected).padding(8) } }
        .overlay(alignment:.topTrailing) {
            if hovering {
                HStack(spacing:6) {
                    action("eye","Preview"){services.open(file)}
                    if case .current(let path) = copy, status == nil || status == .completed { action("folder","Show in Finder"){services.manager.reveal(path)} }
                    else if file.downloadable, status == nil || status == .failed || status == .completed { action("arrow.down","Download"){services.download([file])} }
                }.padding(8)
            }
        }
        .onHover { hovering = $0 }
    }
    private func action(_ icon: String,_ name: LocalizedStringKey,_ run: @escaping () -> Void) -> some View {
        Button(action:run) { Image(systemName:icon).font(.system(size:12,weight:.semibold)).frame(width:28,height:28).background(.regularMaterial,in:Circle()) }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}
// Appears only with a selection: what is chosen, where it goes, and the one action.
private struct SelectionBar: View {
    let services: Services
    @ObservedObject var browser: BrowserModel
    @ObservedObject var manager: DownloadManager
    @ObservedObject var local: LocalFiles
    var body: some View {
        let chosen = browser.selected, folders = chosen.filter(\.isFolder).count, size = chosen.compactMap(\.bytes).reduce(0,+), usable = chosen.filter { $0.isFolder || $0.downloadable }, here = chosen.filter { if case .current = local.copies[$0.id] { true } else { false } }.count
        HStack(spacing:14) {
            Button { browser.selection = [] } label: { Image(systemName:"xmark") }.buttonStyle(.borderless).help("Clear selection").accessibilityLabel("Clear selection")
            let amount = size == 0 ? "" : "  " + (folders > 0 ? String(localized:"\(bytes(size)) plus \(folders) folders") : bytes(size))
            let onMac = here == 0 ? "" : "  " + (here == chosen.count ? String(localized:"already on this Mac") : String(localized:"\(here) already on this Mac"))
            Text("\(chosen.count) selected").fontWeight(.medium) + Text(amount).foregroundStyle(.secondary) + Text(onMac).foregroundStyle(.secondary)
            Spacer()
            if chosen.count == 1 { Button { services.sharing = chosen[0] } label: { Label("Share…",systemImage:"person.badge.plus") }.buttonStyle(.borderless) }
            Button { manager.chooseDirectory() } label: { Label("Save to \(folderName(manager.directory))",systemImage:"folder").lineLimit(1) }.buttonStyle(.borderless).help("Saving to \(manager.directory). Click to change.")
            Button("Download"){services.download(usable); browser.selection = []}.buttonStyle(.borderedProminent).controlSize(.large).disabled(usable.isEmpty)
        }.padding(.horizontal,20).padding(.vertical,11).background(.bar).overlay(alignment:.top) { Divider() }
    }
}
