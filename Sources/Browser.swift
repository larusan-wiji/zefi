import Foundation
import UniformTypeIdentifiers

enum Place: Hashable { case drive, shared, link, downloads
    var showsFiles: Bool { self != .downloads }
    // Sidebar names stay at one or two words.
    var title: String { switch self { case .drive: "My Drive"; case .shared: "Shared"; case .link: "Linked"; case .downloads: "Downloads" } }
}
enum FileKind: String, CaseIterable, Identifiable {
    case folder = "Folders", image = "Images", video = "Videos", audio = "Audio", document = "Documents", other = "Other"
    var id: String { rawValue }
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
        case "application/vnd.google-apps.folder": return "Folder"
        case "application/vnd.google-apps.document": return "Google Doc"
        case "application/vnd.google-apps.spreadsheet": return "Google Sheet"
        case "application/vnd.google-apps.presentation": return "Google Slides"
        case "application/vnd.google-apps.shortcut": return "Shortcut"
        default: return isNative ? "Google file" : type?.localizedDescription ?? "File"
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
        guard let folder else { return place == .drive }
        return place.showsFiles && (folder.capabilities?.canAddChildren != false || !drive.canAdd)
    }
    var title: String { folder?.name ?? place.title }
    var selected: [DriveFile] { visible.filter { selection.contains($0.id) } }
    private var cacheKey: String { folder?.id ?? place.title }

    func open(_ folder: DriveFile) { path.append(folder); reload(fresh:true) }
    func openLinked(_ folder: DriveFile) {
        linked = folder
        if place == .link { path = []; reload(fresh:true) } else { place = .link }
    }
    // depth 0 is the place itself; depth n is the nth folder in the path.
    func go(to depth: Int) { guard depth < path.count else { return }; path = Array(path.prefix(depth)); reload(fresh:true) }
    func back() { go(to:path.count - 1) }
    func signedOut() { generation = UUID(); cache = [:]; linked = nil; path = []; files = []; visible = []; selection = []; loading = false; error = nil; if place == .link { place = .drive } }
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
                files = result; cache[key] = result; loading = false; arrange()
            } catch {
                guard generation == current else { return }
                loading = false; self.error = error.localizedDescription
            }
        }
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
