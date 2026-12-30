import Foundation

// A simulated Drive that knows which folder each file is in.
final class MoveServer: @unchecked Sendable {
    private let lock = NSLock()
    private var parents: [String:String], changes: [URLRequest] = []
    var refuse: Set<String> = [], reason = "insufficientFilePermissions", busy = 0
    init(_ parents: [String:String]) { self.parents = parents }
    var places: [String:String] { lock.withLock { parents } }
    var sent: [URLRequest] { lock.withLock { changes } }
    func reply(_ request: URLRequest) -> StubReply {
        func json(_ value: Any,_ status: Int = 200) -> StubReply { StubReply(status:status,body:try! JSONSerialization.data(withJSONObject:value)) }
        let id = request.url!.lastPathComponent, query = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)!.queryItems ?? []
        if id == "about" { return json(["user":["emailAddress":"tester@example.com"]]) }
        return lock.withLock {
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            if id == "files" {
                let words = value("q")!.components(separatedBy:"'"), folder = words.count > 1 ? words[1] : "shared"
                return json(["files":parents.filter { $0.value == folder }.map { ["id":$0.key,"name":$0.key,"mimeType":"text/plain"] }])
            }
            if request.httpMethod == "PATCH" {
                changes.append(request)
                if busy > 0 { busy -= 1; return json(["error":["errors":[["reason":"userRateLimitExceeded"]]]],403) }
                if refuse.contains(id) { return json(["error":["message":"No","errors":[["reason":reason]]]],403) }
                guard value("removeParents") == parents[id] else { return json([:],400) }
                parents[id] = value("addParents"); return json(["id":id,"name":id,"mimeType":"text/plain"])
            }
            return json(parents[id].map { ["parents":[$0]] } ?? [:])
        }
    }
}
extension ReliabilityTests {
    private func mover(_ server: MoveServer,scope: String) async throws -> (MoveManager,BrowserModel,DriveService) {
        let vault = try signedIn()
        try vault.store.store("token",StoredToken(access:"access",refresh:"refresh",expiry:Date().addingTimeInterval(3600),clientID:clientA.client_id,scope:DriveService.readScope + " " + scope))
        StubProtocol.respond { server.reply($0) }
        let drive = service(vault), browser = BrowserModel(drive:drive); try await wait("account") { !drive.email.isEmpty }
        browser.reload(); try await wait("files") { !browser.loading && !browser.files.isEmpty }
        return (MoveManager(drive:drive,browser:browser),browser,drive)
    }
    private func folder(_ id: String,shared: Bool = false,open: Bool = true) -> DriveFile { DriveFile(id:id,name:id.capitalized,mimeType:"application/vnd.google-apps.folder",capabilities:.init(canAddChildren:open),shared:shared) }
    private func settled(_ moves: MoveManager) async throws { try await wait("move") { if case .moving = moves.notice { return false }; return true } }

    func moving() async throws {
        let names = (1...9).map { "f\($0)" }, server = MoveServer(Dictionary(uniqueKeysWithValues:names.map { ($0,"root") })); server.busy = 2
        let (moves,browser,_) = try await mover(server,scope:DriveService.moveScope), target = folder("target")
        moves.move(browser.files.filter { $0.id != "f9" },from:nil,to:target)
        try expect(browser.files.map(\.id) == ["f9"],"Moved files stayed on screen")
        try await settled(moves)
        try expect(names.dropLast().allSatisfy { server.places[$0] == "target" } && server.places["f9"] == "root","Files went to the wrong place")
        try expect(moves.notice == .moved("Moved 8 items to “Target”"),"The result was not reported: \(String(describing:moves.notice))")
        // A folder opened straight after a move shows the files, and nothing appears twice.
        browser.open(target); try await wait("folder") { browser.files.count == 8 }; browser.go(to:0); try await wait("root") { !browser.loading && browser.files.count == 1 }
        moves.undo(); try await settled(moves)
        try expect(names.allSatisfy { server.places[$0] == "root" } && browser.files.count == 9 && moves.last == nil,"Undo did not put everything back")
        print("PASS: moving takes files to the folder, survives Google's limits, and Undo puts them back")
    }
    func moveRules() async throws {
        let server = MoveServer(["a":"root","b":"root"])
        var (moves,browser,drive) = try await mover(server,scope:DriveService.moveScope), files = browser.files
        let inside = folder("inside"), locked = DriveFile(id:"x",name:"X",mimeType:"text/plain",capabilities:.init(canMoveItemWithinDrive:false))
        try expect(moves.accepts(files,from:nil,into:inside) && moves.accepts(files,from:inside,into:nil),"A normal move was refused")
        try expect(!moves.accepts(files,from:nil,into:nil) && !moves.accepts([inside],from:nil,into:inside) && !moves.accepts([],from:nil,into:inside),"A move onto itself was accepted")
        try expect(!moves.accepts(files,from:nil,into:folder("view",open:false)) && !moves.accepts([locked],from:nil,into:inside),"A move without permission was accepted")
        browser.place = .shared; try expect(!browser.canMoveFromHere && browser.nearby.isEmpty,"The Shared list offered moves"); browser.place = .drive
        // One refusal does not stop the rest, and that file comes back.
        try await wait("files") { !browser.loading }; server.refuse = ["b"]; moves.move(files,from:nil,to:inside); try await settled(moves)
        guard case .failed(let text) = moves.notice else { throw ZefiError(verbatim:"A refused move was not reported") }
        try expect(text == "1 of 2 items couldn’t be moved. You don’t have permission to move “b” there." && browser.files.map(\.id) == ["b"] && server.places == ["a":"inside","b":"root"],"A refused move went wrong: \(text)")
        // Sharing something private asks first, and nothing moves before the answer.
        server.refuse = []; let count = server.sent.count
        moves.move(browser.files,from:nil,to:folder("team",shared:true)); try expect(moves.asking?.shares == true && server.sent.count == count && browser.files.count == 1,"Sharing did not ask")
        moves.run(moves.asking!); try await settled(moves); try expect(server.places["b"] == "team","A confirmed move did not happen")
        // With only the upload permission, Zefi's own files move, and others ask for full access.
        let own = MoveServer(["mine":"root","old":"root"]); (moves,browser,drive) = try await mover(own,scope:DriveService.addScope); files = browser.files
        try expect(drive.canAdd && !drive.canMoveAnything,"Wrong permission")
        moves.move(files.filter { $0.id == "old" },from:nil,to:inside); try expect(moves.asking != nil && moves.needsAccess(moves.asking!) && own.sent.isEmpty,"Moving an existing file did not ask for access"); moves.asking = nil
        var mine = files.first { $0.id == "mine" }!; mine.isAppAuthorized = true
        moves.move([mine],from:nil,to:inside); try expect(moves.asking == nil,"Moving Zefi's own file asked for more access"); try await settled(moves); try expect(own.places["mine"] == "inside","Zefi's own file did not move")
        // Google may still refuse, and then full access can help.
        own.refuse = ["mine"]; own.reason = "appNotAuthorizedToFile"; moves.move([mine],from:inside,to:folder("other")); try await wait("question") { moves.asking != nil }
        try expect(moves.notice == nil,"A refusal showed twice")
        // Nothing continues for another account.
        let other = MoveRequest(files:[mine],source:inside,destination:nil,account:"someone@example.com"), before = own.sent.count
        moves.run(other); try expect(own.sent.count == before && moves.asking == nil,"A move continued for another account")
        try expect(own.sent.allSatisfy { $0.url!.host == "www.googleapis.com" },"A move left Google")
        print("PASS: moves are refused where they cannot work, and ask before sharing or using full access")
    }
}
