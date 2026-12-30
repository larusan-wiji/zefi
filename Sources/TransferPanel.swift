import SwiftUI
import AppKit

// Opens beside the files while something is downloading or uploading. The Transfers button in the toolbar opens and closes it. It is not a history: closing it clears what has finished.
struct TransferPanel: View {
    let services: Services
    let visible: Bool
    @ObservedObject private var uploads: UploadManager
    @ObservedObject private var manager: DownloadManager
    @ObservedObject private var browser: BrowserModel
    @ObservedObject private var drive: DriveService
    @LegacyState private var removing: DownloadJob?
    init(services: Services,visible: Bool) { self.services = services; self.visible = visible; uploads = services.uploads; manager = services.manager; browser = services.browser; drive = services.drive }
    var body: some View {
        let up = UploadSummary(uploads.jobs), down = DownloadSummary(browser.place == .downloads ? [] : manager.recentJobs,speeds:manager.speeds)
        let hasDown = !(down.attention + down.waiting + down.saved).isEmpty, both = hasDown && up.count > 0
        ScrollView {
            LazyVStack(alignment:.leading,spacing:8) {
                if hasDown {
                    if both { section("Downloads") }
                    if !down.open.isEmpty { summary([String(localized:"\(bytes(down.received)) of \(bytes(down.total))"),down.speed > 0 ? bytes(Int64(down.speed)) + "/s" : nil,down.seconds.flatMap(timeLeft)],down.open.count + down.saved.count > 1 && down.total > 0 ? Double(down.received)/Double(down.total) : nil,paused:down.paused,"All downloads") }
                    group(nil,down.attention,true); group(String(localized:"Up next"),down.waiting,true); group(String(localized:"Saved"),down.saved,!(down.attention + down.waiting).isEmpty)
                }
                if up.count > 0 {
                    if both { section("Uploads").padding(.top,10) }
                    if !up.open.isEmpty { summary([up.amount,up.seconds.flatMap(timeLeft)],up.count > 1 ? up.progress : nil,paused:up.paused,"All uploads") }
                    group(nil,up.attention,true); group(String(localized:"Up next"),up.waiting,true); group(String(localized:"Added"),up.added,up.added.count < up.count)
                }
            }.padding(.horizontal,12).padding(.top,4).padding(.bottom,12)
        }
        // The status is the panel's title. It sits above the panel, which reaches the top of the window.
        .toolbar {
            if visible {
                if #available(macOS 26,*) {
                    ToolbarItem(placement:.primaryAction) { title(up,down) }.sharedBackgroundVisibility(.hidden)
                    ToolbarSpacer(.flexible,placement:.primaryAction)
                    ToolbarItem(placement:.primaryAction) { control(up,down) }
                } else {
                    ToolbarItemGroup(placement:.primaryAction) { title(up,down); Spacer(); control(up,down) }
                }
            }
        }
        .confirmationDialog("Remove this download?",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing = nil}}),presenting:removing) { job in
            Button("Remove and Delete Partial File",role:.destructive){manager.remove(job.id)}
        } message: { Text("“\($0.file.name)” has not finished. The part already downloaded will be deleted.") }
    }
    private func title(_ up: UploadSummary,_ down: DownloadSummary) -> some View {
        let open = up.open.count + down.open.count, failed = up.failed.count + down.failed.count
        let paused = (up.open.isEmpty || up.paused) && (down.open.isEmpty || down.paused)
        let text = open > 0 ? (paused ? String(localized:"Paused") : up.open.isEmpty ? String(localized:"Downloading \(open) items") : down.open.isEmpty ? String(localized:"Uploading \(open) items") : String(localized:"Transferring \(open) items"))
            : failed == 0 ? String(localized:"All done") : up.failed.isEmpty ? String(localized:"\(failed) items not saved") : down.failed.isEmpty ? String(localized:"\(failed) items not added") : String(localized:"\(failed) items failed")
        return HStack(spacing:6) {
            if open == 0 { Image(systemName:failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(failed == 0 ? .green : .orange).accessibilityHidden(true) }
            Text(text).font(.headline).monospacedDigit().lineLimit(1)
        }.padding(.leading,6)
    }
    // One button for everything. For a single file, its own buttons are enough.
    @ViewBuilder private func control(_ up: UploadSummary,_ down: DownloadSummary) -> some View {
        let open = up.open.count + down.open.count, paused = (up.open.isEmpty || up.paused) && (down.open.isEmpty || down.paused)
        if open > 1 {
            Button {
                if paused { uploads.resumeAll(); manager.resume(Set(down.open.map(\.id))) } else { uploads.pauseAll(); manager.pause(Set(down.open.map(\.id))) }
            } label: { Label(paused ? "Resume All" : "Pause All",systemImage:paused ? "play.fill" : "pause.fill") }
                .help(paused ? "Resume all" : "Pause all").disabled(paused && !drive.connected)
        } else if open == 0, up.failed.count + down.failed.count > 1 {
            Button { uploads.resumeAll(.failed); manager.resume(Set(down.failed.map(\.id))) } label: { Label("Try All Again",systemImage:"arrow.clockwise") }.help("Try all again").disabled(!drive.connected)
        }
    }
    private func section(_ name: LocalizedStringKey) -> some View { Text(name).font(.headline).padding(.leading,2).accessibilityAddTraits(.isHeader) }
    private func summary(_ words: [String?],_ progress: Double?,paused: Bool,_ name: LocalizedStringKey) -> some View {
        VStack(alignment:.leading,spacing:8) {
            if let progress { ProgressView(value:min(1,progress)).tint(paused ? .gray : .accentColor).accessibilityLabel(name) }
            Text(words.compactMap { $0 }.joined(separator:" · ")).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }.padding(.horizontal,2).padding(.bottom,4)
    }
    private func heading(_ name: String) -> some View { Text(name).font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.leading,2).padding(.top,8) }
    // The group is part of the identity, so a row that moves is drawn again.
    @ViewBuilder private func group(_ name: String?,_ jobs: [UploadJob],_ titled: Bool) -> some View {
        if !jobs.isEmpty {
            if let name, titled { heading(name) }
            ForEach(jobs.map { (key:"up\(name ?? "")\($0.id)",job:$0) },id:\.key) { UploadRow(job:$0.job,connected:drive.connected,uploads:uploads) }
        }
    }
    @ViewBuilder private func group(_ name: String?,_ jobs: [DownloadJob],_ titled: Bool) -> some View {
        if !jobs.isEmpty {
            if let name, titled { heading(name) }
            ForEach(jobs.map { (key:"down\(name ?? "")\($0.id)",job:$0) },id:\.key) { entry in
                DownloadRow(job:entry.job,connected:drive.connected,services:services) { if entry.job.received == 0 { manager.remove(entry.job.id) } else { removing = entry.job } }
            }
        }
    }
}
// The card both kinds of row share.
private struct TransferRow<Picture: View,Buttons: View>: View {
    var name: String, tip: String, detail: String
    var failed = false
    // Nil hides the bar.
    var progress: Double?
    var running = false
    @ViewBuilder var picture: Picture
    @ViewBuilder var buttons: Buttons
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                picture.frame(width:36,height:36).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2) {
                    Text(name).lineLimit(1).truncationMode(.middle).help(tip)
                    Text(detail).font(.callout).monospacedDigit().foregroundStyle(failed ? Color.red : .secondary).lineLimit(failed ? 3 : 1).truncationMode(.middle)
                }
                Spacer(minLength:0)
                HStack(spacing:2) { buttons }
            }
            if let progress { ProgressView(value:progress).tint(running ? .accentColor : .gray).padding(.trailing,4) }
        }
        .padding(.leading,10).padding(.trailing,6).padding(.vertical,10)
        .background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:10,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(.primary.opacity(0.1),lineWidth:0.5) }
    }
}
private struct DownloadRow: View {
    let job: DownloadJob
    let connected: Bool
    let services: Services
    let remove: () -> Void
    var body: some View {
        let manager = services.manager, moving = job.status == .downloading
        TransferRow(name:job.destination.lastPathComponent,tip:job.path,detail:detail,failed:job.status == .failed,progress:moving || (job.received > 0 && [.retrying,.paused].contains(job.status)) ? job.progress : nil,running:moving) {
            Thumbnail(file:job.file,local:job.status == .completed ? job.destination : nil,store:services.thumbnails,iconSize:32)
        } buttons: {
            switch job.status {
            case .failed: RowButton(icon:"arrow.clockwise",name:"Try again"){manager.resume(job.id)}.disabled(!connected)
            case .paused: RowButton(icon:"play.fill",name:"Resume"){manager.resume(job.id)}.disabled(!connected)
            case .downloading, .retrying: RowButton(icon:"pause.fill",name:"Pause"){manager.pause(job.id)}
            case .queued: EmptyView()
            case .completed: RowButton(icon:"folder",name:"Show in Finder"){manager.reveal(job)}
            }
            if job.status == .completed { Image(systemName:"checkmark.circle.fill").font(.title3).foregroundStyle(.green).frame(width:28,height:28).accessibilityLabel("Saved") }
            else { RowButton(icon:"xmark",name:job.status == .failed ? "Remove" : "Cancel download",run:remove) }
        }
    }
    private var detail: String {
        // Google does not say how large an exported Doc will be, so it shows what has arrived.
        let percent = job.total == nil ? bytes(job.received) : String(localized:"\(Int(job.progress*100))% of \(bytes(job.total))")
        switch job.status {
        case .queued: return job.sizeOrFormat
        case .retrying: return String(localized:"Trying again soon")
        // The play button already says that it is paused.
        case .paused: return job.error ?? (job.received > 0 ? percent : job.sizeOrFormat)
        case .failed: return job.error ?? String(localized:"The download failed.")
        case .completed: return String(localized:"In \(folderName(job.destination.deletingLastPathComponent().path))")
        case .downloading: return job.received == 0 ? String(localized:"Starting") : percent
        }
    }
}
private struct UploadRow: View {
    let job: UploadJob
    let connected: Bool
    let uploads: UploadManager
    var body: some View {
        TransferRow(name:job.name,tip:job.url.path,detail:detail,failed:job.status == .failed,progress:job.status == .uploading || (job.sent > 0 && [.retrying,.paused].contains(job.status)) ? job.progress : nil,running:job.status == .uploading) {
            LocalThumbnail(url:job.url)
        } buttons: {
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
    private var detail: String {
        let percent = String(localized:"\(Int(job.progress*100))% of \(bytes(job.total))")
        switch job.status {
        case .waiting: return job.isFolder ? String(localized:"Folder") : bytes(job.total)
        case .retrying: return job.sent > 0 ? String(localized:"\(Int(job.progress*100))% · Trying again soon") : String(localized:"Trying again soon")
        // The play button already says that it is paused.
        case .paused: return job.sent > 0 ? percent : job.isFolder ? String(localized:"Folder") : bytes(job.total)
        case .failed: return job.error ?? String(localized:"The upload failed.")
        case .completed: return job.isFolder ? String(localized:"Folder created") : String(localized:"In \(job.folder?.name ?? Place.drive.title)")
        case .uploading: return job.isFolder ? String(localized:"Creating folder") : job.sent > 0 ? percent : String(localized:"Starting")
        }
    }
}

// The one home for transfers in the toolbar, like Safari's downloads button: it shows overall progress and opens or closes the panel.
// It appears only while something is moving, or has finished since the panel was last closed.
struct TransfersButton: View {
    let services: Services
    let open: Bool
    @ObservedObject private var uploads: UploadManager
    @ObservedObject private var manager: DownloadManager
    init(services: Services,open: Bool) { self.services = services; self.open = open; uploads = services.uploads; manager = services.manager }
    var body: some View {
        let up = UploadSummary(uploads.jobs), down = DownloadSummary(services.browser.place == .downloads ? [] : manager.recentJobs)
        let running = !(up.open.isEmpty && down.open.isEmpty), failed = up.failed.count + down.failed.count
        let total = Double(down.total) + Double((up.open + up.added).reduce(0) { $0 + $1.total }), moved = Double(down.received) + up.progress*Double((up.open + up.added).reduce(0) { $0 + $1.total })
        let progress = total > 0 ? min(1,moved/total) : 0, paused = (up.open.isEmpty || up.paused) && (down.open.isEmpty || down.paused)
        let symbol = !running ? (failed > 0 ? "exclamationmark" : "checkmark") : up.open.isEmpty ? "arrow.down" : down.open.isEmpty ? "arrow.up" : "arrow.up.arrow.down"
        Button { if open { uploads.hide(); manager.hide() } else { uploads.show(); manager.show() } } label: {
            Label {
                Text(open ? "Hide Transfers" : "Show Transfers")
            } icon: {
                ZStack {
                    Circle().stroke(.primary.opacity(0.18),lineWidth:2)
                    if running { Circle().trim(from:0,to:max(0.02,progress)).stroke(paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor),style:StrokeStyle(lineWidth:2,lineCap:.round)).rotationEffect(.degrees(-90)) }
                    else { Circle().stroke(failed > 0 ? Color.orange : Color.green,lineWidth:2) }
                    Image(systemName:symbol).font(.system(size:symbol == "arrow.up.arrow.down" ? 7 : 8,weight:.bold)).foregroundStyle(running ? AnyShapeStyle(.primary) : AnyShapeStyle(failed > 0 ? Color.orange : Color.green))
                }.frame(width:17,height:17).animation(.easeOut(duration:0.3),value:progress)
            }.labelStyle(.iconOnly)
        }
        .help(open ? (running ? "Hide transfers. They keep going." : "Hide transfers") : "Show downloads and uploads")
        .accessibilityValue(running ? (paused ? String(localized:"Paused") : String(localized:"\(Int(progress*100)) percent")) : failed > 0 ? String(localized:"\(failed) failed") : String(localized:"All done"))
    }
}
