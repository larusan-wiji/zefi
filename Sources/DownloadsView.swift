import SwiftUI

func timeLeft(_ seconds: Double) -> String? {
    guard seconds.isFinite, seconds > 0, seconds < 8_640_000 else { return nil }
    let s = Int(seconds.rounded(.up))
    if s >= 3600 { return String(localized:"\(s/3600) hr \(s%3600/60) min left") }
    return s >= 60 ? String(localized:"\(s/60) min left") : String(localized:"\(s) sec left")
}
// A lazy list keeps a stale row when the same ID moves to another group, so each group has its own IDs.
private extension DownloadJob { var listID: String { (status == .completed ? "done-" : status == .failed ? "failed-" : "") + id.uuidString } }
struct DownloadsView: View {
    let services: Services
    @ObservedObject private var manager: DownloadManager
    @ObservedObject private var drive: DriveService
    @LegacyState private var removing: DownloadJob?
    init(services: Services) { self.services = services; manager = services.manager; drive = services.drive }
    var body: some View {
        let failed = manager.jobs.filter { $0.status == .failed }, done = manager.jobs.filter { $0.status == .completed }.reversed() as [DownloadJob]
        let open = manager.jobs.filter { $0.status != .failed && $0.status != .completed }
        if manager.jobs.isEmpty { EmptyState(badge:"arrow.down",title:String(localized:"No downloads yet"),message:String(localized:"Files you download from Drive appear here.")) }
        else {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if !open.isEmpty {
                        header(String(localized:"In progress"),summary(open)) {
                            // For a single file, its own buttons are enough.
                            if open.count == 1 { EmptyView() }
                            else if open.contains(where:{$0.status != .paused}) { Button("Pause All"){manager.pauseAll()} }
                            else { Button("Resume All"){manager.resume(Set(open.map(\.id)))}.disabled(!drive.connected) }
                        }
                        ForEach(open,id:\.listID) { row($0) }
                    }
                    if !failed.isEmpty {
                        header(String(localized:"Failed"),"") { if failed.count > 1 { Button("Try All Again"){manager.resume(Set(failed.map(\.id)))}.disabled(!drive.connected) } }
                        ForEach(failed,id:\.listID) { row($0) }
                    }
                    if !done.isEmpty {
                        header(String(localized:"Completed"),"") { Button("Clear List"){manager.clearCompleted()}.help("Your downloaded files stay on this Mac") }
                        ForEach(done,id:\.listID) { row($0) }
                    }
                }.padding(.horizontal,20).padding(.bottom,20)
            }
            .confirmationDialog("Remove this download?",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing = nil}}),presenting:removing) { job in
                Button("Remove and Delete Partial File",role:.destructive){manager.remove(job.id)}
            } message: { Text("“\($0.file.name)” has not finished. The part already downloaded will be deleted.") }
        }
    }
    private func summary(_ jobs: [DownloadJob]) -> String {
        // With a single transfer its own row already says this.
        guard manager.totalSpeed > 0, jobs.filter({ $0.status == .downloading }).count > 1 else { return "" }
        let left = jobs.filter { $0.status != .paused }.reduce(Int64(0)) { $0 + max(0,($1.total ?? 0) - $1.received) }
        return ["\(bytes(Int64(manager.totalSpeed)))/s",timeLeft(Double(left)/manager.totalSpeed)].compactMap { $0 }.joined(separator:" · ")
    }
    private func header<Action: View>(_ title: String,_ detail: String,@ViewBuilder action: () -> Action) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:10) {
            Text(title).font(.headline); Text(detail).foregroundStyle(.secondary).monospacedDigit(); Spacer(); action()
        }.padding(.top,22).padding(.bottom,8)
    }
    private func preview(_ job: DownloadJob) {
        services.preview.open(manager.jobs.map(item),at:item(job).id)
    }
    private func item(_ job: DownloadJob) -> PreviewItem { PreviewItem(file:job.file,local:job.status == .completed ? job.destination : nil) }
    private func remove(_ job: DownloadJob) { if job.status == .completed || job.received == 0 { manager.remove(job.id) } else { removing = job } }
    // One line says everything about a transfer, so the bar and buttons don't repeat it.
    private func detail(_ job: DownloadJob) -> String {
        // Google does not say how large an exported Doc will be, so it shows what has arrived.
        let amount = job.total == nil ? bytes(job.received) : String(localized:"\(bytes(job.received)) of \(bytes(job.total))")
        switch job.status {
        case .completed: return "\(bytes(job.total)) · \(folderName(job.destination.deletingLastPathComponent().path))"
        case .queued: return String(localized:"Waiting · \(job.received > 0 && job.total != nil ? amount : job.sizeOrFormat)")
        case .paused: return (job.error.map { $0 + " " } ?? "") + String(localized:"Paused · \(amount)")
        case .retrying: return String(localized:"Trying again soon · \(amount)")
        case .failed: return job.error ?? String(localized:"The download failed.")
        case .downloading:
            guard let speed = manager.speeds[job.id], speed > 0 else { return amount }
            return [amount,"\(bytes(Int64(speed)))/s",job.total.flatMap { timeLeft(Double($0-job.received)/speed) }].compactMap { $0 }.joined(separator:" · ")
        }
    }
    private func row(_ job: DownloadJob) -> some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Button { preview(job) } label: {
                    Thumbnail(file:job.file,local:job.status == .completed ? job.destination : nil,store:services.thumbnails,iconSize:32).padding(3).frame(width:64,height:48)
                        .background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Preview").accessibilityLabel("Preview \(job.file.name)")
                VStack(alignment:.leading,spacing:5) {
                    Text(job.destination.lastPathComponent).lineLimit(1).truncationMode(.middle).help(job.path)
                    if [.downloading,.retrying,.paused].contains(job.status), job.progress > 0 { ProgressView(value:job.progress).tint(job.status == .downloading ? .accentColor : .gray) }
                    Text(detail(job)).font(.callout).monospacedDigit().foregroundStyle(job.status == .failed ? Color.red : .secondary).lineLimit(2).help(job.error ?? "")
                }.frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:2) {
                    switch job.status {
                    case .completed: button("folder","Show in Finder"){manager.reveal(job)}
                    case .paused: button("play.fill","Resume"){manager.resume(job.id)}.disabled(!drive.connected)
                    case .failed: button("arrow.clockwise","Try again"){manager.resume(job.id)}.disabled(!drive.connected)
                    default: button("pause.fill","Pause"){manager.pause(job.id)}
                    }
                    button("xmark",job.status == .completed ? "Remove from list" : "Remove download"){remove(job)}
                }
            }.padding(.vertical,10)
            Divider().padding(.leading,78)
        }
    }
    private func button(_ icon: String,_ name: LocalizedStringKey,_ run: @escaping () -> Void) -> some View {
        RowButton(icon:icon,name:name,run:run)
    }
}
