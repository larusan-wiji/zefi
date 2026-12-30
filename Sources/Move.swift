import Foundation

// Moves files and folders inside Drive. Google allows this for items Zefi added with the upload permission.
// Anything else needs full access, which is requested only when someone first moves such an item.
struct MoveRequest: Identifiable {
    let id = UUID()
    let files: [DriveFile]
    // Nil means My Drive.
    let source, destination: DriveFile?
    // The account that asked. Approving on Google's page may switch to another one, which must not continue this.
    let account: String
    var what: String { files.count == 1 ? "“\(files[0].name)”" : String(localized:"\(files.count) items") }
    var place: String { destination.map { "“\($0.name)”" } ?? Place.drive.title }
    // Dropping something private into a shared folder shows it to everyone who can open that folder.
    var shares: Bool { destination?.shared == true && files.contains { $0.shared != true } }
}
extension DriveService {
    // Returns the moved file and where it was, so the move can be undone. "root" is Google's name for My Drive.
    func move(_ file: DriveFile,to destination: String) async throws -> (file: DriveFile,parents: [String]) {
        struct Current: Decodable { var parents: [String]? }
        // Ask where it is now, because the list on screen may be old.
        let parents = try JSONDecoder().decode(Current.self,from:try await change(file.id,"GET",[.init(name:"fields",value:"parents")])).parents ?? []
        guard !parents.isEmpty else { throw ZefiError("Only its owner can move “\(file.name)”.") }
        guard parents != [destination] else { return (file,parents) }
        let data = try await change(file.id,"PATCH",[.init(name:"addParents",value:destination),.init(name:"removeParents",value:parents.joined(separator:",")),.init(name:"fields",value:Self.fileFields)],[:])
        return (try JSONDecoder().decode(DriveFile.self,from:data),parents)
    }
    nonisolated static func isRefusal(_ error: Error) -> Bool { [403,404].contains((error as? TransferError)?.status) && (error as? TransferError)?.retry == false }
    nonisolated static func explainMove(_ error: Error,_ file: DriveFile) -> String {
        if (error as? TransferError)?.reason == "teamDrivesFolderMoveInNotSupported" { return String(localized:"Google doesn’t let folders move from My Drive into a shared drive.") }
        return isRefusal(error) ? String(localized:"You don’t have permission to move “\(file.name)” there.") : error.localizedDescription
    }
}
@MainActor final class MoveManager: ObservableObject {
    // Where each moved file was, so Undo puts it back.
    struct Done { let request: MoveRequest; let parents: [String:[String]] }
    enum Notice: Equatable { case moving(String), moved(String), failed(String) }
    // What is being dragged from the files on screen, and the folder it came from.
    @Published private(set) var dragging: [DriveFile] = []
    private(set) var source: DriveFile?
    @Published var notice: Notice?
    // Waits for an answer: Google's permission, or a yes to sharing.
    @Published var asking: MoveRequest?
    @Published private(set) var last: Done?
    private let drive: DriveService, browser: BrowserModel
    private var dragCheck: Task<Void,Never>?
    private var generation = UUID()
    init(drive: DriveService,browser: BrowserModel) { self.drive = drive; self.browser = browser }

    // `released` says whether the mouse button is up. macOS does not report a cancelled drag, so this watches for it.
    func startDrag(_ files: [DriveFile],released: @escaping () -> Bool) {
        dragging = files; source = browser.folder
        dragCheck?.cancel()
        dragCheck = Task {
            while !Task.isCancelled, !released() { try? await Task.sleep(nanoseconds:100_000_000) }
            // A drop is delivered just after the button comes up.
            try? await Task.sleep(nanoseconds:800_000_000)
            if !Task.isCancelled { dragging = [] }
        }
    }
    func endDrag() { dragCheck?.cancel(); dragging = [] }
    // Whether these can go into that folder. The final answer is always Google's.
    func accepts(_ files: [DriveFile],from source: DriveFile?,into folder: DriveFile?) -> Bool {
        guard !files.isEmpty, source?.id != folder?.id, browser.allowsAdding(folder) else { return false }
        return !files.contains { $0.id == folder?.id || (drive.canMoveAnything && $0.capabilities?.canMoveItemWithinDrive == false) }
    }
    func move(_ files: [DriveFile],from source: DriveFile?,to folder: DriveFile?) {
        guard drive.connected, accepts(files,from:source,into:folder) else { return }
        let request = MoveRequest(files:files,source:source,destination:folder,account:drive.email)
        if needsAccess(request) || request.shares { asking = request } else { run(request) }
    }
    func needsAccess(_ request: MoveRequest) -> Bool { !drive.canChange(request.files) }
    func run(_ request: MoveRequest) {
        asking = nil
        guard drive.connected, request.account == drive.email else { return }
        perform(request,name:String(localized:"Moving \(request.what) to \(request.place)…")) { _ in request.destination?.id ?? "root" }
    }
    func undo() {
        guard let done = last, drive.connected, done.request.account == drive.email else { return }
        last = nil
        let back = MoveRequest(files:done.request.files,source:done.request.destination,destination:done.request.source,account:done.request.account)
        perform(back,name:String(localized:"Moving \(back.what) back…"),undoing:true) { done.parents[$0.id]?.first ?? "root" }
    }
    func forget() { generation = UUID(); endDrag(); last = nil; notice = nil; asking = nil }
    private func perform(_ request: MoveRequest,name: String,undoing: Bool = false,to parent: @escaping (DriveFile) -> String) {
        let current = generation
        notice = .moving(name); if !undoing { last = nil }
        // The files leave the screen at once, and return if Google refuses.
        browser.take(request.files,from:request.source)
        Task {
            var moved: [DriveFile] = [], parents: [String:[String]] = [:], refused: [(DriveFile,Error)] = []
            // A few at a time: quick for many files, without reaching Google's limits.
            await withTaskGroup(of:(DriveFile,Result<(file: DriveFile,parents: [String]),Error>).self) { group in
                var waiting = request.files[...]
                func next() {
                    guard let file = waiting.popFirst() else { return }
                    group.addTask { @MainActor [drive] in do { return (file,.success(try await drive.move(file,to:parent(file)))) } catch { return (file,.failure(error)) } }
                }
                for _ in 0..<4 { next() }
                while let (file,result) = await group.next() {
                    switch result {
                    case .success(let value): moved.append(value.file); parents[file.id] = value.parents
                    case .failure(let error): refused.append((file,error))
                    }
                    next()
                }
            }
            guard generation == current else { return }
            browser.put(moved,into:request.destination)
            if !refused.isEmpty { browser.put(refused.map(\.0),into:request.source) }
            if !moved.isEmpty, !undoing { last = Done(request:MoveRequest(files:moved,source:request.source,destination:request.destination,account:request.account),parents:parents) }
            guard let first = refused.first else {
                notice = .moved(undoing ? String(localized:"Moved \(request.what) back") : String(localized:"Moved \(request.what) to \(request.place)")); return
            }
            // Items Zefi added can still sit in folders that only full access may change.
            if !undoing, !drive.canMoveAnything, refused.allSatisfy({ DriveService.isRefusal($0.1) }) {
                notice = nil; asking = MoveRequest(files:refused.map(\.0),source:request.source,destination:request.destination,account:request.account); return
            }
            notice = .failed((request.files.count > 1 ? String(localized:"\(refused.count) of \(request.files.count) items couldn’t be moved.") + " " : "") + DriveService.explainMove(first.1,first.0))
        }
    }
}
