import SwiftUI
import AppKit
import QuickLookThumbnailing

// The plus button's sheet: it asks for permission the first time, then names a folder.
struct AddSheet: View {
    let services: Services
    let kind: Adding
    @ObservedObject private var drive: DriveService
    @LegacyState private var name = ""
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
            if !drive.signingIn { Button("Continue"){asked = true; drive.signIn(adding:true)}.keyboardShortcut(.defaultAction) }
        }
    }
    @ViewBuilder private var folder: some View {
        Text("New Folder").font(.title3.weight(.semibold))
        TextField("Folder name",text:$name).textFieldStyle(.roundedBorder).controlSize(.large)
        Text("In \(services.browser.title)").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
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
            do { _ = try await drive.createFolder(trimmed,in:parent); dismiss(); services.refresh(parent) }
            catch { problem = DriveService.explain(error,folder:parent) }
        }
    }
}
// Opens beside the files while something is uploading. It is not a history: closing it clears what has finished.
struct UploadPanel: View {
    let visible: Bool
    @ObservedObject private var uploads: UploadManager
    @ObservedObject private var drive: DriveService
    init(services: Services,visible: Bool) { self.visible = visible; uploads = services.uploads; drive = services.drive }
    var body: some View {
        let all = UploadSummary(uploads.jobs)
        ScrollView {
            LazyVStack(alignment:.leading,spacing:8) {
                if !all.open.isEmpty { summary(all).padding(.bottom,4) }
                group(nil,all.attention); group("Up next",all.waiting)
                group("Added",all.added,heading:all.added.count < all.count)
            }.padding(.horizontal,12).padding(.top,4).padding(.bottom,12)
        }
        // The status is the panel's title. It sits above the panel, which reaches the top of the window.
        .toolbar {
            if visible {
                if #available(macOS 26,*) {
                    ToolbarItem(placement:.primaryAction) { title(all) }.sharedBackgroundVisibility(.hidden)
                    ToolbarSpacer(.flexible,placement:.primaryAction)
                    ToolbarItem(placement:.primaryAction) { control(all) }
                    ToolbarSpacer(.fixed,placement:.primaryAction)
                    ToolbarItem(placement:.primaryAction) { close(all) }
                } else {
                    ToolbarItemGroup(placement:.primaryAction) { title(all); Spacer(); control(all); close(all) }
                }
            }
        }
    }
    private func title(_ all: UploadSummary) -> some View {
        HStack(spacing:6) {
            if all.open.isEmpty { Image(systemName:all.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(all.failed.isEmpty ? .green : .orange).accessibilityHidden(true) }
            Text(all.title).font(.headline).monospacedDigit().lineLimit(1)
        }.padding(.leading,6)
    }
    // One button for everything. For a single file, its own buttons are enough.
    @ViewBuilder private func control(_ all: UploadSummary) -> some View {
        if all.open.count > 1 {
            Button { if all.paused { uploads.resumeAll() } else { uploads.pauseAll() } } label: { Label(all.paused ? "Resume All" : "Pause All",systemImage:all.paused ? "play.fill" : "pause.fill") }
                .help(all.paused ? "Resume all" : "Pause all").disabled(all.paused && !drive.connected)
        } else if all.open.isEmpty, all.failed.count > 1 {
            Button { uploads.resumeAll(.failed) } label: { Label("Try All Again",systemImage:"arrow.clockwise") }.help("Try all again").disabled(!drive.connected)
        }
    }
    private func close(_ all: UploadSummary) -> some View {
        Button { uploads.hide() } label: { Label("Close",systemImage:"xmark") }.help(all.open.isEmpty ? "Close" : "Close. Uploads continue.")
    }
    private func summary(_ all: UploadSummary) -> some View {
        VStack(alignment:.leading,spacing:8) {
            if all.count > 1 { ProgressView(value:all.progress).tint(all.paused ? .gray : .accentColor).accessibilityLabel("All uploads") }
            Text([all.amount,all.seconds.flatMap(timeLeft)].compactMap { $0 }.joined(separator:" · ")).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }.padding(.horizontal,2)
    }
    @ViewBuilder private func group(_ name: String?,_ jobs: [UploadJob],heading: Bool = true) -> some View {
        if !jobs.isEmpty {
            if let name, heading { Text(name).font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.leading,2).padding(.top,8) }
            // The group is part of the identity, so a row that moves is drawn again.
            ForEach(jobs.map { (key:"\(name ?? "")\($0.id)",job:$0) },id:\.key) { UploadRow(job:$0.job,connected:drive.connected,uploads:uploads) }
        }
    }
}
private struct UploadRow: View {
    let job: UploadJob
    let connected: Bool
    let uploads: UploadManager
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                LocalThumbnail(url:job.url).frame(width:36,height:36).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2) {
                    Text(job.name).lineLimit(1).truncationMode(.middle).help(job.url.path)
                    Text(detail).font(.callout).monospacedDigit().foregroundStyle(job.status == .failed ? Color.red : .secondary).lineLimit(job.status == .failed ? 3 : 1).truncationMode(.middle)
                }
                Spacer(minLength:0)
                HStack(spacing:2) {
                    switch job.status {
                    case .failed: RowButton(icon:"arrow.clockwise",name:"Try again"){uploads.resume(job.id)}.disabled(!connected)
                    case .paused: RowButton(icon:"play.fill",name:"Resume"){uploads.resume(job.id)}.disabled(!connected)
                    case .uploading, .retrying: RowButton(icon:"pause.fill",name:"Pause"){uploads.pause(job.id)}
                    case .waiting: EmptyView()
                    case .completed: Image(systemName:"checkmark.circle.fill").font(.title3).foregroundStyle(.green).frame(width:28,height:28).accessibilityLabel("Added")
                    }
                    if job.status != .completed { RowButton(icon:"xmark",name:job.status == .failed ? "Remove" : "Cancel upload"){uploads.remove(job.id)} }
                }
            }
            if job.status == .uploading || (job.sent > 0 && [.retrying,.paused].contains(job.status)) { ProgressView(value:job.progress).tint(job.status == .uploading ? .accentColor : .gray).padding(.trailing,4) }
        }
        .padding(.leading,10).padding(.trailing,6).padding(.vertical,10)
        .background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:10,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(.primary.opacity(0.1),lineWidth:0.5) }
    }
    private var detail: String {
        let percent = "\(Int(job.progress*100))%"
        switch job.status {
        case .waiting: return job.isFolder ? "Folder" : bytes(job.total)
        case .retrying: return job.sent > 0 ? "\(percent) · Trying again soon" : "Trying again soon"
        // The play button already says that it is paused.
        case .paused: return job.sent > 0 ? "\(percent) of \(bytes(job.total))" : job.isFolder ? "Folder" : bytes(job.total)
        case .failed: return job.error ?? "The upload failed."
        case .completed: return job.isFolder ? "Folder created" : "In \(job.folder?.name ?? Place.drive.title)"
        case .uploading: return job.isFolder ? "Creating folder" : job.sent > 0 ? "\(percent) of \(bytes(job.total))" : "Starting"
        }
    }
}
// The small buttons at the end of upload and download rows. Big enough to hit easily, with a highlight under the pointer.
struct RowButton: View {
    let icon: String, name: String
    let run: () -> Void
    @LegacyState private var hovering = false
    var body: some View {
        Button(action:run) { Image(systemName:icon).font(.system(size:12,weight:.semibold)).frame(width:28,height:28).background(.primary.opacity(hovering ? 0.12 : 0),in:Circle()).contentShape(Circle()) }
            .buttonStyle(.plain).foregroundStyle(hovering ? .primary : .secondary).onHover { hovering = $0 }.help(name).accessibilityLabel(name)
    }
}
// A preview of a file on this Mac, or its icon when macOS has none.
private struct LocalThumbnail: View {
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
// Lets people drop files from Finder into the folder on screen.
struct UploadDrop: ViewModifier {
    let services: Services
    @ObservedObject var browser: BrowserModel
    @LegacyState private var targeted = false
    func body(content: Content) -> some View {
        content.dropDestination(for:URL.self) { urls,_ in
            let files = urls.filter(\.isFileURL)
            guard browser.canAddHere, !files.isEmpty else { return false }
            services.upload(files); return true
        } isTargeted: { targeted = $0 }
        .overlay {
            if targeted && browser.canAddHere {
                RoundedRectangle(cornerRadius:12).fill(.regularMaterial.opacity(0.9)).overlay { RoundedRectangle(cornerRadius:12).strokeBorder(Color.accentColor,lineWidth:2) }
                    .overlay { Label("Add to \(browser.title)",systemImage:"arrow.up.doc").font(.title3.weight(.medium)) }
                    .padding(12).allowsHitTesting(false)
            }
        }
    }
}
extension Adding {
    var title: String { switch self { case .folder: "New Folder"; case .files: "File Upload"; case .wholeFolder: "Folder Upload" } }
    var symbol: String {
        switch self {
        case .folder: return "folder.badge.plus"
        case .files: return "arrow.up.doc"
        case .wholeFolder: if #available(macOS 26,*) { return "arrow.up.folder" } else { return "folder" }
        }
    }
}
