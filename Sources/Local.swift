import Foundation

// Knows which Drive files are already on this Mac, even after the Downloads list is cleared.
enum LocalCopy: Equatable, Sendable {
    // Outdated means the file has changed in Drive since it was downloaded.
    case current(String), outdated(String)
    var path: String { switch self { case .current(let path), .outdated(let path): path } }
}
struct LocalRecord: Codable, Sendable { var path: String; var md5: String?; var modified: String?; var size: String? }
@MainActor final class LocalFiles: ObservableObject {
    // Copies of the files on screen.
    @Published private(set) var copies: [String:LocalCopy] = [:]
    private var records: [String:LocalRecord] = [:]
    private let storeURL: URL
    private var saving: Task<Void,Never>?
    private var looking = UUID()
    init(storeURL: URL,jobs: [DownloadJob]) {
        self.storeURL = storeURL
        if let data = try? Data(contentsOf:storeURL), let saved = try? JSONDecoder().decode([String:LocalRecord].self,from:data) { records = saved }
        for job in jobs where job.status == .completed { remember(job) }
    }
    func remember(_ job: DownloadJob) {
        records[job.file.id] = LocalRecord(path:job.path,md5:job.file.md5Checksum,modified:job.file.modifiedTime,size:job.file.size)
        // Many small files can finish together, so they are saved together.
        guard saving == nil else { return }
        saving = Task { try? await Task.sleep(nanoseconds:1_000_000_000); saving = nil; save() }
    }
    func save() {
        try? FileManager.default.createDirectory(at:storeURL.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? JSONEncoder().encode(records).write(to:storeURL,options:.atomic)
    }
    func copy(of file: DriveFile,in folder: String) -> LocalCopy? { Self.find(file,records[file.id],in:folder) }
    // Checks the disk away from the main thread, because the save folder may be on a slow drive.
    func look(for files: [DriveFile],in folder: String) {
        let current = UUID(); looking = current
        let wanted = files.filter { !$0.isFolder && $0.downloadable }, records = records
        Task {
            let found = await Task.detached(priority:.userInitiated) { () -> [String:LocalCopy] in
                var found: [String:LocalCopy] = [:]
                for file in wanted { found[file.id] = Self.find(file,records[file.id],in:folder) }
                return found
            }.value
            if looking == current, copies != found { copies = found }
        }
    }
    // A file Zefi downloaded, wherever it was saved, or one with the same name and size in the save folder.
    nonisolated private static func find(_ file: DriveFile,_ record: LocalRecord?,in folder: String) -> LocalCopy? {
        if let record, FileManager.default.fileExists(atPath:record.path) {
            let same = record.md5 != nil && file.md5Checksum != nil ? record.md5 == file.md5Checksum : record.size == file.size && record.modified == file.modifiedTime
            return same ? .current(record.path) : .outdated(record.path)
        }
        let path = folder + "/" + safeName(file.name)
        guard let size = file.bytes, let found = try? FileManager.default.attributesOfItem(atPath:path), found[.type] as? FileAttributeType == .typeRegular, (found[.size] as? NSNumber)?.int64Value == size else { return nil }
        return .current(path)
    }
}
// Files someone asked for that are already here. Nothing is repeated until they choose.
struct RepeatRequest: Identifiable {
    let id = UUID()
    var files: [(file: DriveFile,base: URL,path: String)]
}
