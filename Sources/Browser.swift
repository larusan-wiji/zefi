import Foundation
import UniformTypeIdentifiers

enum Place: Hashable { case drive, shared, link, downloads
    var showsFiles: Bool { self != .downloads }
    // Sidebar names stay at one or two words.
    var title: String { switch self { case .drive: String(localized:"My Drive"); case .shared: String(localized:"Shared"); case .link: String(localized:"Linked"); case .downloads: String(localized:"Downloads") } }
}
enum FileKind: String, CaseIterable, Identifiable {
    case folder = "Folders", image = "Images", video = "Videos", audio = "Audio", document = "Documents", other = "Other"
    var id: String { rawValue }
    var title: String {
        switch self { case .folder: String(localized:"Folders"); case .image: String(localized:"Images"); case .video: String(localized:"Videos"); case .audio: String(localized:"Audio"); case .document: String(localized:"Documents"); case .other: String(localized:"Other") }
    }
    // Shown when the filter hides everything in a folder.
    var nothingHere: String {
        switch self { case .folder: String(localized:"No folders here"); case .image: String(localized:"No images here"); case .video: String(localized:"No videos here"); case .audio: String(localized:"No audio here"); case .document: String(localized:"No documents here"); case .other: String(localized:"No other files here") }
    }
}
extension DriveFile {
    // Drive often reports a generic type for uploads, so fall back to the file extension.
    var type: UTType? {
        if let known = UTType(mimeType:mimeType), !known.isDynamic, known != .data { return known }
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? nil : UTType(filenameExtension:ext)
    }
    var kind: FileKind {
        if isFolder { return .folder }
        if isNative { return .document }
        guard let type else { return .other }
        if type.conforms(to:.image) { return .image }
        if type.conforms(to:.audio) { return .audio }
        if type.conforms(to:.audiovisualContent) { return .video }
        if type.conforms(to:.archive) || type.conforms(to:.diskImage) || type.conforms(to:.executable) || type.conforms(to:.application) { return .other }
        return type.conforms(to:.content) || type.conforms(to:.text) ? .document : .other
    }
    var kindName: String {
        switch mimeType {
        case "application/vnd.google-apps.folder": return String(localized:"Folder")
        case "application/vnd.google-apps.document": return String(localized:"Google Doc")
        case "application/vnd.google-apps.spreadsheet": return String(localized:"Google Sheet")
        case "application/vnd.google-apps.presentation": return String(localized:"Google Slides")
        case "application/vnd.google-apps.drawing": return String(localized:"Google Drawing")
        case "application/vnd.google-apps.shortcut": return String(localized:"Shortcut")
        default: return isNative ? String(localized:"Google file") : type?.localizedDescription ?? String(localized:"File")
        }
    }
    var modified: Date? { modifiedTime.flatMap { (try? Date($0,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:true))) ?? (try? Date($0,strategy:.iso8601)) } }
    var sortSize: Int64 { bytes ?? -1 }
    var sortDate: String { modifiedTime ?? "" }
    var duration: String? {
        guard let ms = videoMediaMetadata?.durationMillis.flatMap(Double.init), ms > 0 else { return nil }
        return Duration.seconds(ms/1000).formatted(.time(pattern:ms >= 3_600_000 ? .hourMinuteSecond : .minuteSecond))
    }
    var dimensions: String? {
        guard let width = imageMediaMetadata?.width ?? videoMediaMetadata?.width, let height = imageMediaMetadata?.height ?? videoMediaMetadata?.height else { return nil }
        return "\(width) × \(height)"
    }
}
// What the plus button is adding. All need Google's permission to add files.
enum Adding: String, Identifiable, CaseIterable { case folder, files, wholeFolder
    var id: String { rawValue }
}
@MainActor final class BrowserModel: ObservableObject {
    static let byName = KeyPathComparator(\DriveFile.name,comparator:.localizedStandard)
    static let byDate = KeyPathComparator(\DriveFile.sortDate,order:.reverse)
    static let bySize = KeyPathComparator(\DriveFile.sortSize,order:.reverse)
    let drive: DriveService
    @Published var place: Place = .drive { didSet { if place != oldValue { path = []; reload(fresh:true) } } }
    @Published private(set) var linked: DriveFile?
    @Published private(set) var path: [DriveFile] = []
    @Published private(set) var files: [DriveFile] = []
    @Published private(set) var visible: [DriveFile] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published var selection: Set<String> = []
    @Published var askingForLink = false
    @Published var adding: Adding?
    @Published var query = "" { didSet { if query != oldValue { arrange() } } }
    @Published var kind: FileKind? { didSet { if kind != oldValue { arrange() } } }
    @Published var order: [KeyPathComparator<DriveFile>] = [BrowserModel.byName] { didSet { arrange() } }
    private var anchor: String?
    private var generation = UUID()
    private var cache: [String:[DriveFile]] = [:]
    init(drive: DriveService) { self.drive = drive }
    var folder: DriveFile? { path.last ?? (place == .link ? linked : nil) }
    // Shared is a list rather than a folder, so nothing can be added to it. Some shared folders are view only.
    // Before Zefi may add files, Google's answer about a folder could reflect that, so it only counts afterwards.
    var canAddHere: Bool {
        guard folder != nil else { return place == .drive }
        return place.showsFiles && allowsAdding(folder)
    }
    func allowsAdding(_ folder: DriveFile?) -> Bool { folder?.capabilities?.canAddChildren != false || !drive.canAdd }
    // The Shared list is not a folder, so its items cannot be moved out of it.
    var canMoveFromHere: Bool { place.showsFiles && (folder != nil || place == .drive) }
    // Folders one step away: the ones above this folder, then the ones inside it.
    var nearby: [DriveFile?] {
        guard canMoveFromHere else { return [] }
        let above: [DriveFile?] = path.isEmpty ? [] : (place == .link ? [linked] : place == .drive ? [nil] : []) + path.dropLast().map { $0 }
        return above + files.filter(\.isFolder).sorted(using:Self.byName).map { $0 }
    }
    var title: String { folder?.name ?? place.title }
    var selected: [DriveFile] { visible.filter { selection.contains($0.id) } }
    private var cacheKey: String { folder?.id ?? place.title }
    private func key(_ folder: DriveFile?) -> String { folder?.id ?? Place.drive.title }

    func open(_ folder: DriveFile) { path.append(folder); reload(fresh:true) }
    func openLinked(_ folder: DriveFile) {
        linked = folder
        if place == .link { path = []; reload(fresh:true) } else { place = .link }
    }
    // depth 0 is the place itself; depth n is the nth folder in the path.
    func go(to depth: Int) { guard depth >= 0, depth < path.count else { return }; path = Array(path.prefix(depth)); reload(fresh:true) }
    func back() { go(to:path.count - 1) }
    func signedOut() { generation = UUID(); cache = [:]; recent = [:]; linked = nil; path = []; files = []; visible = []; selection = []; loading = false; error = nil; if place == .link { place = .drive } }
    func reload(fresh: Bool = false) {
        generation = UUID(); let current = generation
        if fresh { selection = []; anchor = nil; query = ""; kind = nil }
        error = nil
        guard place.showsFiles, drive.connected else { loading = false; return }
        // Show a folder seen earlier at once, then refresh it quietly.
        let key = cacheKey
        files = cache[key] ?? (fresh ? [] : files); loading = files.isEmpty; arrange()
        let target = folder, shared = place == .shared
        Task {
            do {
                let result = try await drive.list(folder:target,shared:shared)
                guard generation == current else { return }
                files = settled(result,in:key); cache[key] = files; loading = false; arrange()
            } catch {
                guard generation == current else { return }
                loading = false; self.error = error.localizedDescription
            }
        }
    }
    // A move shows at once. Google's own lists can take a moment to catch up, so for a while they are corrected.
    private var recent: [String:(file: DriveFile,key: String,until: Date)] = [:]
    private func settled(_ list: [DriveFile],in key: String) -> [DriveFile] {
        recent = recent.filter { $0.value.until > Date() }
        guard !recent.isEmpty else { return list }
        let list = list.map { file in recent[file.id].flatMap { $0.key == key ? $0.file : nil } ?? file }
        guard key != Place.shared.title else { return list }
        let missing = recent.values.filter { move in move.key == key && !list.contains { $0.id == move.file.id } }.map(\.file)
        return list.filter { recent[$0.id].map { $0.key == key } ?? true } + missing
    }
    func take(_ taken: [DriveFile],from folder: DriveFile?) {
        // On the way, so in no folder, even if a list arrives meanwhile.
        for file in taken { recent[file.id] = (file,"",.distantFuture) }
        change(folder) { list in list.removeAll { file in taken.contains { $0.id == file.id } } }
    }
    func put(_ moved: [DriveFile],into folder: DriveFile?) {
        guard !moved.isEmpty else { return }
        for file in moved { recent[file.id] = (file,key(folder),Date().addingTimeInterval(20)) }
        change(folder) { list in list.removeAll { file in moved.contains { $0.id == file.id } }; list += moved }
    }
    // Shows a new colour or sharing state wherever this file appears.
    func update(_ file: DriveFile) {
        func swap(_ list: inout [DriveFile]) { if let i = list.firstIndex(where:{ $0.id == file.id }) { list[i] = file } }
        if files.contains(where:{ $0.id == file.id }) { recent[file.id] = (file,cacheKey,Date().addingTimeInterval(20)) }
        for key in cache.keys { swap(&cache[key]!) }
        swap(&path); if linked?.id == file.id { linked = file }
        swap(&files); arrange()
    }
    private func change(_ folder: DriveFile?,_ edit: (inout [DriveFile]) -> Void) {
        let key = key(folder)
        if var list = cache[key] { edit(&list); cache[key] = list }
        if key == cacheKey, !loading { edit(&files); arrange() }
    }
    private func arrange() {
        let text = query.trimmingCharacters(in:.whitespaces)
        let matching = files.filter { (kind == nil || $0.kind == kind) && (text.isEmpty || $0.name.localizedStandardContains(text)) }.sorted(using:order)
        visible = matching.filter(\.isFolder) + matching.filter { !$0.isFolder }
        // Never act on something the current search or filter hides.
        let kept = selection.intersection(visible.map(\.id)); if kept != selection { selection = kept }
    }
    func click(_ id: String,toggle: Bool = false,extend: Bool = false) {
        let ids = visible.map(\.id)
        if extend, let anchor, let a = ids.firstIndex(of:anchor), let b = ids.firstIndex(of:id) { selection.formUnion(ids[min(a,b)...max(a,b)]); return }
        if toggle { if selection.remove(id) == nil { selection.insert(id) } } else { selection = [id] }
        anchor = id
    }
    func selectAll() { selection = Set(visible.map(\.id)) }
}
