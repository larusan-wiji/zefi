import Foundation
import SwiftUI
import CryptoKit
import AppKit

enum DownloadStatus: String, Codable, CaseIterable {
    case queued, downloading, paused, completed, failed, retrying
}
struct DownloadJob: Identifiable, Codable {
    var id = UUID()
    var file: DriveFile
    var path: String
    var status: DownloadStatus = .queued
    var received: Int64 = 0
    var total: Int64? = nil
    var error: String? = nil
    var attempts = 0
    var created = Date()
    var destination: URL { URL(fileURLWithPath: path) }
    var partial: URL { destination.deletingLastPathComponent().appendingPathComponent(".zefi-\(id.uuidString).part") }
    var progress: Double { if status == .completed { return 1 }; guard let total, total > 0 else { return 0 }; return min(1, Double(received)/Double(total)) }
    // Before an exported Doc arrives its size is unknown, so its format is shown instead.
    var sizeOrFormat: String { total.map(bytes) ?? file.export?.name ?? bytes(nil) }
}
func bytes(_ n: Int64?) -> String {
    guard let n else { return "—" }
    return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
func sizeOnDisk(_ url: URL) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
}
func safeName(_ name: String) -> String {
    let clean = name.replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:":",with:"_").replacingOccurrences(of:"\0",with:"")
    if clean == "." || clean == ".." || clean.isEmpty { return String(localized:"Untitled") }
    // macOS allows 255 units and counts accents and Korean syllables as several, so measure names the way it stores them.
    let limit = 180
    func length(_ text: String) -> Int { max(text.utf16.count,text.decomposedStringWithCanonicalMapping.utf16.count) }
    guard length(clean) > limit else { return clean }
    // Shorten the stem, keeping a normal-looking file extension.
    let ext = (clean as NSString).pathExtension
    let suffix = ext.isEmpty || ext.utf16.count > 20 || ext.contains(" ") ? "" : "." + ext
    var stem = String(clean.dropLast(suffix.count).prefix(limit))
    while !stem.isEmpty, length(stem) + length(suffix) > limit { stem.removeLast() }
    return stem.isEmpty ? String(localized:"Untitled") + suffix : stem + suffix
}
// Files go to a Zefi folder in Downloads until someone chooses another place.
let defaultFolder = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first!.appendingPathComponent("Zefi").path
// A plain name for a folder, never a path. The full path belongs in a tooltip.
func folderName(_ path: String) -> String {
    let path = URL(fileURLWithPath:path).standardizedFileURL.path
    return FileManager.default.displayName(atPath:path == defaultFolder ? (path as NSString).deletingLastPathComponent : path)
}
func numbered(_ url: URL,_ n: Int) -> URL {
    let ext = url.pathExtension
    return url.deletingLastPathComponent().appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
}
// macOS volumes normally treat names that differ only in capitals as the same file.
func pathKey(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
func isConnectionError(_ error: Error) -> Bool {
    guard let code = (error as? URLError)?.code else { return false }
    return [.notConnectedToInternet,.networkConnectionLost,.timedOut,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed,.internationalRoamingOff,.callIsActive,.dataNotAllowed].contains(code)
}
struct TransferError: LocalizedError {
    let message: String
    let retry: Bool
    var status: Int = 0
    var reason: String? = nil
    var errorDescription: String? { message }
    init(message: String.LocalizationValue,retry: Bool,status: Int = 0,reason: String? = nil) { self.init(verbatim:String(localized:message),retry:retry,status:status,reason:reason) }
    // For Google's own words, which are not in the language files.
    init(verbatim message: String,retry: Bool,status: Int = 0,reason: String? = nil) { self.message = message; self.retry = retry; self.status = status; self.reason = reason }
}
final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let job: DownloadJob
    let progress: @Sendable (Int64, Int64?, Double) -> Void
    let completion: @Sendable (Result<URL, Error>) -> Void
    private var session: URLSession!
    private var task: URLSessionDataTask!
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var expected: Int64?
    private var initial: Int64 = 0
    private var lastBytes: Int64 = 0
    private var lastTime = Date()
    private var smoothedSpeed = 0.0
    private var failure: Error?
    private var responseAccepted = false
    private var errorStatus: Int?
    private var errorBody = Data()
    private let delegateQueue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .utility; return q
    }()
    init(job: DownloadJob, progress: @escaping @Sendable (Int64, Int64?, Double) -> Void, completion: @escaping @Sendable (Result<URL,Error>) -> Void) {
        self.job = job; self.progress = progress; self.completion = completion
        self.expected = job.file.bytes
    }
    func start(url: URL? = nil, token: String, protocolClasses: [AnyClass]? = nil) throws {
        try FileManager.default.createDirectory(at:job.destination.deletingLastPathComponent(),withIntermediateDirectories:true)
        if !FileManager.default.fileExists(atPath: job.partial.path) {
            guard FileManager.default.createFile(atPath:job.partial.path,contents:nil) else { throw ZefiError("Could not start the download file.") }
        }
        initial = sizeOnDisk(job.partial)
        // Google makes an exported copy afresh each time, so it starts again from the beginning.
        if initial > (expected ?? .max) || (initial > 0 && job.file.export != nil) {
            let file = try FileHandle(forWritingTo:job.partial); try file.truncate(atOffset:0); try file.close(); initial = 0
        }
        received = initial; lastBytes = initial; lastTime = Date()
        var request = URLRequest(url:url ?? Self.address(job.file))
        if !token.isEmpty { request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        if let key = job.file.resourceKey { request.setValue("\(job.file.id)/\(key)",forHTTPHeaderField:"X-Goog-Drive-Resource-Keys") }
        if initial > 0 { request.setValue("bytes=\(initial)-",forHTTPHeaderField:"Range") }
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 60; config.timeoutIntervalForResource = 7 * 24 * 3600; config.httpMaximumConnectionsPerHost = 3; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration:config,delegate:self,delegateQueue:delegateQueue)
        task = session.dataTask(with:request); task.resume()
    }
    static func address(_ file: DriveFile) -> URL {
        var components = URLComponents(string:"https://www.googleapis.com/drive/v3/files/\(file.id)" + (file.export == nil ? "" : "/export"))!
        components.queryItems = file.export.map { [URLQueryItem(name:"mimeType",value:$0.mimeType)] } ?? [URLQueryItem(name:"alt",value:"media"),URLQueryItem(name:"supportsAllDrives",value:"true")]
        return components.url!
    }
    func cancel() { task?.cancel() }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { failure = ZefiError("Google sent a reply Zefi can’t read."); completionHandler(.cancel); return }
        let status = http.statusCode
        if status == 416, let expected, initial == expected {
            responseAccepted = true; completionHandler(.cancel); return
        }
        guard status == 200 || status == 206 else {
            // Read the error body first: Drive's reason decides whether to retry.
            errorStatus = status; completionHandler(.allow); return
        }
        do {
            let file = try FileHandle(forWritingTo:job.partial); handle = file
            if status == 206 {
                // Validate the server's returned offset and total before appending anything.
                guard let range = http.value(forHTTPHeaderField:"Content-Range"), range.hasPrefix("bytes "),
                      let first = range.dropFirst(6).split(separator:"-").first.flatMap({ Int64($0) }), first == initial else {
                    throw TransferError(message:"Google sent the wrong part of the file. What was already downloaded is kept.",retry:false)
                }
                if let total = range.split(separator:"/").last.flatMap({ Int64($0) }) {
                    if let expected, expected != total { throw TransferError(message:"The original Drive file changed. Remove and re-add it.",retry:false) }
                    expected = total
                }
                try file.seek(toOffset:UInt64(initial))
            } else {
                if response.expectedContentLength >= 0 {
                    if let expected, expected != response.expectedContentLength { throw TransferError(message:"The original Drive file changed. Remove and re-add it.",retry:false) }
                    expected = response.expectedContentLength
                }
                try file.truncate(atOffset:0); try file.seek(toOffset:0); received = 0; lastBytes = 0
            }
            responseAccepted = true
            progress(received,expected,0)
            completionHandler(.allow)
        } catch { failure = error; completionHandler(.cancel) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if errorStatus != nil {
            errorBody.append(data.prefix(65_536 - errorBody.count))
            if errorBody.count >= 65_536 { dataTask.cancel() }
            return
        }
        guard failure == nil, let handle else { return }
        do {
            try handle.write(contentsOf:data); received += Int64(data.count)
            let now = Date(); let elapsed = now.timeIntervalSince(lastTime)
            if elapsed >= 0.35 {
                let rate = Double(received-lastBytes)/elapsed
                smoothedSpeed = smoothedSpeed == 0 ? rate : smoothedSpeed*0.65+rate*0.35
                progress(received,expected,smoothedSpeed); lastBytes = received; lastTime = now
            }
        } catch { failure = ZefiError("Could not save to the disk: \(error.localizedDescription)"); dataTask.cancel() }
    }
    private func serverFailure(_ status: Int) -> TransferError {
        let result = DriveService.failure(status:status,data:errorBody)
        let message: String.LocalizationValue
        switch status {
        case 401: message = "Google authorization expired."
        case 403 where result.reason == "exportSizeLimitExceeded": message = "Google can only export files up to 10 MB. Open this one in Google Drive and download it there."
        case 403 where !result.retry: message = "Drive denied the download or reached a quota. Check file permissions and try later."
        case 403, 429: message = "Google is temporarily limiting downloads."
        case 404: message = "File not found or no longer shared with you."
        default: message = "Google Drive returned HTTP \(status)."
        }
        return TransferError(message:message,retry:result.retry || status == 401,status:status,reason:result.reason)
    }
    // Never overwrite another file, including one that appeared during the download.
    private func moveIntoPlace() throws -> URL {
        var target = job.destination; var n = 2
        while true {
            do { try FileManager.default.moveItem(at:job.partial,to:target); return target }
            catch let error as CocoaError where error.code == .fileWriteFileExists { target = numbered(job.destination,n); n += 1 }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        do {
            try handle?.synchronize(); try handle?.close(); handle = nil
            if let failure { throw failure }
            if let errorStatus { throw serverFailure(errorStatus) }
            let complete416 = (task.response as? HTTPURLResponse)?.statusCode == 416 && expected != nil && initial == expected
            if let error, !complete416 { throw error }
            guard responseAccepted else { throw ZefiError("Google did not send the file.") }
            if let expected, received != expected { throw TransferError(message:"Incomplete transfer, retrying remaining bytes.",retry:true) }
            if let md5 = job.file.md5Checksum {
                let reader = try FileHandle(forReadingFrom:job.partial); defer { try? reader.close() }
                var hasher = Insecure.MD5()
                while let chunk = try reader.read(upToCount:1024*1024), !chunk.isEmpty { hasher.update(data:chunk) }
                let digest = hasher.finalize().map { String(format:"%02x",$0) }.joined()
                guard digest.lowercased() == md5.lowercased() else {
                    throw TransferError(message:"Checksum mismatch. Remove and re-add this file to download a fresh copy.",retry:false)
                }
            }
            // Atomic rename on the same volume.
            let saved = try moveIntoPlace()
            progress(received,expected ?? received,0); completion(.success(saved))
        } catch { progress(sizeOnDisk(job.partial),expected,0); completion(.failure(error)) }
    }
}
// What the side panel says about the downloads in it. Matches UploadSummary.
struct DownloadSummary {
    let active, waiting, failed, saved: [DownloadJob]
    // Running and failed downloads in the order they were added. These stay on top.
    let attention: [DownloadJob]
    let speed: Double
    init(_ jobs: [DownloadJob],speeds: [UUID:Double] = [:]) {
        waiting = jobs.filter { $0.status == .queued }
        failed = jobs.filter { $0.status == .failed }
        saved = jobs.filter { $0.status == .completed }.reversed()
        attention = jobs.filter { $0.status != .queued && $0.status != .completed }
        active = attention.filter { $0.status != .failed }
        speed = active.reduce(0) { $0 + (speeds[$1.id] ?? 0) }
    }
    var open: [DownloadJob] { active + waiting }
    var paused: Bool { !open.isEmpty && open.allSatisfy { $0.status == .paused } }
    var total: Int64 { (open + saved).reduce(0) { $0 + ($1.total ?? 0) } }
    var received: Int64 { (open + saved).reduce(0) { $0 + min($1.received,$1.total ?? $1.received) } }
    var seconds: Double? { speed > 0 ? Double(open.filter { $0.status != .paused }.reduce(0) { $0 + max(0,($1.total ?? 0) - $1.received) })/speed : nil }
}
// Status by Drive file ID. Changes only with status, so file lists do not redraw on every progress tick.
@MainActor final class QueueIndex: ObservableObject {
    @Published private(set) var status: [String:DownloadStatus] = [:]
    func update(_ jobs: [DownloadJob]) {
        let latest = Dictionary(jobs.map { ($0.file.id,$0.status) },uniquingKeysWith:{ _,new in new })
        if latest != status { status = latest }
    }
}
@MainActor final class DownloadManager: ObservableObject {
    @Published var jobs: [DownloadJob] = [] { didSet { index.update(jobs) } }
    @Published var speeds: [UUID:Double] = [:]
    @Published var directory: String
    // Files downloaded at once.
    var limit = 3
    // Problems stay until dismissed; toasts confirm an action and fade.
    @Published var message: String?
    @Published var toast: String?
    // The panel beside the files. It opens for new downloads, and closing it forgets the finished ones there.
    // The Downloads page keeps everything.
    @Published private(set) var showing = false
    @Published private(set) var recent: Set<UUID> = []
    var recentJobs: [DownloadJob] { recent.isEmpty ? [] : jobs.filter { recent.contains($0.id) } }
    func show() { showing = true }
    func hide() { showing = false; recent = Set(recentJobs.filter { $0.status != .completed && $0.status != .failed }.map(\.id)) }
    private func present(_ new: [DownloadJob]) { guard !new.isEmpty else { return }; recent.formUnion(new.map(\.id)); showing = true }
    // How many requests are still listing folders.
    @Published private(set) var preparing = 0
    let index = QueueIndex()
    let local: LocalFiles
    // Files that are already on this Mac, waiting for a yes to download them again.
    @Published var repeats: RepeatRequest?
    let drive: DriveService
    private var transfers: [UUID:Transfer] = [:]
    private var active: Set<UUID> = []
    private var pauseRequested: Set<UUID> = []
    private var removeRequested: Set<UUID> = []
    private let storeURL: URL
    private var lastSaved = Date.distantPast
    private var canSave = true
    private var retryTasks: [UUID:Task<Void,Never>] = [:]
    private var connectionRetries: [UUID:Int] = [:]
    private var furthest: [UUID:Int64] = [:]
    private var reserved: Set<String> = []
    private var reservedFolders: Set<String> = []
    private let maxAttempts = 5
    private let protocolClasses: [AnyClass]?
    init(drive: DriveService, storeURL: URL? = nil, protocolClasses: [AnyClass]? = nil) {
        self.drive = drive; self.protocolClasses = protocolClasses
        self.directory = UserDefaults.standard.string(forKey:"zefi.destination") ?? defaultFolder
        self.storeURL = storeURL ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("Zefi/queue.json")
        let history = self.storeURL.deletingPathExtension().lastPathComponent == "queue" ? "history.json" : self.storeURL.deletingPathExtension().lastPathComponent + "-history.json"
        let saved = (try? Data(contentsOf:self.storeURL)).flatMap { try? JSONDecoder().decode([DownloadJob].self,from:$0) } ?? []
        local = LocalFiles(storeURL:self.storeURL.deletingLastPathComponent().appendingPathComponent(history),jobs:saved)
        guard FileManager.default.fileExists(atPath:self.storeURL.path) else { return }
        do {
            jobs = try JSONDecoder().decode([DownloadJob].self,from:Data(contentsOf:self.storeURL)).map { j in
                var job = j
                if job.status != .completed {
                    if job.status == .downloading || job.status == .queued || job.status == .retrying { job.status = .paused }
                    job.received = job.file.export == nil ? sizeOnDisk(job.partial) : 0
                }
                return job
            }
        } catch { setAsideUnreadableQueue() }
    }
    // Keep a queue that cannot be read, rather than replacing it at the next save.
    private func setAsideUnreadableQueue() {
        let backup = storeURL.deletingLastPathComponent().appendingPathComponent("queue-unreadable-\(UUID().uuidString.prefix(8)).json")
        do {
            try FileManager.default.moveItem(at:storeURL,to:backup)
            message = String(localized:"Your download queue could not be read. It was kept as \(backup.lastPathComponent) in \(backup.deletingLastPathComponent().path).")
        } catch {
            canSave = false
            message = String(localized:"Your download queue could not be read, so changes will not be saved. Check \(storeURL.path), then reopen Zefi.")
        }
    }
    var totalSpeed: Double { speeds.values.reduce(0,+) }
    var activeCount: Int { active.count }
    func save(force: Bool = true) {
        guard canSave else { return }
        if !force && Date().timeIntervalSince(lastSaved) < 1 { return }
        do { try FileManager.default.createDirectory(at:storeURL.deletingLastPathComponent(),withIntermediateDirectories:true); try JSONEncoder().encode(jobs).write(to:storeURL,options:.atomic); lastSaved = Date() }
        catch { message = String(localized:"The download queue could not be saved: \(error.localizedDescription)") }
    }
    func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.prompt = String(localized:"Choose Folder")
        if panel.runModal() == .OK, let url = panel.url { directory = url.path; UserDefaults.standard.set(directory,forKey:"zefi.destination") }
    }
    func enqueue(_ files: [DriveFile]) async {
        var count = 0, skipped = 0, found = 0
        preparing += 1; defer { preparing -= 1 }
        reserved = Set(jobs.map { pathKey($0.path) })
        reservedFolders = Set(Set(jobs.map { $0.destination.deletingLastPathComponent().path }).map(pathKey))
        do {
            var visited = Set<String>()
            try await add(files,base:URL(fileURLWithPath:directory),visited:&visited,count:&count,skipped:&skipped,found:&found)
            // The panel shows what was added, so this only says what was not.
            toast = skipped > 0 ? String(localized:"\(skipped) items skipped: already downloading, or can’t be downloaded.") : count == 0 && found == 0 ? String(localized:"No downloadable files found.") : nil
        } catch { message = String(localized:"Added \(count) files. \(error.localizedDescription)") }
        schedule()
    }
    // Folders first, as Drive lists them. The files of each folder join the queue together, so large folders stay quick.
    private func add(_ files: [DriveFile],base: URL,visited: inout Set<String>,count: inout Int,skipped: inout Int,found: inout Int) async throws {
        for file in files where file.isFolder {
            guard visited.insert(file.id).inserted else { skipped += 1; continue }
            let children = try await drive.list(folder:file,patient:true)
            try await add(children,base:folderDestination(base:base,name:safeName(file.name)),visited:&visited,count:&count,skipped:&skipped,found:&found)
        }
        var waiting = Set(jobs.filter { $0.status != .completed }.map(\.file.id)), new: [DownloadJob] = [], here: [(DriveFile,URL,String)] = []
        for file in files where !file.isFolder {
            guard file.downloadable, waiting.insert(file.id).inserted else { skipped += 1; continue }
            if case .current(let path) = local.copy(of:file,in:base.path) { here.append((file,base,path)); continue }
            let dest = uniqueDestination(base:base,name:file.saveName)
            new.append(DownloadJob(file:file,path:dest.path,total:file.bytes)); reserved.insert(pathKey(dest.path))
        }
        if !new.isEmpty { jobs += new; count += new.count; present(new) }
        if !here.isEmpty { found += here.count; repeats = RepeatRequest(files:(repeats?.files ?? []) + here) }
    }
    // Saves second copies beside the first ones, which stay as they are.
    func downloadAgain(_ request: RepeatRequest) {
        repeats = nil
        reserved = Set(jobs.map { pathKey($0.path) }); reservedFolders = []
        var waiting = Set(jobs.filter { $0.status != .completed }.map(\.file.id)), new: [DownloadJob] = []
        for (file,base,_) in request.files where waiting.insert(file.id).inserted {
            let dest = uniqueDestination(base:base,name:file.saveName); reserved.insert(pathKey(dest.path))
            new.append(DownloadJob(file:file,path:dest.path,total:file.bytes))
        }
        jobs += new; present(new); schedule()
    }
    // An existing folder is shared, but a file with the same name is not.
    private func folderDestination(base: URL,name: String) -> URL {
        let original = base.appendingPathComponent(name,isDirectory:true)
        var path = original; var n = 2
        func taken() -> Bool {
            var isFolder: ObjCBool = false
            return reserved.contains(pathKey(path.path)) || (FileManager.default.fileExists(atPath:path.path,isDirectory:&isFolder) && !isFolder.boolValue)
        }
        while taken() { path = numbered(original,n); n += 1 }
        reservedFolders.insert(pathKey(path.path)); return path
    }
    private func uniqueDestination(base: URL,name: String) -> URL {
        let original = base.appendingPathComponent(name)
        var path = original; var n = 2
        while FileManager.default.fileExists(atPath:path.path) || reserved.contains(pathKey(path.path)) || reservedFolders.contains(pathKey(path.path)) { path = numbered(original,n); n += 1 }
        return path
    }
    private func forgetRetries(_ id: UUID) { retryTasks[id]?.cancel(); retryTasks[id] = nil; connectionRetries[id] = nil; furthest[id] = nil }
    func pause(_ id: UUID) { pause([id]) }
    func resume(_ id: UUID) { resume([id]) }
    func pauseAll() { pause(Set(jobs.filter { [.queued,.retrying,.downloading].contains($0.status) }.map(\.id))) }
    func resumeAll() { resume(Set(jobs.filter { [.paused,.failed].contains($0.status) }.map(\.id))) }
    // Many jobs change as one, so the queue is saved and drawn once.
    func pause(_ ids: Set<UUID>) {
        var changed = jobs
        for i in changed.indices where ids.contains(changed[i].id) && changed[i].status != .completed {
            let id = changed[i].id
            forgetRetries(id)
            if active.contains(id) { pauseRequested.insert(id); transfers[id]?.cancel() }
            changed[i].status = .paused; changed[i].error = nil
            if speeds[id] != nil { speeds[id] = nil }
        }
        jobs = changed; schedule()
    }
    func resume(_ ids: Set<UUID>) {
        // Signed out, nothing could start them again.
        guard drive.connected else { return }
        var changed = jobs
        for i in changed.indices where ids.contains(changed[i].id) && !active.contains(changed[i].id) && changed[i].status != .completed {
            forgetRetries(changed[i].id)
            changed[i].status = .queued; changed[i].attempts = 0; changed[i].error = nil
        }
        jobs = changed; schedule()
    }
    func remove(_ id: UUID) {
        guard let job = jobs.first(where:{$0.id==id}) else { return }
        // Stop a running transfer first, then remove it once its file is closed.
        if active.contains(id) { removeRequested.insert(id); pause(id); return }
        if job.status != .completed { try? FileManager.default.removeItem(at:job.partial) }
        forgetRetries(id)
        jobs.removeAll {$0.id==id}; save()
    }
    func clearCompleted() { jobs.removeAll {$0.status == .completed}; save() }
    func reveal(_ job: DownloadJob) { reveal(job.path) }
    func reveal(_ path: String) {
        let url = URL(fileURLWithPath:path)
        guard FileManager.default.fileExists(atPath:path) else { message = String(localized:"“\(url.lastPathComponent)” was moved or deleted. Select it in Drive to download it again."); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    // Starts waiting downloads and saves the queue.
    func schedule() {
        defer { save() }
        guard drive.connected else { return }
        while active.count < limit, let job = jobs.first(where:{$0.status == .queued && !active.contains($0.id)}) {
            let id = job.id
            active.insert(id); update(id) { $0.status = .downloading; $0.error = nil }
            furthest[id] = max(furthest[id] ?? 0,sizeOnDisk(job.partial))
            Task { [self] in
                do {
                    let token = try await drive.accessToken()
                    guard !pauseRequested.contains(id) else { finish(id,.failure(URLError(.cancelled))); return }
                    // Protect resumed files against a changed Drive revision.
                    if sizeOnDisk(job.partial) > 0, job.file.export == nil {
                        let data = try await drive.request(path:"files/" + job.file.id,query:[.init(name:"fields",value:DriveService.fileFields),.init(name:"supportsAllDrives",value:"true")],key:job.file.resourceKey,id:job.file.id)
                        let current = try JSONDecoder().decode(DriveFile.self,from:data)
                        if current.md5Checksum != job.file.md5Checksum || current.modifiedTime != job.file.modifiedTime || current.size != job.file.size { throw ZefiError("The source file changed. Remove this item and re-add it.") }
                    }
                    guard !pauseRequested.contains(id) else { finish(id,.failure(URLError(.cancelled))); return }
                    let transfer = Transfer(job:job,progress:{ [weak self] received,total,speed in
                        Task { @MainActor in
                            guard let self, self.active.contains(id) else { return }
                            self.update(id){ $0.received = received; $0.total = total ?? $0.total }
                            if !self.pauseRequested.contains(id) { self.speeds[id] = speed }
                            self.save(force:false)
                        }
                    },completion:{ [weak self] result in Task { @MainActor in self?.finish(id,result) } })
                    transfers[id] = transfer
                    try transfer.start(token:token,protocolClasses:protocolClasses)
                } catch { finish(id,.failure(error)) }
            }
        }
    }
    private func update(_ id: UUID, _ f: (inout DownloadJob)->Void) { if let i = jobs.firstIndex(where:{$0.id==id}) { f(&jobs[i]) } }
    private func finish(_ id: UUID,_ result: Result<URL,Error>) {
        active.remove(id); transfers[id] = nil; speeds[id] = nil
        let paused = pauseRequested.remove(id) != nil
        guard let job = jobs.first(where:{$0.id==id}) else { forgetRetries(id); schedule(); return }
        switch result {
        case .success(let saved):
            forgetRetries(id)
            update(id){ $0.path = saved.path; $0.status = .completed; $0.received = sizeOnDisk(saved); $0.total = $0.received; $0.error = nil }
            if let done = jobs.first(where:{$0.id==id}) { local.remember(done) }
        case .failure(let error):
            let size = sizeOnDisk(job.partial)
            if paused { update(id){ $0.status = .paused; $0.received = size } }
            else if !drive.connected {
                forgetRetries(id)
                update(id){ $0.status = .paused; $0.received = size; $0.error = error.localizedDescription }
            }
            else { retryOrFail(job,error,size) }
        }
        if removeRequested.remove(id) != nil { remove(id) }
        schedule()
    }
    private func retryOrFail(_ job: DownloadJob,_ error: Error,_ size: Int64) {
        let id = job.id
        let transferError = error as? TransferError, urlError = error as? URLError
        // New bytes on disk mean the download is working, so start counting again.
        let advanced = size > (furthest[id] ?? 0)
        if advanced { furthest[id] = size; connectionRetries[id] = nil }
        let attempts = advanced ? 0 : job.attempts
        // A dropped connection is retried until it returns; other temporary errors are limited.
        let offline = isConnectionError(error)
        let retry = transferError?.retry ?? (urlError != nil && urlError?.code != .cancelled)
        guard offline || (retry && attempts < maxAttempts) else {
            forgetRetries(id)
            update(id){ $0.status = .failed; $0.error = error.localizedDescription; $0.received = size }
            return
        }
        let tries = offline ? connectionRetries[id] ?? 0 : attempts
        if offline { connectionRetries[id] = tries + 1 }
        update(id){ $0.status = .retrying; $0.attempts = offline ? attempts : attempts + 1; $0.error = error.localizedDescription; $0.received = size }
        retryTasks[id]?.cancel()
        retryTasks[id] = Task {
            if transferError?.status == 401 { _ = try? await drive.accessToken(force:true) }
            do { try await Task.sleep(nanoseconds:UInt64(drive.retryDelay(tries)*1_000_000_000)) } catch { return }
            guard !Task.isCancelled, jobs.first(where:{$0.id==id})?.status == .retrying else { return }
            retryTasks[id] = nil
            guard drive.connected else { update(id){ $0.status = .paused }; save(); return }
            update(id){ $0.status = .queued }; schedule()
        }
    }
}
