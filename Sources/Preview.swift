import AppKit
import AVFoundation
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum PreviewKind { case image, media, pdf, document, googleDocument, none }
extension DriveFile {
    var previewKind: PreviewKind {
        if isFolder { return .none }
        if isNative { return ["document","spreadsheet","presentation","drawing"].contains(mimeType.replacingOccurrences(of:"application/vnd.google-apps.",with:"")) ? .googleDocument : .none }
        switch kind {
        case .image: return type?.conforms(to:.svg) == true ? .document : .image
        case .video, .audio: return .media
        case .document: return type?.conforms(to:.pdf) == true ? .pdf : .document
        default: return .none
        }
    }
}
func decodeImage(_ data: Data,maxPixels: Int) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
    let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:maxPixels] as [CFString:Any]
    return CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary).map { NSImage(cgImage:$0,size:NSSize(width:$0.width,height:$0.height)) }
}
// NSCache may drop entries at any time, which makes thumbnails flicker. This one evicts only at its limit.
@MainActor final class ImageCache {
    private var entries: [String:(image: NSImage,cost: Int,used: Int)] = [:]
    private var total = 0, clock = 0
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func get(_ key: String) -> NSImage? { clock += 1; entries[key]?.used = clock; return entries[key]?.image }
    func set(_ key: String,_ image: NSImage) {
        let cost = Int(image.size.width*image.size.height*4)
        total += cost - (entries[key]?.cost ?? 0); clock += 1; entries[key] = (image,cost,clock)
        guard total > limit else { return }
        for old in entries.sorted(by:{ $0.value.used < $1.value.used }) where total > limit*3/4 && old.key != key { total -= old.value.cost; entries[old.key] = nil }
    }
    func clear() { entries = [:]; total = 0 }
}
// Small images for lists and grids. Kept in memory only.
@MainActor final class ThumbnailStore {
    nonisolated static let small = 400, large = 1600
    private let drive: DriveService
    private let cache = ImageCache(limit:256 * 1024 * 1024)
    private var running: [String:Task<NSImage?,Never>] = [:]
    private var missing: Set<String> = []
    init(drive: DriveService) { self.drive = drive }
    func reset() { cache.clear(); missing = [] }
    private func key(_ file: DriveFile,_ pixels: Int,_ local: URL?) -> String { "\(file.id)|\(file.modifiedTime ?? "")|\(pixels)|\(local?.path ?? "")" }
    func cached(_ file: DriveFile,pixels: Int = small,local: URL? = nil) -> NSImage? { cache.get(key(file,pixels,local)) }
    func image(_ file: DriveFile,pixels: Int = small,local: URL? = nil) async -> NSImage? {
        let key = key(file,pixels,local)
        if let image = cache.get(key) { return image }
        if missing.contains(key) { return nil }
        if let task = running[key] { return await task.value }
        let task = Task { () -> NSImage? in
            if let local, let image = await Self.local(local,pixels) { return image }
            return await remote(file,pixels)
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { cache.set(key,image) }
        else if drive.connected { missing.insert(key) }
        return image
    }
    private static func local(_ url: URL,_ pixels: Int) async -> NSImage? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt:url,size:CGSize(width:pixels,height:pixels),scale:1,representationTypes:.thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for:request).nsImage
    }
    private func remote(_ file: DriveFile,_ pixels: Int) async -> NSImage? {
        guard drive.connected, !file.isFolder else { return nil }
        if let link = file.thumbnailLink, let image = await fetch(link,pixels) { return image }
        // Drive's thumbnail links expire after a few hours, so ask for a new one once.
        struct Link: Decodable { var thumbnailLink: String? }
        guard let data = try? await drive.request(path:"files/" + file.id,query:[.init(name:"fields",value:"thumbnailLink"),.init(name:"supportsAllDrives",value:"true")],key:file.resourceKey,id:file.id),
              let link = try? JSONDecoder().decode(Link.self,from:data).thumbnailLink, link != file.thumbnailLink else { return nil }
        return await fetch(link,pixels)
    }
    nonisolated static func sized(_ link: String,_ pixels: Int) -> URL? {
        // The access token goes with this request, so only ever send it to Google.
        guard let url = URL(string:link.replacingOccurrences(of:"=s[0-9]+(-[a-z]+)*$",with:"=s\(pixels)",options:.regularExpression)), url.scheme == "https", let host = url.host?.lowercased(),
              host == "googleusercontent.com" || host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".googleapis.com") else { return nil }
        return url
    }
    private func fetch(_ link: String,_ pixels: Int) async -> NSImage? {
        guard let url = Self.sized(link,pixels), let token = try? await drive.accessToken() else { return nil }
        var request = URLRequest(url:url); request.timeoutInterval = 20
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        guard let (data,response) = try? await drive.session.data(for:request), (response as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000 else { return nil }
        return await Task.detached(priority:.utility) { decodeImage(data,maxPixels:pixels) }.value
    }
}
// Streams a Drive video or audio file to AVPlayer in ranges, so nothing is downloaded in full.
@MainActor final class MediaStream: NSObject, AVAssetResourceLoaderDelegate {
    private let drive: DriveService
    private let file: DriveFile
    private let size: Int64
    private var tasks: [ObjectIdentifier:Task<Void,Never>] = [:]
    weak var player: AVPlayer?
    // How far past the playhead to read before waiting.
    private let ahead: Int64 = 48 * 1024 * 1024
    init?(drive: DriveService,file: DriveFile) {
        guard let size = file.bytes, size > 0 else { return nil }
        self.drive = drive; self.file = file; self.size = size
    }
    func asset() -> AVURLAsset {
        let asset = AVURLAsset(url:URL(string:"zefi-media://file/\(file.id)")!)
        asset.resourceLoader.setDelegate(self,queue:.main)
        return asset
    }
    func stop() { tasks.values.forEach { $0.cancel() }; tasks = [:] }
    nonisolated func resourceLoader(_ loader: AVAssetResourceLoader,shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        MainActor.assumeIsolated {
            if let info = request.contentInformationRequest {
                info.contentType = (file.type ?? .mpeg4Movie).identifier; info.contentLength = size; info.isByteRangeAccessSupported = true
            }
            guard let data = request.dataRequest else { request.finishLoading(); return true }
            let id = ObjectIdentifier(request)
            tasks[id] = Task { await serve(request,data); tasks[id] = nil }
            return true
        }
    }
    nonisolated func resourceLoader(_ loader: AVAssetResourceLoader,didCancel request: AVAssetResourceLoadingRequest) {
        MainActor.assumeIsolated { let id = ObjectIdentifier(request); tasks[id]?.cancel(); tasks[id] = nil }
    }
    private func serve(_ request: AVAssetResourceLoadingRequest,_ data: AVAssetResourceLoadingDataRequest) async {
        let start = data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? size : min(size,start + Int64(data.requestedLength))
        var offset = start, chunk: Int64 = 512 * 1024, failures = 0
        while offset < end {
            while offset - start > ahead, offset > playhead + ahead {
                do { try await Task.sleep(nanoseconds:500_000_000) } catch { return }
            }
            do {
                let bytes = try await read(offset,min(end,offset + chunk))
                guard !Task.isCancelled, !request.isCancelled else { return }
                data.respond(with:bytes); offset += Int64(bytes.count); chunk = min(chunk * 2,4 * 1024 * 1024); failures = 0
            } catch {
                guard !Task.isCancelled, !request.isCancelled else { return }
                let temporary = isConnectionError(error) || (error as? TransferError)?.retry == true
                guard temporary, failures < 4 else { request.finishLoading(with:error); return }
                do { try await Task.sleep(nanoseconds:UInt64(drive.retryDelay(failures)*1_000_000_000)) } catch { return }
                failures += 1
            }
        }
        request.finishLoading()
    }
    private var playhead: Int64 {
        guard let item = player?.currentItem, item.duration.seconds.isFinite, item.duration.seconds > 0 else { return 0 }
        return Int64(Double(size) * min(1,max(0,item.currentTime().seconds / item.duration.seconds)))
    }
    private func read(_ from: Int64,_ to: Int64) async throws -> Data {
        for attempt in 0...1 {
            var request = try await drive.contentRequest(file,forceRefresh:attempt == 1)
            request.setValue("bytes=\(from)-\(to-1)",forHTTPHeaderField:"Range")
            let (data,response) = try await drive.session.data(for:request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 401, attempt == 0 { continue }
            try DriveService.check(response,data)
            guard status == 206, Int64(data.count) == to - from else { throw ZefiError("Google Drive did not return the requested part of this file.") }
            return data
        }
        throw ZefiError(verbatim:DriveService.expiredMessage)
    }
}
struct PreviewItem: Identifiable, Equatable {
    var file: DriveFile
    var local: URL? = nil
    var id: String { file.id + (local?.path ?? "") }
}
@MainActor final class PreviewModel: ObservableObject {
    enum Content {
        case loading(Double?), image(NSImage), pdf(PDFDocument), media(AVPlayer), document(URL)
        case confirm(Int64), unavailable(String,canRetry: Bool = false)
    }
    // Ask before fetching anything larger than this just to look at it.
    static let confirmAbove: Int64 = 100 * 1024 * 1024
    let drive: DriveService
    let thumbnails: ThumbnailStore
    @Published private(set) var items: [PreviewItem] = []
    @Published private(set) var index = 0
    @Published private(set) var content: Content = .loading(nil)
    @Published private(set) var poster: NSImage?
    // Details read from the file itself, by preview ID.
    @Published private(set) var facts: [String:MediaFacts] = [:]
    private var task: Task<Void,Never>?
    private var stream: MediaStream?
    private var files: [String:URL] = [:]
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ZefiPreviews-" + UUID().uuidString)
    init(drive: DriveService,thumbnails: ThumbnailStore) { self.drive = drive; self.thumbnails = thumbnails }
    var item: PreviewItem? { items.indices.contains(index) ? items[index] : nil }
    var isOpen: Bool { item != nil }
    func open(_ items: [PreviewItem],at id: String) {
        self.items = items; index = items.firstIndex { $0.id == id } ?? 0; load()
    }
    func step(_ by: Int) { guard items.indices.contains(index + by) else { return }; index += by; load() }
    func close() {
        stop(); items = []; index = 0; content = .loading(nil); poster = nil
        // Preview copies are temporary: remove them as soon as the viewer closes.
        files = [:]; facts = [:]; try? FileManager.default.removeItem(at:folder)
    }
    private func stop() {
        task?.cancel(); task = nil; stream?.stop(); stream = nil
        if case .media(let player) = content { player.pause(); player.replaceCurrentItem(with:nil) }
    }
    func load(confirmed: Bool = false) {
        stop()
        guard let item else { return }
        content = .loading(nil); poster = thumbnails.cached(item.file,local:item.local)
        task = Task {
            do {
                let result = try await prepare(item,confirmed)
                if !Task.isCancelled { content = result }
            } catch {
                if !Task.isCancelled { content = .unavailable(error.localizedDescription,canRetry:true) }
            }
        }
    }
    private func prepare(_ item: PreviewItem,_ confirmed: Bool) async throws -> Content {
        let file = item.file, kind = file.previewKind
        let local = item.local.flatMap { FileManager.default.fileExists(atPath:$0.path) ? $0 : nil }
        if local == nil {
            // A larger thumbnail appears first, while the real file loads.
            if let image = await thumbnails.image(file,pixels:ThumbnailStore.large) { try Task.checkCancellation(); poster = image }
            guard drive.connected else { throw ZefiError("Sign in to preview this file.") }
            if kind == .none { return .unavailable(String(localized:"Zefi can’t preview this kind of file.")) }
            if kind != .googleDocument, file.capabilities?.canDownload == false { return .unavailable(String(localized:"The owner has turned off downloads, so only the thumbnail is available.")) }
        } else if kind == .none { return .unavailable(String(localized:"Zefi can’t preview this kind of file.")) }
        if kind == .media { return try await media(file,local) }
        if local == nil, !confirmed, let size = file.bytes, size > Self.confirmAbove { return .confirm(size) }
        let url: URL
        if let local { url = local } else { url = try await fetch(file,export:kind == .googleDocument) }
        try Task.checkCancellation()
        switch kind {
        case .image:
            if facts[item.id] == nil, let found = await Task.detached(operation:{ MediaFacts.photo(at:url) }).value { facts[item.id] = found }
            guard let image = await Task.detached(operation:{ (try? Data(contentsOf:url,options:.mappedIfSafe)).flatMap { decodeImage($0,maxPixels:6000) } }).value else { return .unavailable(String(localized:"This image could not be opened.")) }
            return .image(image)
        case .pdf, .googleDocument:
            guard let document = PDFDocument(url:url) else { return .unavailable(String(localized:"This document could not be opened.")) }
            return .pdf(document)
        default: return .document(url)
        }
    }
    private func media(_ file: DriveFile,_ local: URL?) async throws -> Content {
        let asset: AVURLAsset
        if let local { asset = AVURLAsset(url:local) }
        else {
            guard let stream = MediaStream(drive:drive,file:file) else { return .unavailable(String(localized:"Google Drive did not report this file’s size, so it can’t be streamed.")) }
            self.stream = stream; asset = stream.asset()
        }
        guard (try? await asset.load(.isPlayable)) == true else {
            try Task.checkCancellation(); stream?.stop()
            return .unavailable(String(localized:"macOS can’t play this format. Download it to open it in another app."))
        }
        let player = AVPlayer(playerItem:AVPlayerItem(asset:asset)); stream?.player = player
        // The format is read after the player shows, so it never holds it up.
        if let id = item?.id, facts[id] == nil { Task { [weak self] in if let found = await MediaFacts.media(asset) { self?.facts[id] = found } } }
        return .media(player)
    }
    private func fetch(_ file: DriveFile,export: Bool) async throws -> URL {
        if let known = files[file.id] { return known }
        var temporary: URL?
        for attempt in 0...1 {
            let request = try await drive.contentRequest(file,exportAs:export ? "application/pdf" : nil,forceRefresh:attempt == 1)
            let watcher = ProgressWatcher { [weak self] value in
                Task { @MainActor in if let self, self.item?.file.id == file.id, case .loading = self.content { self.content = .loading(value) } }
            }
            let (url,response) = try await drive.session.download(for:request,delegate:watcher)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { temporary = url; break }
            let body = (try? Data(contentsOf:url)) ?? Data(); try? FileManager.default.removeItem(at:url)
            if status == 401, attempt == 0 { continue }
            try DriveService.check(response,body)
        }
        guard let temporary else { throw ZefiError("Google Drive did not return this file.") }
        let holder = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:holder,withIntermediateDirectories:true)
        let target = holder.appendingPathComponent(Self.previewName(file,export:export))
        try FileManager.default.moveItem(at:temporary,to:target)
        // The viewer may have closed while this was loading.
        guard !Task.isCancelled else { try? FileManager.default.removeItem(at:holder); throw CancellationError() }
        files[file.id] = target; return target
    }
    nonisolated static func previewName(_ file: DriveFile,export: Bool) -> String {
        let name = safeName(file.name)
        if export { return name + ".pdf" }
        // Show web pages as source text, so a preview never runs or loads anything.
        if let type = file.type, type.conforms(to:.html) || type.conforms(to:.webArchive) || type.conforms(to:.svg) { return name + ".txt" }
        if (name as NSString).pathExtension.isEmpty, let ext = file.type?.preferredFilenameExtension { return name + "." + ext }
        return name
    }
}
private final class ProgressWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession,didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress,_ in if progress.totalUnitCount > 0 { report(progress.fractionCompleted) } }
    }
}
