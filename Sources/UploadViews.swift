import SwiftUI
import AppKit
import QuickLookThumbnailing

// The plus button's sheet: it asks for permission the first time, then names a folder.
struct AddSheet: View {
    let services: Services
    let kind: Adding
    @ObservedObject private var drive: DriveService
    @LegacyState private var name = ""
    @LegacyState private var color: String?
    @LegacyState private var symbol: String?
    @LegacyState private var creating = false
    @LegacyState private var asked = false
    @LegacyState private var problem: String?
    @Environment(\.dismiss) private var dismiss
    init(services: Services,kind: Adding) { self.services = services; self.kind = kind; drive = services.drive }
    var body: some View {
        VStack(alignment:.leading,spacing:14) { if drive.canAdd { folder } else { permission } }
            .padding(22).frame(width:440)
            .onChange(of:drive.signingIn) { _,busy in
                guard asked, !busy else { return }
                if !drive.canAdd { dismiss() }
                else if kind != .folder { dismiss(); services.choose(kind) }
            }
    }
    @ViewBuilder private var permission: some View {
        Text(drive.signingIn ? "Finish in your browser" : "Let Zefi add files?").font(.title3.weight(.semibold))
        Text(drive.signingIn ? "Choose the same Google account there, then come back to Zefi." : "Google will ask you to approve this once. Zefi can then add files and folders, but it still can’t change or delete anything already in your Drive.")
            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        HStack {
            Spacer()
            Button("Cancel"){asked = false; drive.cancelSignIn(); dismiss()}.keyboardShortcut(.cancelAction)
            if !drive.signingIn { Button("Continue"){asked = true; drive.signIn(.add)}.keyboardShortcut(.defaultAction) }
        }
    }
    @ViewBuilder private var folder: some View {
        Text("New Folder").font(.title3.weight(.semibold))
        HStack(spacing:14) {
            FolderIcon(color:color,symbol:symbol).frame(width:56,height:56)
            VStack(alignment:.leading,spacing:6) {
                TextField("Folder name",text:$name).textFieldStyle(.roundedBorder).controlSize(.large)
                Text("In \(services.browser.title)").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        FolderStylePicker(colors:drive.palette,color:$color,symbol:$symbol).padding(.top,4)
        if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
        HStack {
            Spacer()
            Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction)
            Button(creating ? "Creating…" : "Create"){create()}.keyboardShortcut(.defaultAction).disabled(creating || trimmed.isEmpty)
        }
    }
    private var trimmed: String { name.trimmingCharacters(in:.whitespacesAndNewlines) }
    private func create() {
        creating = true; problem = nil
        let parent = services.browser.folder
        Task {
            defer { creating = false }
            do { _ = try await drive.createFolder(trimmed,in:parent,color:color,symbol:symbol); dismiss(); services.refresh(parent) }
            catch { problem = DriveService.explain(error,folder:parent) }
        }
    }
}
// The small buttons at the end of upload and download rows. Big enough to hit easily, with a highlight under the pointer.
struct RowButton: View {
    let icon: String, name: LocalizedStringKey
    let run: () -> Void
    @LegacyState private var hovering = false
    var body: some View {
        Button(action:run) { Image(systemName:icon).font(.system(size:12,weight:.semibold)).frame(width:28,height:28).background(.primary.opacity(hovering ? 0.12 : 0),in:Circle()).contentShape(Circle()) }
            .buttonStyle(.plain).foregroundStyle(hovering ? .primary : .secondary).onHover { hovering = $0 }.help(name).accessibilityLabel(name)
    }
}
// A preview of a file on this Mac, or its icon when macOS has none.
struct LocalThumbnail: View {
    let url: URL
    @LegacyState private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:4)) }
            else { Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().scaledToFit().frame(width:32,height:32) }
        }.task(id:url) {
            let request = QLThumbnailGenerator.Request(fileAt:url,size:CGSize(width:36,height:36),scale:2,representationTypes:.thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for:request).nsImage
        }
    }
}
extension Adding {
    var title: String { switch self { case .folder: String(localized:"New Folder"); case .files: String(localized:"File Upload"); case .wholeFolder: String(localized:"Folder Upload") } }
    var symbol: String {
        switch self {
        case .folder: return "folder.badge.plus"
        case .files: return "arrow.up.doc"
        case .wholeFolder: if #available(macOS 26,*) { return "arrow.up.folder" } else { return "folder" }
        }
    }
}
