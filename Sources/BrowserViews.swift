import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FileIcon: View {
    var file: DriveFile
    var body: some View {
        if let symbol { Image(systemName:symbol.0).resizable().scaledToFit().foregroundStyle(symbol.1).fontWeight(.light) }
        else { Image(nsImage:NSWorkspace.shared.icon(for:file.isFolder ? .folder : file.type ?? .data)).resizable().scaledToFit() }
    }
    private var symbol: (String,Color)? {
        guard file.isNative else { return nil }
        switch file.kindName {
        case "Google Doc": return ("doc.text",.blue)
        case "Google Sheet": return ("tablecells",.green)
        case "Google Slides": return ("play.rectangle",.orange)
        case "Shortcut": return ("arrowshape.turn.up.right",.secondary)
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
struct QueueMark: View {
    var status: DownloadStatus?
    var body: some View {
        switch status {
        case .completed: Image(systemName:"checkmark.circle.fill").foregroundStyle(.white,.green).help("Downloaded")
        case .failed: Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.white,.red).help("Download failed")
        case .paused: Image(systemName:"pause.circle.fill").foregroundStyle(.white,.gray).help("Download paused")
        case .some: Image(systemName:"arrow.down.circle.fill").foregroundStyle(.white,Color.accentColor).help("Downloading")
        case nil: EmptyView()
        }
    }
}
struct BrowserView: View {
    let services: Services
    var list: Bool
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var index: QueueIndex
    @ObservedObject private var preview: PreviewModel
    init(services: Services,list: Bool) { self.services = services; self.list = list; browser = services.browser; index = services.manager.index; preview = services.preview }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if browser.path.count > 1 { ancestors }
            if browser.loading { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity).accessibilityLabel("Loading files") }
            else if let error = browser.error, browser.files.isEmpty {
                ContentUnavailableView { Label("Couldn’t load this folder",systemImage:"wifi.exclamationmark") } description: { Text(error) } actions: { Button("Try Again"){browser.reload(fresh:true)} }
            }
            else if browser.visible.isEmpty { empty }
            else if list { table }
            else { grid }
        }
        .safeAreaInset(edge:.bottom,spacing:0) { if !browser.selection.isEmpty && !preview.isOpen { SelectionBar(services:services,browser:browser,manager:services.manager) } }
    }
    // Parents only, from the second level: the title names this folder, and Back covers a single step.
    private var ancestors: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:6) {
                Button(browser.place == .link ? browser.linked?.name ?? "" : browser.place.title){browser.go(to:0)}
                ForEach(Array(browser.path.dropLast().enumerated()),id:\.offset) { depth,folder in
                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(folder.name){browser.go(to:depth + 1)}
                }
            }.buttonStyle(.link).font(.callout).padding(.horizontal,20).padding(.top,12).padding(.bottom,4)
        }
    }
    @ViewBuilder private var empty: some View {
        if !browser.query.isEmpty { ContentUnavailableView.search(text:browser.query) }
        else if let kind = browser.kind, !browser.files.isEmpty { ContentUnavailableView { Label("No \(kind.rawValue.lowercased()) here",systemImage:"line.3.horizontal.decrease.circle") } actions: { Button("Show Everything"){browser.kind = nil} } }
        else { ContentUnavailableView(browser.place == .shared && browser.path.isEmpty ? "Nothing has been shared with you" : "This folder is empty",systemImage:"folder") }
    }
    private var grid: some View {
        let folders = browser.visible.filter(\.isFolder), files = browser.visible.filter { !$0.isFolder }
        return ScrollView {
            VStack(alignment:.leading,spacing:20) {
                if !folders.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:190,maximum:320),spacing:12)],spacing:12) { ForEach(folders) { FolderTile(services:services,file:$0,selected:browser.selection.contains($0.id)) } }
                }
                if !files.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:160,maximum:260),spacing:16,alignment:.top)],spacing:18) { ForEach(files) { FileTile(services:services,file:$0,selected:browser.selection.contains($0.id),status:index.status[$0.id]) } }
                }
            }.padding(20).frame(maxWidth:.infinity,minHeight:200,alignment:.topLeading)
            .background { Color.clear.contentShape(Rectangle()).onTapGesture { browser.selection = [] } }
        }
    }
    private var table: some View {
        Table(browser.visible,selection:$browser.selection,sortOrder:$browser.order) {
            TableColumn("Name",sortUsing:BrowserModel.byName) { file in
                HStack(spacing:10) {
                    Thumbnail(file:file,store:services.thumbnails,iconSize:24).frame(width:36,height:28)
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    QueueMark(status:index.status[file.id])
                }
            }.width(min:220,ideal:420)
            TableColumn("Kind") { Text($0.kindName).foregroundStyle(.secondary).lineLimit(1) }.width(min:80,ideal:130)
            TableColumn("Modified",sortUsing:BrowserModel.byDate) { Text($0.modified?.formatted(date:.abbreviated,time:.omitted) ?? "—").foregroundStyle(.secondary) }.width(min:90,ideal:110)
            TableColumn("Size",sortUsing:BrowserModel.bySize) { Text(bytes($0.bytes)).monospacedDigit().foregroundStyle(.secondary) }.width(min:70,ideal:80)
        }
        .contextMenu(forSelectionType:String.self) { ids in FileActions(services:services,files:browser.visible.filter { ids.contains($0.id) }) }
        primaryAction: { ids in if let file = browser.visible.first(where:{ids.contains($0.id)}) { services.open(file) } }
    }
}
private struct FileActions: View {
    let services: Services
    var files: [DriveFile]
    var body: some View {
        if files.count == 1, let file = files.first {
            Button(file.isFolder ? "Open" : "Preview"){services.open(file)}
            Button("Download"){services.download(files)}.disabled(!file.isFolder && !file.downloadable)
            if file.webViewLink != nil { Divider(); Button("Open in Google Drive"){services.openInDrive(file)} }
        } else if !files.isEmpty { Button("Download \(files.count) Items"){services.download(files)} }
    }
}
private struct TileBehaviour: ViewModifier {
    let services: Services
    var file: DriveFile
    var selected: Bool
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            // One recogniser for both: separate single and double taps compete, and drop clicks.
            .onTapGesture {
                let event = NSApp.currentEvent, keys = event?.modifierFlags ?? []
                if let event, event.type == .leftMouseUp, event.clickCount == 2, keys.isDisjoint(with:[.command,.shift]) { services.open(file) }
                else { services.browser.click(file.id,toggle:keys.contains(.command),extend:keys.contains(.shift)) }
            }
            .contextMenu { FileActions(services:services,files:selected ? services.browser.selected : [file]) }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel([file.name,file.kindName,file.bytes == nil ? "" : bytes(file.bytes)].filter { !$0.isEmpty }.joined(separator:", "))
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
private struct FolderTile: View {
    let services: Services
    var file: DriveFile
    var selected: Bool
    @LegacyState private var hovering = false
    var body: some View {
        HStack(spacing:10) {
            FileIcon(file:file).frame(width:28,height:28)
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:0)
        }
        .padding(.horizontal,12).frame(height:48).padding(.trailing,18)
        .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.5)),in:RoundedRectangle(cornerRadius:10))
        .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(Color.accentColor,lineWidth:selected ? 2 : 0) }
        .modifier(TileBehaviour(services:services,file:file,selected:selected))
        .overlay(alignment:.trailing) { if hovering || selected { SelectMark(services:services,id:file.id,selected:selected).padding(.trailing,10) } }
        .onHover { hovering = $0 }
    }
}
private struct FileTile: View {
    let services: Services
    var file: DriveFile
    var selected: Bool
    var status: DownloadStatus?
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
                    if file.kind == .video { Label(file.duration ?? "Video",systemImage:"play.fill").font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white).padding(.horizontal,6).padding(.vertical,3).background(.black.opacity(0.65),in:Capsule()).padding(8) }
                }
            VStack(alignment:.leading,spacing:2) {
                Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                HStack(spacing:4) { Text(caption).foregroundStyle(.secondary).lineLimit(1); QueueMark(status:status) }.font(.callout)
            }.padding(.horizontal,2)
        }
        .modifier(TileBehaviour(services:services,file:file,selected:selected))
        .overlay(alignment:.topLeading) { if hovering || selected { SelectMark(services:services,id:file.id,selected:selected).padding(8) } }
        .overlay(alignment:.topTrailing) {
            if hovering {
                HStack(spacing:6) {
                    action("eye","Preview"){services.open(file)}
                    if file.downloadable, status == nil || status == .failed { action("arrow.down","Download"){services.download([file])} }
                }.padding(8)
            }
        }
        .onHover { hovering = $0 }
    }
    private func action(_ icon: String,_ name: String,_ run: @escaping () -> Void) -> some View {
        Button(action:run) { Image(systemName:icon).font(.system(size:12,weight:.semibold)).frame(width:28,height:28).background(.regularMaterial,in:Circle()) }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}
// Appears only with a selection: what is chosen, where it goes, and the one action.
private struct SelectionBar: View {
    let services: Services
    @ObservedObject var browser: BrowserModel
    @ObservedObject var manager: DownloadManager
    var body: some View {
        let chosen = browser.selected, folders = chosen.filter(\.isFolder).count, size = chosen.compactMap(\.bytes).reduce(0,+), usable = chosen.filter { $0.isFolder || $0.downloadable }
        HStack(spacing:14) {
            Button { browser.selection = [] } label: { Image(systemName:"xmark") }.buttonStyle(.borderless).help("Clear selection").accessibilityLabel("Clear selection")
            Text("\(chosen.count) selected").fontWeight(.medium) + Text(size > 0 ? "  \(bytes(size))" + (folders > 0 ? " plus \(folders) folder\(folders == 1 ? "" : "s")" : "") : "").foregroundStyle(.secondary)
            Spacer()
            Button { manager.chooseDirectory() } label: { Label("Save to \(folderName(manager.directory))",systemImage:"folder").lineLimit(1) }.buttonStyle(.borderless).help("Saving to \(manager.directory). Click to change.")
            Button("Download"){services.download(usable); browser.selection = []}.buttonStyle(.borderedProminent).controlSize(.large).disabled(usable.isEmpty)
        }.padding(.horizontal,20).padding(.vertical,11).background(.bar).overlay(alignment:.top) { Divider() }
    }
}
