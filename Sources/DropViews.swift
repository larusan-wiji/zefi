import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Files dragged inside Zefi. The type only marks the drag; MoveManager knows which files they are.
extension UTType { static let driveItems = UTType(exportedAs:"com.zefi.drive-items") }
// The folder under the pointer, and what dropping there would do.
@MainActor final class DropState: ObservableObject {
    struct Hover: Equatable { let folder: String, text: String, allowed: Bool; var move = false }
    @Published private(set) var hover: Hover?
    private var opening: Task<Void,Never>?
    func enter(_ hover: Hover?,open: (() -> Void)?) {
        opening?.cancel(); self.hover = hover
        guard let open else { return }
        // Waiting on a folder opens it, as in Finder.
        opening = Task { try? await Task.sleep(nanoseconds:900_000_000); if !Task.isCancelled { self.hover = nil; open() } }
    }
    // Leaving one folder can be reported after entering the next.
    func exit(_ folder: String) { if hover?.folder == folder || hover == nil { opening?.cancel(); hover = nil } }
    func end() { opening?.cancel(); hover = nil }
}
struct FolderDrop: DropDelegate {
    let services: Services
    // Nil means My Drive.
    var folder: DriveFile?
    // The page behind everything only says something when it can take the files.
    var isPage = false
    var isSidebar = false
    var open: (() -> Void)?
    static let types: [UTType] = [.driveItems,.fileURL]
    private var id: String { (isPage ? "page " : isSidebar ? "sidebar " : "") + (folder?.id ?? "root") }
    private var place: String { folder.map { "“\($0.name)”" } ?? Place.drive.title }
    private var moves: MoveManager { services.moves }
    private func isMove(_ info: DropInfo) -> Bool { info.hasItemsConforming(to:[.driveItems]) }
    private func allowed(_ info: DropInfo) -> Bool {
        if isMove(info) { return moves.accepts(moves.dragging,from:moves.source,into:folder) && (!isPage || services.browser.canMoveFromHere) }
        return isPage ? services.browser.canAddHere : services.browser.allowsAdding(folder)
    }
    private func hover(_ info: DropInfo) -> DropState.Hover? {
        let allowed = allowed(info), files = moves.dragging, what = files.count == 1 ? "“\(files[0].name)”" : String(localized:"\(files.count) items")
        if allowed { return .init(folder:id,text:isMove(info) ? String(localized:"Move \(what) to \(place)") : String(localized:"Upload to \(place)"),allowed:true,move:isMove(info)) }
        // Nothing to say about dropping something where it already is, or on itself.
        if isMove(info), files.isEmpty || moves.source?.id == folder?.id || files.contains(where:{ $0.id == folder?.id }) { return nil }
        if services.browser.allowsAdding(folder), isMove(info) { return isPage ? nil : .init(folder:id,text:String(localized:"You don’t have permission to move \(what)"),allowed:false) }
        return .init(folder:id,text:isPage && folder == nil ? String(localized:"Open a folder to add files") : String(localized:"You can’t add to \(place)"),allowed:false)
    }
    func dropEntered(info: DropInfo) {
        let own = isMove(info) && moves.dragging.contains { $0.id == folder?.id }
        // An earlier result would sit under the new message. Command-Z still undoes it.
        if case .moved = moves.notice { moves.notice = nil }
        services.drops.enter(hover(info),open:own ? nil : open)
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation:allowed(info) ? (isMove(info) ? .move : .copy) : .forbidden) }
    func dropExited(info: DropInfo) { services.drops.exit(id) }
    func performDrop(info: DropInfo) -> Bool {
        services.drops.end()
        guard allowed(info) else { return false }
        if isMove(info) { let files = moves.dragging, source = moves.source; moves.endDrag(); moves.move(files,from:source,to:folder); return true }
        let folder = folder, services = services
        Task { @MainActor in
            var files: [URL] = []
            for provider in info.itemProviders(for:[.fileURL]) { if let url = await provider.fileURL() { files.append(url) } }
            if !files.isEmpty { services.upload(files,to:folder) }
        }
        return true
    }
}
private extension NSItemProvider {
    func fileURL() async -> URL? { await withCheckedContinuation { done in _ = loadObject(ofClass:URL.self) { url,_ in done.resume(returning:url?.isFileURL == true ? url : nil) } } }
}
// For rows in the list view, where macOS draws the highlight.
enum RowDrop: Transferable { case items, file(URL)
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType:.driveItems) { _ in .items }
        ProxyRepresentation(importing:{ (url: URL) in .file(url) })
    }
}
extension Services {
    // Called when a drag begins. A selected file brings the rest of the selection.
    func drag(_ file: DriveFile) -> NSItemProvider {
        drops.end(); moves.startDrag(browser.selection.contains(file.id) ? browser.selected : [file]) { NSEvent.pressedMouseButtons & 1 == 0 }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier:UTType.driveItems.identifier,visibility:.ownProcess) { done in done(Data([1]),nil); return nil }
        return provider
    }
    func drop(_ items: [RowDrop],on folder: DriveFile) {
        let files = items.compactMap { if case .file(let url) = $0, url.isFileURL { url } else { nil } }
        drops.end()
        if files.isEmpty { let files = moves.dragging, source = moves.source; moves.endDrag(); moves.move(files,from:source,to:folder) }
        else if browser.allowsAdding(folder) { upload(files,to:folder) }
    }
}
struct Draggable: ViewModifier {
    let services: Services
    var file: DriveFile
    var enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.onDrag { services.drag(file) } preview: { DragPreview(file:file,count:services.browser.selection.contains(file.id) ? services.browser.selection.count : 1) } }
        else { content }
    }
}
private struct DragPreview: View {
    var file: DriveFile
    var count: Int
    var body: some View {
        HStack(spacing:8) {
            FileIcon(file:file).frame(width:22,height:22)
            Text(count > 1 ? String(localized:"\(count) items") : file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth:200,alignment:.leading).fixedSize(horizontal:true,vertical:false)
        }.font(.callout.weight(.medium)).padding(.horizontal,12).padding(.vertical,9).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:9)).overlay { RoundedRectangle(cornerRadius:9).strokeBorder(.quaternary) }
    }
}
// A name in the path above the files. It takes drops like the folder it leads to.
struct PathDrop: ViewModifier {
    let services: Services
    var folder: DriveFile?
    var open: () -> Void
    @ObservedObject var drops: DropState
    func body(content: Content) -> some View {
        let lit = drops.hover?.folder == (folder?.id ?? "root") && drops.hover?.allowed == true
        content.background(lit ? Color.accentColor.opacity(0.28) : .clear,in:RoundedRectangle(cornerRadius:6))
            .overlay { RoundedRectangle(cornerRadius:6).strokeBorder(Color.accentColor,lineWidth:lit ? 1.5 : 0) }
            .onDrop(of:FolderDrop.types,delegate:FolderDrop(services:services,folder:folder,open:open))
    }
}
// My Drive in the sidebar.
struct SidebarDrop: ViewModifier {
    let services: Services
    var open: () -> Void
    @ObservedObject var drops: DropState
    func body(content: Content) -> some View {
        let lit = drops.hover?.folder == "sidebar root" && drops.hover?.allowed == true
        content.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            .background { if lit { RoundedRectangle(cornerRadius:8).fill(Color.accentColor.opacity(0.28)).overlay { RoundedRectangle(cornerRadius:8).strokeBorder(Color.accentColor,lineWidth:2) }.padding(.horizontal,-8).padding(.vertical,-7) } }
            .onDrop(of:FolderDrop.types,delegate:FolderDrop(services:services,isSidebar:true,open:open))
    }
}
// Everything around the folders takes drops for the folder on screen. The message at the bottom always names the target.
struct PageDrop: ViewModifier {
    let services: Services
    @ObservedObject var browser: BrowserModel
    @ObservedObject var drops: DropState
    private var isEmpty: Bool { !browser.loading && browser.files.isEmpty && browser.error == nil && browser.canAddHere }
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(of:FolderDrop.types,delegate:FolderDrop(services:services,folder:browser.folder,isPage:true))
            .overlay { if let hover = drops.hover, hover.allowed, hover.folder.hasPrefix("page "), !isEmpty { RoundedRectangle(cornerRadius:12).strokeBorder(Color.accentColor,lineWidth:2).padding(6).allowsHitTesting(false) } }
            .overlay(alignment:.bottom) { if let hover = drops.hover, !(isEmpty && hover.folder.hasPrefix("page ")) { DropMessage(hover:hover).padding(.bottom,18).allowsHitTesting(false).transition(.opacity) } }
            .animation(.easeOut(duration:0.12),value:drops.hover)
    }
}
private struct DropMessage: View {
    var hover: DropState.Hover
    var body: some View {
        Label { Text(hover.text).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName:!hover.allowed ? "nosign" : hover.move ? "folder" : "arrow.up") }
            .font(.callout.weight(.semibold)).foregroundStyle(hover.allowed ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).padding(.horizontal,16).padding(.vertical,10)
            .background(hover.allowed ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial),in:Capsule()).overlay { if !hover.allowed { Capsule().strokeBorder(.quaternary) } }
            .shadow(color:.black.opacity(0.2),radius:8,y:3).frame(maxWidth:460)
    }
}
// An empty folder is one large place to drop files, with a button for people who would rather choose them.
struct EmptyFolder: View {
    let services: Services
    @ObservedObject var browser: BrowserModel
    @ObservedObject var drops: DropState
    var body: some View {
        if !browser.canAddHere {
            if browser.folder == nil { EmptyState(badge:"person.2.fill",muted:true,title:String(localized:"Nothing shared yet"),message:String(localized:"Files and folders people share with you will appear here.")) }
            else { EmptyState(badge:"eye.fill",muted:true,title:String(localized:"This folder is empty"),message:String(localized:"You can view this folder, but only its editors can add files.")) }
        } else {
            let hover = drops.hover.flatMap { $0.folder.hasPrefix("page ") && $0.allowed ? $0 : nil }, lit = hover != nil
            EmptyState(badge:lit ? "arrow.down" : "plus",open:lit,title:hover?.text ?? String(localized:"This folder is empty"),message:lit ? String(localized:"Let go to drop") : String(localized:"Drag files or folders here to add them")) {
                // Stays in place while dragging, so nothing jumps.
                Button("Choose Files…"){services.add(.files)}.controlSize(.large).opacity(lit ? 0 : 1)
            }
            .background(lit ? AnyShapeStyle(Color.accentColor.opacity(0.10)) : AnyShapeStyle(.quaternary.opacity(0.25)),in:RoundedRectangle(cornerRadius:16))
            .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(lit ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary),style:StrokeStyle(lineWidth:lit ? 2 : 1.5,dash:lit ? [] : [7,6])) }
            .padding(20).animation(.easeOut(duration:0.15),value:lit)
        }
    }
}
// Asks before the two things a drop alone should not decide: full access to Drive, and showing something to other people.
struct MoveSheet: View {
    let services: Services
    let request: MoveRequest
    @LegacyState private var allowed = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Group {
            if services.moves.needsAccess(request) && !allowed {
                AccessRequest(drive:services.drive,why:String(localized:"Moving files that were already there"),cancel:{dismiss()},allowed:{ if request.shares { allowed = true } else { services.moves.run(request) } })
            } else {
                VStack(alignment:.leading,spacing:14) {
                    Text("Move to a shared folder?").font(.title3.weight(.semibold))
                    Text(request.files.count == 1 ? String(localized:"Everyone who can open \(request.place) will be able to see \(request.what).") : String(localized:"Everyone who can open \(request.place) will be able to see these \(request.files.count) items.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack { Spacer(); Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction); Button("Move"){services.moves.run(request)}.keyboardShortcut(.defaultAction) }
                }
            }
        }.padding(22).frame(width:440)
    }
}
// Zefi's own empty folder: the app icon's blues, a page inside, and a badge that says what you can do.
// When something is dragged over it, the folder opens wider and the page lifts.
struct EmptyArt: View {
    var badge: String
    var open = false
    // Grey where there is nothing to do.
    var muted = false
    private var deep: Color { muted ? Color(white:0.42) : Color(.sRGB,red:0.06,green:0.22,blue:0.78) }
    private var mid: Color { muted ? Color(white:0.55) : Color(.sRGB,red:0.10,green:0.38,blue:0.96) }
    private var light: Color { muted ? Color(white:0.68) : Color(.sRGB,red:0.34,green:0.66,blue:1) }
    var body: some View {
        ZStack(alignment:.bottom) {
            // Back of the folder, with its tab.
            ZStack(alignment:.topLeading) {
                RoundedRectangle(cornerRadius:9,style:.continuous).fill(LinearGradient(colors:[mid,deep],startPoint:.top,endPoint:.bottom)).padding(.top,9)
                UnevenRoundedRectangle(topLeadingRadius:7,bottomLeadingRadius:0,bottomTrailingRadius:0,topTrailingRadius:7,style:.continuous).fill(mid).frame(width:42,height:18)
            }.frame(width:104,height:78)
            // A page inside.
            RoundedRectangle(cornerRadius:5,style:.continuous).fill(.white)
                .overlay(alignment:.topLeading) { VStack(alignment:.leading,spacing:5) { Capsule().frame(width:34,height:4); Capsule().frame(width:46,height:4); Capsule().frame(width:24,height:4) }.foregroundStyle(mid.opacity(0.3)).padding(10) }
                .frame(width:80,height:58).shadow(color:.black.opacity(0.18),radius:2,y:1)
                .rotationEffect(.degrees(open ? -6 : -2)).offset(x:open ? -2 : 0,y:open ? -22 : -10)
            // Front of the folder, leaning forward like an open folder.
            RoundedRectangle(cornerRadius:9,style:.continuous).fill(LinearGradient(colors:[light,mid],startPoint:.top,endPoint:.bottom))
                .overlay(alignment:.top) { Capsule().fill(.white.opacity(0.45)).frame(height:1).padding(.horizontal,8).padding(.top,1) }
                .frame(width:104,height:open ? 40 : 48)
                .transformEffect(CGAffineTransform(a:1,b:0,c:open ? -0.28 : -0.14,d:1,tx:open ? 11 : 6,ty:0))
                .shadow(color:.black.opacity(0.2),radius:3,y:-1)
        }
        .frame(width:104,height:78)
        .overlay(alignment:.bottomTrailing) {
            Image(systemName:badge).font(.system(size:14,weight:.bold)).foregroundStyle(.white).frame(width:32,height:32)
                .background(muted ? AnyShapeStyle(Color.gray) : AnyShapeStyle(Color.accentColor),in:Circle())
                .overlay { Circle().strokeBorder(Color(nsColor:.windowBackgroundColor),lineWidth:3) }.offset(x:14,y:10)
        }
        .shadow(color:deep.opacity(muted ? 0.1 : 0.22),radius:8,y:5)
        .animation(.spring(response:0.3,dampingFraction:0.7),value:open)
        .padding(.trailing,14).padding(.bottom,10).accessibilityHidden(true)
    }
}
// Every empty screen in Zefi has the same picture, spacing and width.
struct EmptyState<Actions: View>: View {
    var badge: String
    var open = false
    var muted = false
    var title: String
    var message: String
    @ViewBuilder var actions: Actions
    // In a short window the picture steps aside, so the page never grows past the window's edges.
    var body: some View {
        ViewThatFits(in:.vertical) { content(art:true); content(art:false) }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func content(art: Bool) -> some View {
        VStack(spacing:0) {
            if art { EmptyArt(badge:badge,open:open,muted:muted).padding(.bottom,16) }
            Text(title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true).padding(.top,6)
            actions.padding(.top,16)
        }.frame(maxWidth:340).padding(.horizontal,24).padding(.vertical,16)
    }
}
extension EmptyState where Actions == EmptyView {
    init(badge: String,open: Bool = false,muted: Bool = false,title: String,message: String) { self.init(badge:badge,open:open,muted:muted,title:title,message:message) { EmptyView() } }
}
