import Foundation
import CryptoKit
import UniformTypeIdentifiers

// Adds new files and folders to Drive, using the drive.file permission. Nothing here changes existing files.
enum UploadStatus { case waiting, uploading, retrying, paused, completed, failed }
struct UploadJob: Identifiable {
    let id = UUID()
    let url: URL
    // Nil means My Drive. For a file inside an uploaded folder, this is set once that folder exists in Drive.
    var folder: DriveFile?
    var inside: UploadFolder?
    // Set only for an empty folder, which has no file to bring it along.
    var isFolder = false
    var total: Int64
    var sent: Int64 = 0
    var speed = 0.0
    var status: UploadStatus = .waiting
    var error: String?
    var file: DriveFile?
    var name: String { url.lastPathComponent.precomposedStringWithCanonicalMapping }
    var progress: Double { total > 0 ? min(1,Double(sent)/Double(total)) : 0 }
}
// What the upload panel says about everything in it.
struct UploadSummary {
    let active, waiting, failed, added: [UploadJob]
    // Active and failed uploads in the order they were added. These stay on top, however many files a folder brings.
    let attention: [UploadJob]
    let count: Int
    init(_ jobs: [UploadJob]) {
        waiting = jobs.filter { $0.status == .waiting }
        failed = jobs.filter { $0.status == .failed }
        added = jobs.filter { $0.status == .completed }.reversed()
        attention = jobs.filter { $0.status != .waiting && $0.status != .completed }
        active = attention.filter { $0.status != .failed }
        count = jobs.count
    }
    var open: [UploadJob] { active + waiting }
    var paused: Bool { !open.isEmpty && open.allSatisfy { $0.status == .paused } }
    private var total: Int64 { (open + added).reduce(0) { $0 + $1.total } }
    private var sent: Int64 { (open + added).reduce(0) { $0 + min($1.sent,$1.total) } }
    var progress: Double { total > 0 ? Double(sent)/Double(total) : 0 }
    // Time for what is still moving. Nothing is promised while paused or before the speed is known.
    var seconds: Double? {
        guard let speed = active.first(where:{ $0.status == .uploading })?.speed, speed > 0 else { return nil }
        return Double(open.filter { $0.status != .paused }.reduce(0) { $0 + $1.total - $1.sent })/speed
    }
    var title: String {
        if !open.isEmpty { return paused ? String(localized:"Paused") : String(localized:"Uploading \(open.count) items") }
        return failed.isEmpty ? String(localized:"All done") : String(localized:"\(failed.count) items not added")
    }
    var amount: String { String(localized:"\(bytes(sent)) of \(bytes(total))") }
}
// A folder being uploaded. It is created in Drive just before its first file, once, and then reused.
@MainActor final class UploadFolder {
    let name: String, parent: UploadFolder?, root: DriveFile?
    var id: String?, file: DriveFile?
    init(_ name: String,parent: UploadFolder?,root: DriveFile?) { self.name = name; self.parent = parent; self.root = root }
}
extension DriveService {
    // Sends a request with the access token, refreshing the token once if Google rejects it.
    func send(_ original: URLRequest) async throws -> (Data,HTTPURLResponse) {
        guard original.url?.scheme == "https", let host = original.url?.host, host == "googleapis.com" || host.hasSuffix(".googleapis.com") else { throw ZefiError("Google returned an unexpected upload address.") }
        var request = original
        request.setValue("Bearer " + (try await accessToken()),forHTTPHeaderField:"Authorization")
        var (data,response) = try await session.data(for:request)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            request.setValue("Bearer " + (try await accessToken(force:true)),forHTTPHeaderField:"Authorization")
            (data,response) = try await session.data(for:request)
        }
        guard let http = response as? HTTPURLResponse else { throw ZefiError("Google returned an unexpected response.") }
        return (data,http)
    }
    private func creation(_ address: String,_ query: [URLQueryItem],name: String,mimeType: String?,folder: DriveFile?,id: String? = nil,extra: [String:Any] = [:]) throws -> URLRequest {
        var components = URLComponents(string:address)!
        components.queryItems = query + [.init(name:"supportsAllDrives",value:"true"),.init(name:"fields",value:Self.fileFields)]
        var details: [String:Any] = extra.merging(["name":name]) { $1 }
        if let id { details["id"] = id }
        if let mimeType { details["mimeType"] = mimeType }
        if let folder { details["parents"] = [folder.id] }
        var request = URLRequest(url:components.url!)
        request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject:details)
        request.setValue("application/json; charset=UTF-8",forHTTPHeaderField:"Content-Type")
        if let folder, let key = folder.resourceKey { request.setValue("\(folder.id)/\(key)",forHTTPHeaderField:"X-Goog-Drive-Resource-Keys") }
        return request
    }
    // Without an ID this must not be retried: a repeat after a lost reply could make a second folder.
    func createFolder(_ name: String,in folder: DriveFile?,id: String? = nil,color: String? = nil,symbol: String? = nil) async throws -> DriveFile {
        var extra: [String:Any] = [:]
        if let color { extra["folderColorRgb"] = color }
        if let symbol { extra["appProperties"] = ["zefiSymbol":symbol] }
        let request = try creation("https://www.googleapis.com/drive/v3/files",[],name:name,mimeType:"application/vnd.google-apps.folder",folder:folder,id:id,extra:extra)
        let (data,response) = try await send(request)
        // An earlier try did arrive, so use the folder it made.
        if let id, response.statusCode == 409 { return try JSONDecoder().decode(DriveFile.self,from:try await self.request(path:"files/" + id,query:[.init(name:"fields",value:Self.fileFields),.init(name:"supportsAllDrives",value:"true")],key:nil,id:nil)) }
        try Self.check(response,data)
        return try JSONDecoder().decode(DriveFile.self,from:data)
    }
    func newID() async throws -> String {
        struct IDs: Decodable { let ids: [String] }
        let data = try await request(path:"files/generateIds",query:[.init(name:"count",value:"1"),.init(name:"space",value:"drive")],key:nil,id:nil)
        guard let id = try JSONDecoder().decode(IDs.self,from:data).ids.first else { throw ZefiError("Google returned an unexpected response.") }
        return id
    }
    // Starts a resumable upload and returns the address that receives the bytes.
    func startUpload(_ name: String,mimeType: String,size: Int64,in folder: DriveFile?) async throws -> URL {
        var request = try creation("https://www.googleapis.com/upload/drive/v3/files",[.init(name:"uploadType",value:"resumable")],name:name,mimeType:nil,folder:folder)
        request.setValue(mimeType,forHTTPHeaderField:"X-Upload-Content-Type")
        request.setValue(String(size),forHTTPHeaderField:"X-Upload-Content-Length")
        let (data,response) = try await send(request)
        try Self.check(response,data)
        guard let address = response.value(forHTTPHeaderField:"Location").flatMap(URL.init(string:)) else { throw ZefiError("Google did not start the upload.") }
        return address
    }
    nonisolated static func explain(_ error: Error,folder: DriveFile?) -> String {
        guard let failure = error as? TransferError else { return error.localizedDescription }
        if failure.reason == "storageQuotaExceeded" { return String(localized:"Your Google storage is full.") }
        if folder != nil, ["appNotAuthorizedToFile","insufficientFilePermissions","insufficientParentPermissions","notFound"].contains(failure.reason) {
            return String(localized:"You don’t have permission to add files to this folder.")
        }
        return failure.localizedDescription
    }
}
// Uploads run one at a time. They continue after a dropped connection, but not after Zefi quits.
@MainActor final class UploadManager: ObservableObject {
    private struct Session {
        var address: URL
        var modified: Date?
        var offset: Int64 = 0
        var unsure = false
        var piece: Int
        var hash = Insecure.MD5()
        var hashed: Int64 = 0
    }
    @Published private(set) var jobs: [UploadJob] = []
    // The panel beside the files. It opens for new and failed uploads, and closing it forgets the finished ones.
    @Published private(set) var showing = false
    var finished: (UploadJob) -> Void = { _ in }
    // Called with the folder that a new folder was added to.
    var addedFolder: (DriveFile?) -> Void = { _ in }
    private let drive: DriveService
    // The smallest piece sent. Google requires multiples of 256 KB.
    private let chunk: Int
    private var sessions: [UUID:Session] = [:]
    private var running: (id: UUID,task: Task<Void,Never>)?
    private let maxAttempts = 5
    init(drive: DriveService,chunk: Int = 256 * 1024) { self.drive = drive; self.chunk = chunk }
    var unfinished: Int { jobs.filter { $0.status != .completed && $0.status != .failed }.count }

    func add(_ urls: [URL],to folder: DriveFile?) {
        for url in urls {
            if (try? url.resourceValues(forKeys:[.isDirectoryKey]))?.isDirectory == true { addFolder(url,to:folder); continue }
            let info = Self.info(url)
            var job = UploadJob(url:url,folder:folder,total:info?.size ?? 0)
            if info == nil { job.status = .failed; job.error = String(localized:"This item can’t be uploaded.") }
            jobs.append(job)
        }
        showing = true; next()
    }
    private func addFolder(_ url: URL,to folder: DriveFile?) {
        Task {
            let items = await Task.detached(priority:.userInitiated) { Self.contents(url) }.value
            let top = UploadFolder(url.lastPathComponent.precomposedStringWithCanonicalMapping,parent:nil,root:folder)
            var folders = [url.path:top], added: [UploadJob] = []
            for item in items {
                guard let parent = folders[item.url.deletingLastPathComponent().path] ?? (item.url.path == url.path ? top : nil) else { continue }
                if item.isFolder {
                    if item.url.path != url.path { folders[item.url.path] = UploadFolder(item.url.lastPathComponent.precomposedStringWithCanonicalMapping,parent:parent,root:folder) }
                    if item.isEmpty { added.append(UploadJob(url:item.url,folder:folder,inside:folders[item.url.path],isFolder:true,total:0)) }
                } else {
                    var job = UploadJob(url:item.url,folder:folder,inside:parent,total:item.size ?? 0)
                    if item.size == nil { job.status = .failed; job.error = String(localized:"This item can’t be uploaded.") }
                    added.append(job)
                }
            }
            if items.isEmpty { var job = UploadJob(url:url,folder:folder,total:0); job.status = .failed; job.error = String(localized:"This folder could not be read."); added.append(job) }
            jobs += added; showing = true; next()
        }
    }
    private func create(_ folder: UploadFolder) async throws -> DriveFile {
        if let file = folder.file { return file }
        var parent = folder.root
        if let above = folder.parent { parent = try await create(above) }
        // Reserving the ID first makes it safe to try again after a dropped connection.
        if folder.id == nil { folder.id = try await drive.newID() }
        let file = try await drive.createFolder(folder.name,in:parent,id:folder.id)
        folder.file = file; addedFolder(parent); return file
    }
    // Keeps the session, so resuming continues from what Google already has.
    func pause(_ id: UUID) {
        guard let job = job(id), [.waiting,.uploading,.retrying].contains(job.status) else { return }
        if let running, running.id == id { running.task.cancel(); self.running = nil }
        sessions[id]?.unsure = true
        update(id) { $0.status = .paused; $0.speed = 0; $0.error = nil }; next()
    }
    func pauseAll() {
        // Waiting files first, so none of them starts when the current one stops.
        change { if $0.status == .waiting { $0.status = .paused } }
        if let running { pause(running.id) }
    }
    // Starts a paused or failed upload again.
    func resume(_ id: UUID) {
        guard let job = job(id), job.status == .paused || job.status == .failed else { return }
        update(id) { $0.status = .waiting; $0.error = nil }; next()
    }
    func resumeAll(_ status: UploadStatus = .paused) { change { if $0.status == status { $0.status = .waiting; $0.error = nil } }; next() }
    func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id }; sessions[id] = nil
        if let running, running.id == id { running.task.cancel(); self.running = nil }
        next()
    }
    func show() { showing = true }
    func hide() { showing = false; jobs.removeAll { $0.status == .completed || $0.status == .failed } }
    // Another account cannot continue these, so their sessions are dropped.
    func stopAll() {
        running?.task.cancel(); running = nil; sessions = [:]
        change { if $0.status != .completed && $0.status != .failed { $0.status = .failed; $0.sent = 0; $0.speed = 0; $0.error = String(localized:"Stopped because you signed out.") } }
    }
    private func job(_ id: UUID) -> UploadJob? { jobs.first { $0.id == id } }
    private func update(_ id: UUID,_ change: (inout UploadJob) -> Void) { if let i = jobs.firstIndex(where:{$0.id == id}) { change(&jobs[i]) } }
    // Many uploads change as one, so the panel is drawn once.
    private func change(_ edit: (inout UploadJob) -> Void) { var all = jobs; for i in all.indices { edit(&all[i]) }; jobs = all }
    private func next() {
        guard running == nil, drive.connected, let job = jobs.first(where:{$0.status == .waiting}) else { return }
        let id = job.id
        running = (id,Task {
            await run(id)
            guard running?.id == id, !Task.isCancelled else { return }
            running = nil; next()
        })
    }
    private func run(_ id: UUID) async {
        var tries = 0, best: Int64 = 0
        while !Task.isCancelled, let job = job(id) {
            update(id) { $0.status = .uploading; $0.error = nil }
            do {
                let file = try await attempt(job)
                try Task.checkCancellation()
                sessions[id] = nil
                update(id) { $0.status = .completed; $0.sent = $0.total; $0.speed = 0; $0.file = file }
                if let done = self.job(id) { finished(done) }
                if !showing { jobs.removeAll { $0.id == id } }
                return
            } catch {
                guard !Task.isCancelled, self.job(id) != nil else { return }
                sessions[id]?.unsure = true
                let offset = sessions[id]?.offset ?? 0
                if offset > best { best = offset; tries = 0 }
                // A dropped connection is retried until it returns; other temporary errors are limited.
                let offline = isConnectionError(error)
                let temporary = (error as? TransferError)?.retry ?? (error is URLError)
                guard drive.connected, offline || (temporary && tries < maxAttempts) else {
                    update(id) { $0.status = .failed; $0.speed = 0; $0.sent = offset; $0.error = DriveService.explain(error,folder:job.folder) }
                    showing = true
                    return
                }
                update(id) { $0.status = .retrying; $0.speed = 0; $0.sent = offset; $0.error = error.localizedDescription }
                do { try await Task.sleep(nanoseconds:UInt64(drive.retryDelay(tries) * 1_000_000_000)) } catch { return }
                tries += 1
            }
        }
    }
    private func attempt(_ job: UploadJob) async throws -> DriveFile {
        let id = job.id
        var folder = job.folder
        if let inside = job.inside {
            let made = try await create(inside)
            if job.isFolder { return made }
            folder = made; update(id) { $0.folder = made }
        }
        guard let info = Self.info(job.url) else { sessions[id] = nil; throw ZefiError("This file has been moved or deleted.") }
        // A file edited since the last try has to start again.
        if let session = sessions[id], session.modified != info.modified || job.total != info.size { sessions[id] = nil }
        update(id) { $0.total = info.size }
        if sessions[id] == nil {
            let type = UTType(filenameExtension:job.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let address = try await drive.startUpload(job.name,mimeType:type,size:info.size,in:folder)
            try Task.checkCancellation()
            sessions[id] = Session(address:address,modified:info.modified,piece:chunk)
        } else if sessions[id]?.unsure == true {
            // Ask Google how much arrived before the interruption.
            if let file = try await put(id,Data(),range:"bytes */\(info.size)") { return try verified(file,id,info.size) }
            sessions[id]?.unsure = false
            let offset = sessions[id]?.offset ?? 0; update(id) { $0.sent = offset }
        }
        while let session = sessions[id] {
            try Task.checkCancellation()
            guard let current = Self.info(job.url), current.size == info.size, current.modified == info.modified else { sessions[id] = nil; throw ZefiError("This file changed while it was uploading. Try again.") }
            let url = job.url, count = Int(min(Int64(session.piece),info.size - session.offset))
            let (data,hash,hashed) = try await Task.detached(priority:.utility) { try Self.read(url,session.offset,count,session.hash,session.hashed) }.value
            try Task.checkCancellation()
            sessions[id]?.hash = hash; sessions[id]?.hashed = hashed
            let range = data.isEmpty ? "bytes */\(info.size)" : "bytes \(session.offset)-\(session.offset + Int64(data.count) - 1)/\(info.size)"
            let started = Date()
            if let file = try await put(id,data,range:range) { return try verified(file,id,info.size) }
            guard let latest = sessions[id], latest.offset > session.offset else { throw TransferError(message:"Google did not accept the data.",retry:true) }
            // Only bytes Google has confirmed count as progress. Pieces are sized to take about two seconds, so it moves steadily.
            let speed = Double(latest.offset - session.offset)/max(0.001,Date().timeIntervalSince(started))
            sessions[id]?.piece = max(1,min(Int(speed * 2)/chunk,session.piece/chunk * 4,64)) * chunk
            update(id) { $0.sent = latest.offset; $0.speed = $0.speed == 0 ? speed : $0.speed*0.6 + speed*0.4 }
        }
        throw CancellationError()
    }
    // Returns the new Drive file once Google has all of it, or nil after recording how much has arrived.
    private func put(_ id: UUID,_ data: Data,range: String) async throws -> DriveFile? {
        guard let session = sessions[id] else { throw CancellationError() }
        var request = URLRequest(url:session.address,timeoutInterval:180)
        request.httpMethod = "PUT"; request.httpBody = data
        request.setValue(range,forHTTPHeaderField:"Content-Range")
        let (body,response) = try await drive.send(request)
        try Task.checkCancellation()
        switch response.statusCode {
        case 200, 201: return try JSONDecoder().decode(DriveFile.self,from:body)
        case 308:
            let last = response.value(forHTTPHeaderField:"Range")?.split(separator:"-").last.flatMap { Int64($0) }
            sessions[id]?.offset = last.map { $0 + 1 } ?? 0
            return nil
        case 404, 410:
            sessions[id] = nil
            throw TransferError(message:"The upload expired and will start again.",retry:true,status:response.statusCode)
        default: throw DriveService.failure(status:response.statusCode,data:body)
        }
    }
    private func verified(_ file: DriveFile,_ id: UUID,_ size: Int64) throws -> DriveFile {
        guard let session = sessions[id] else { throw CancellationError() }
        let sum = session.hash.finalize().map { String(format:"%02x",$0) }.joined()
        let matches = (file.bytes ?? size) == size && (file.md5Checksum == nil || (session.hashed == size && file.md5Checksum == sum))
        guard matches else { sessions[id] = nil; throw ZefiError("The copy in Drive does not match this file. Delete that copy in Drive, then try again.") }
        return file
    }
    // Everything in a folder, parents first. A file without a size cannot be uploaded, such as an alias.
    nonisolated private static func contents(_ url: URL) -> [(url: URL,isFolder: Bool,isEmpty: Bool,size: Int64?)] {
        guard let names = try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey]) else { return [] }
        let children = names.filter { $0.lastPathComponent != ".DS_Store" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var found: [(url: URL,isFolder: Bool,isEmpty: Bool,size: Int64?)] = [(url,true,children.isEmpty,nil)]
        for name in children {
            let child = url.appendingPathComponent(name.lastPathComponent)
            if (try? child.resourceValues(forKeys:[.isDirectoryKey]))?.isDirectory == true {
                let inner = contents(child)
                if inner.isEmpty { found.append((child,false,false,nil)) } else { found += inner }
            }
            else { found.append((child,false,false,info(child)?.size)) }
        }
        return found
    }
    nonisolated private static func info(_ url: URL) -> (size: Int64,modified: Date?)? {
        // A new URL avoids the values cached on the one kept in the job.
        let fresh = URL(fileURLWithPath:url.path)
        guard let values = try? fresh.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.contentModificationDateKey]), values.isRegularFile == true, let size = values.fileSize else { return nil }
        return (Int64(size),values.contentModificationDate)
    }
    // Reads one part and adds any bytes not seen before to the checksum.
    nonisolated private static func read(_ url: URL,_ offset: Int64,_ count: Int,_ hash: Insecure.MD5,_ hashed: Int64) throws -> (Data,Insecure.MD5,Int64) {
        guard count > 0 else { return (Data(),hash,hashed) }
        let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
        try handle.seek(toOffset:UInt64(offset))
        guard let data = try handle.read(upToCount:count), data.count == count else { throw ZefiError("This file could not be read.") }
        var hash = hash
        let known = Int(max(0,min(Int64(count),hashed - offset)))
        hash.update(data:data.dropFirst(known))
        return (data,hash,max(hashed,offset + Int64(count)))
    }
}
