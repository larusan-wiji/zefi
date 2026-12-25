import Foundation
import CryptoKit

// A simulated Google upload server that keeps the bytes it receives.
final class UploadServer: @unchecked Sendable {
    private let lock = NSLock()
    // Each upload has its own session, as at Google. `received` is the latest one.
    private var sessions: [Int:(data: Data,total: Int)] = [:], requests: [URLRequest] = [], details: [[String:Any]] = [], starts = 0, puts = 0
    var total = 0, delay = 0.0, loseFolderReply = false
    private var made = 0
    var dropAt: Set<Int> = [], expireAt: Int?, damaged = false, address = "https://www.googleapis.com/upload/drive/v3/files?upload_id=test", refusal: StubReply?
    func body(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating:0,count:65536)
        while true { let n = stream.read(&buffer,maxLength:buffer.count); if n <= 0 { return data }; data.append(buffer,count:n) }
    }
    var received: Data { lock.withLock { sessions[starts]?.data ?? Data() } }
    func received(_ session: Int) -> Data { lock.withLock { sessions[session]?.data ?? Data() } }
    var startCount: Int { lock.withLock { starts } }
    var sent: [URLRequest] { lock.withLock { requests } }
    var created: [[String:Any]] { lock.withLock { details } }
    func reply(_ request: URLRequest) -> StubReply {
        if request.url!.path.hasSuffix("about") { return StubReply(body:Data(#"{"user":{"emailAddress":"tester@example.com"}}"#.utf8)) }
        if request.httpMethod == "GET" {
            return lock.withLock {
                requests.append(request)
                if request.url!.path.hasSuffix("generateIds") { made += 1; return StubReply(body:Data("{\"ids\":[\"id-\(made)\"]}".utf8)) }
                guard let found = details.first(where:{$0["id"] as? String == request.url!.lastPathComponent}) else { return StubReply(status:404) }
                return StubReply(body:try! JSONSerialization.data(withJSONObject:["id":found["id"]!,"name":found["name"]!,"mimeType":found["mimeType"]!]))
            }
        }
        let content = body(request); Thread.sleep(forTimeInterval:delay)
        return lock.withLock {
            requests.append(request)
            if request.httpMethod == "POST" {
                if let refusal { return refusal }
                let detail = (try? JSONSerialization.jsonObject(with:content)) as? [String:Any] ?? [:]
                if let id = detail["id"] as? String, details.contains(where:{$0["id"] as? String == id}) { return StubReply(status:409) }
                details.append(detail)
                if let size = request.value(forHTTPHeaderField:"X-Upload-Content-Length").flatMap(Int.init) { total = size }
                if loseFolderReply, detail["mimeType"] != nil { loseFolderReply = false; return StubReply(error:URLError(.networkConnectionLost)) }
                if request.url!.path.hasPrefix("/upload/") { starts += 1; sessions[starts] = (Data(),total); return StubReply(headers:["Location":address + "&session=\(starts)"]) }
                return StubReply(body:try! JSONSerialization.data(withJSONObject:["id":detail["id"] ?? "new-folder","name":detail["name"]!,"mimeType":detail["mimeType"]!]))
            }
            puts += 1
            if puts == expireAt { return StubReply(status:410) }
            let session = Int(request.url!.query!.components(separatedBy:"session=").last!)!
            var (stored,total) = sessions[session]!; defer { sessions[session] = (stored,total) }
            let range = request.value(forHTTPHeaderField:"Content-Range")!
            if !range.hasPrefix("bytes */") {
                let start = Int(range.dropFirst(6).split(separator:"-")[0])!
                guard start == stored.count else { return StubReply(status:400) }
                // A dropped connection may still have delivered part of the data.
                if dropAt.contains(puts) { stored.append(content.prefix(content.count/2)); return StubReply(error:URLError(.networkConnectionLost)) }
                stored.append(content)
            }
            guard stored.count == total else { return StubReply(status:308,headers:stored.isEmpty ? [:] : ["Range":"bytes=0-\(stored.count-1)"]) }
            let sum = Insecure.MD5.hash(data:damaged ? Data("x".utf8) : stored).map { String(format:"%02x",$0) }.joined()
            return StubReply(body:try! JSONSerialization.data(withJSONObject:["id":"uploaded","name":"file","mimeType":"video/mp4","size":String(total),"md5Checksum":sum]))
        }
    }
}
extension ReliabilityTests {
    func allowed() throws -> MemoryVault {
        let vault = try signedIn()
        try vault.store.store("token",StoredToken(access:"access",refresh:"refresh",expiry:Date().addingTimeInterval(3600),clientID:clientA.client_id,scope:DriveService.readScope + " " + DriveService.addScope))
        return vault
    }
    private func upload(_ content: Data,_ name: String,_ server: UploadServer,folder: DriveFile? = nil) throws -> (UploadManager,URL) {
        let directory = root.appendingPathComponent("uploads"); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let url = directory.appendingPathComponent(name); try content.write(to:url)
        server.total = content.count
        StubProtocol.respond { server.reply($0) }
        let uploads = UploadManager(drive:service(try allowed()),chunk:64 * 1024)
        uploads.add([url],to:folder); return (uploads,url)
    }
    func uploadPermission() async throws {
        StubProtocol.respond { _ in self.about() }
        try expect(!service(try signedIn()).canAdd,"An older read-only sign-in may add files")
        try expect(service(try allowed()).canAdd,"The add permission was not recognised")
        // Adding is offered in My Drive and in folders that allow it, not in the Shared list or view-only folders.
        let browser = BrowserModel(drive:service(try allowed()))
        func shared(_ allowed: Bool) -> DriveFile { DriveFile(id:"s",name:"S",mimeType:"application/vnd.google-apps.folder",capabilities:.init(canAddChildren:allowed)) }
        try expect(browser.canAddHere,"My Drive refused files"); browser.place = .shared
        try expect(!browser.canAddHere,"Shared offered to add files"); browser.open(shared(true))
        try expect(browser.canAddHere,"An editable shared folder refused files"); browser.back(); browser.open(shared(false))
        try expect(!browser.canAddHere,"A view-only folder offered to add files"); browser.signedOut()
        // Refreshing keeps the permission even when Google does not repeat it.
        let vault = try allowed(); let drive = service(vault)
        StubProtocol.respond { $0.url!.host == "oauth2.googleapis.com" ? self.json(["access_token":"new","expires_in":3600]) : self.about() }
        _ = try await drive.accessToken(force:true)
        try expect(drive.canAdd && vault.store.value("token",as:StoredToken.self)?.scope?.contains(DriveService.addScope) == true,"Refreshing lost the add permission")
        // Signing in asks for reading only; adding asks for exactly one more permission.
        for (access,expected) in [(DriveService.Access.read,DriveService.readScope),(.add,DriveService.readScope + " " + DriveService.addScope),(.move,DriveService.readScope + " " + DriveService.moveScope)] {
            var opened: URL?
            let fresh = service(MemoryVault(),bundled:clientA) { opened = $0 }
            fresh.signIn(access); try await wait("browser") { opened != nil }
            let scope = URLComponents(url:opened!,resolvingAgainstBaseURL:false)!.queryItems!.first { $0.name == "scope" }!.value
            fresh.cancelSignIn(); try expect(scope == expected,"Wrong permission requested")
        }
        print("PASS: adding files needs its own permission, requested only when used")
    }
    func uploadTransfers() async throws {
        let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded:$0 &* 31 &+ $0/257) })
        let folder = DriveFile(id:"parent",name:"Parent",mimeType:"application/vnd.google-apps.folder")
        let server = UploadServer(); server.dropAt = [2,4]
        let (uploads,_) = try upload(content,"clip.mp4",server,folder:folder)
        var finished = 0; uploads.finished = { _ in finished += 1 }
        try await wait("upload") { uploads.unfinished == 0 }
        try expect(uploads.jobs[0].status == .completed && finished == 1,"Upload failed: \(uploads.jobs[0].error ?? "")")
        try expect(server.received == content && server.startCount == 1,"A dropped upload did not continue with the original bytes")
        try expect(server.created[0]["parents"] as? [String] == ["parent"] && server.created[0]["name"] as? String == "clip.mp4","Upload went to the wrong place")
        try expect(uploads.showing,"New uploads did not open the panel"); uploads.hide()
        try expect(uploads.jobs.isEmpty,"Closing the panel kept a history")
        let empty = UploadServer(); let (none,_) = try upload(Data(),"empty.txt",empty)
        try await wait("empty upload") { none.unfinished == 0 }
        try expect(none.jobs[0].status == .completed && empty.created[0]["parents"] == nil,"Empty file or My Drive upload failed: \(none.jobs[0].error ?? "")")
        let expired = UploadServer(); expired.expireAt = 2
        let (again,_) = try upload(content,"expired.mp4",expired)
        try await wait("expired upload") { again.unfinished == 0 }
        try expect(again.jobs[0].status == .completed && expired.received == content && expired.startCount == 2,"An expired upload did not start again")
        // Pausing sends nothing more, lets other uploads continue, and resuming keeps what Google already has.
        let long = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded:$0 &* 13 &+ $0/509) })
        let held = UploadServer(); held.delay = 0.03
        let (paused,_) = try upload(long,"paused.mp4",held); let id = paused.jobs[0].id
        try await wait("first pieces") { paused.jobs[0].sent > 0 }
        paused.pause(id); try await Task.sleep(nanoseconds:150_000_000)
        let kept = held.received.count, requests = held.sent.count; try await Task.sleep(nanoseconds:150_000_000)
        try expect(paused.jobs[0].status == .paused && held.sent.count == requests && kept > 0 && kept < long.count,"A paused upload kept sending")
        paused.resume(id); try await wait("resumed upload") { paused.unfinished == 0 }
        try expect(paused.jobs[0].status == .completed && held.received == long && held.startCount == 1,"Resuming started again or damaged the file: \(paused.jobs[0].error ?? "")")
        let several = UploadServer(); several.delay = 0.03
        let (all,url) = try upload(long,"several.mp4",several); all.add([url,url],to:nil)
        try await wait("first of several") { all.jobs[0].sent > 0 }
        all.pauseAll(); let starts = several.startCount; try await Task.sleep(nanoseconds:150_000_000)
        try expect(all.jobs.allSatisfy { $0.status == .paused } && several.startCount == starts,"Pausing all started another upload")
        for job in all.jobs { all.resume(job.id) }
        try await wait("all resumed") { all.unfinished == 0 }
        try expect(all.jobs.allSatisfy { $0.status == .completed } && several.startCount == 3,"Resuming all did not finish every upload")
        print("PASS: paused uploads stop and resume from the same point")
        print("PASS: uploads continue after dropped connections and match the original")
    }
    func uploadFolders() async throws {
        let top = root.appendingPathComponent("Trip"), files = FileManager.default
        for name in ["Day 1/Photos","Empty"] { try files.createDirectory(at:top.appendingPathComponent(name),withIntermediateDirectories:true) }
        for name in ["a.txt",".DS_Store","Day 1/b.txt","Day 1/Photos/c.txt"] { try Data(name.utf8).write(to:top.appendingPathComponent(name)) }
        try files.createSymbolicLink(at:top.appendingPathComponent("link"),withDestinationURL:top)
        // The reply for the first folder is lost, although Drive made it.
        let server = UploadServer(); server.loseFolderReply = true; StubProtocol.respond { server.reply($0) }
        let uploads = UploadManager(drive:service(try allowed()),chunk:64 * 1024)
        uploads.add([top],to:DriveFile(id:"parent",name:"Parent",mimeType:"application/vnd.google-apps.folder"))
        try await wait("folder upload") { !uploads.jobs.isEmpty && uploads.unfinished == 0 }
        let made = server.created, ids = Dictionary(uniqueKeysWithValues:made.compactMap { item in (item["id"] as? String).map { ($0,item["name"] as! String) } })
        let places = Dictionary(uniqueKeysWithValues:made.map { ($0["name"] as! String,($0["parents"] as! [String])[0]) }).mapValues { ids[$0] ?? $0 }
        try expect(places == ["Trip":"parent","a.txt":"Trip","Day 1":"Trip","Empty":"Trip","b.txt":"Day 1","Photos":"Day 1","c.txt":"Photos"],"Folder structure changed: \(places)")
        let failed = uploads.jobs.filter { $0.status != .completed }
        try expect(failed.map(\.name) == ["link"],"Unexpected folder results: \(failed.map { $0.name + ": " + ($0.error ?? "") })")
        print("PASS: folder uploads keep their structure and create each folder once")
    }
    // What the panel says and the order it shows, for every mix of states.
    func uploadSummary() throws {
        func job(_ name: String,_ status: UploadStatus,_ sent: Int64 = 0,of total: Int64 = 100,speed: Double = 0) -> UploadJob {
            var job = UploadJob(url:URL(fileURLWithPath:"/" + name),folder:nil,total:total); job.status = status; job.sent = sent; job.speed = speed; return job
        }
        func names(_ jobs: [UploadJob]) -> [String] { jobs.map(\.name) }
        let mixed = UploadSummary([job("done1",.completed,100),job("broken",.failed,40),job("done2",.completed,100),job("now",.uploading,50,speed:10),job("next1",.waiting),job("next2",.waiting)])
        try expect(names(mixed.attention) == ["broken","now"] && names(mixed.waiting) == ["next1","next2"] && names(mixed.added) == ["done2","done1"],"Wrong panel order")
        try expect(mixed.title == "Uploading 3 items" && mixed.amount == "\(bytes(250)) of \(bytes(500))","Wrong title: \(mixed.title)")
        try expect(mixed.progress == 0.5,"A failed file changed the total progress: \(mixed.progress)")
        try expect(mixed.seconds == 25,"Wrong time left: \(String(describing:mixed.seconds))")
        let part = UploadSummary([job("now",.uploading,50,speed:10),job("held",.paused,20)])
        try expect(!part.paused && part.seconds == 5,"A paused file counted towards the time left")
        let paused = UploadSummary([job("a",.paused,30),job("b",.paused),job("c",.failed)])
        try expect(paused.paused && paused.title == "Paused" && paused.seconds == nil && paused.progress == 0.15,"Wrong paused summary")
        try expect(UploadSummary([job("a",.uploading)]).title == "Uploading 1 item" && UploadSummary([job("a",.uploading)]).seconds == nil,"Wrong summary before the first bytes")
        try expect(UploadSummary([job("a",.retrying,10)]).title == "Uploading 1 item","A retry was not shown as uploading")
        let done = UploadSummary([job("a",.completed,100),job("b",.completed,100)])
        try expect(done.title == "All done" && done.progress == 1 && !done.paused,"Wrong finished summary")
        let failed = UploadSummary([job("a",.completed,100),job("b",.failed)])
        try expect(failed.title == "1 item not added","Wrong failed summary")
        // Empty files and folders have no size.
        try expect(UploadSummary([job("empty",.uploading,of:0)]).progress == 0 && UploadSummary([]).progress == 0,"An empty file broke the progress")
        print("PASS: the upload panel sums up progress, time left, order and results")
    }
    func uploadPanel() async throws {
        let directory = root.appendingPathComponent("panel"); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let files = try ["1.bin","2.bin","3.bin"].map { name -> URL in let url = directory.appendingPathComponent(name); try Data(repeating:5,count:400_000).write(to:url); return url }
        let missing = directory.appendingPathComponent("missing.bin")
        let server = UploadServer(); server.delay = 0.03; StubProtocol.respond { server.reply($0) }
        let uploads = UploadManager(drive:service(try allowed()),chunk:64 * 1024)
        try expect(!uploads.showing,"The panel was open before anything was added")
        uploads.add(files + [missing],to:nil)
        try expect(uploads.showing && uploads.jobs.count == 4 && uploads.unfinished == 3,"The panel did not open with every file")
        try await wait("first bytes") { uploads.jobs[0].sent > 0 }
        try expect(uploads.jobs[1].status == .waiting,"More than one file uploaded at once")
        // Pause all, then resume all.
        uploads.pauseAll(); try expect(UploadSummary(uploads.jobs).paused,"Pause left something running")
        let held = uploads.jobs.map(\.sent); try await Task.sleep(nanoseconds:250_000_000)
        try expect(uploads.jobs.map(\.sent) == held && uploads.jobs[1].status == .paused,"A paused upload moved on")
        for job in UploadSummary(uploads.jobs).open { uploads.resume(job.id) }
        try expect(!UploadSummary(uploads.jobs).paused,"Resume did nothing")
        // Pausing one lets the next one go; cancelling removes only that one.
        try await wait("resumed bytes") { uploads.jobs[0].status == .uploading }
        uploads.pause(uploads.jobs[0].id); try await wait("next file") { uploads.jobs[1].status == .uploading }
        uploads.remove(uploads.jobs[2].id); try expect(uploads.jobs.map(\.name) == ["1.bin","2.bin","missing.bin"],"Cancel removed the wrong file")
        // Closing forgets failed files, keeps the rest going and reopens with them.
        uploads.hide(); try expect(!uploads.showing && uploads.jobs.map(\.name) == ["1.bin","2.bin"],"Closing lost an unfinished upload")
        try await wait("upload behind a closed panel") { uploads.jobs.map(\.name) == ["1.bin"] }
        try expect(!uploads.showing,"A finished upload opened the panel")
        uploads.show(); uploads.resume(uploads.jobs[0].id); try await wait("last upload") { uploads.unfinished == 0 }
        try expect(uploads.showing && uploads.jobs[0].status == .completed && UploadSummary(uploads.jobs).title == "All done","The open panel lost its result: \(uploads.jobs[0].error ?? "")")
        try expect(server.startCount == 2 && (1...2).allSatisfy { server.received($0).count == 400_000 },"A paused upload started over")
        uploads.hide(); try expect(uploads.jobs.isEmpty,"Closing kept a history")
        // A failure while closed brings the panel back; Try Again then works.
        let bad = UploadServer(); bad.delay = 0.03; bad.damaged = true; StubProtocol.respond { bad.reply($0) }
        uploads.add([files[0]],to:nil); uploads.hide(); try await wait("failure") { uploads.unfinished == 0 }
        try expect(uploads.showing && uploads.jobs.first?.status == .failed,"A failure stayed hidden")
        let good = UploadServer(); StubProtocol.respond { good.reply($0) }
        uploads.resume(uploads.jobs[0].id); try await wait("second try") { uploads.unfinished == 0 }
        try expect(uploads.jobs[0].status == .completed && uploads.jobs[0].error == nil,"Try Again failed: \(uploads.jobs[0].error ?? "")")
        print("PASS: the upload panel opens, pauses, resumes, cancels, closes and reopens correctly")
    }
    func uploadProblems() async throws {
        let content = Data(repeating:7,count:200_000)
        let bad = UploadServer(); bad.damaged = true
        let (damaged,_) = try upload(content,"damaged.bin",bad)
        try await wait("damaged upload") { damaged.unfinished == 0 }
        try expect(damaged.jobs[0].status == .failed,"A damaged copy was accepted")
        // The access token must never follow an address outside Google.
        let elsewhere = UploadServer(); elsewhere.address = "https://example.com/upload?a=b"
        let (refused,_) = try upload(content,"elsewhere.bin",elsewhere)
        try await wait("unexpected address") { refused.unfinished == 0 }
        try expect(refused.jobs[0].status == .failed && elsewhere.sent.allSatisfy { $0.url!.host == "www.googleapis.com" },"The upload left Google")
        let denied = UploadServer(); denied.refusal = driveError(403,"appNotAuthorizedToFile")
        let (blocked,_) = try upload(content,"blocked.bin",denied,folder:DriveFile(id:"p",name:"P",mimeType:"application/vnd.google-apps.folder"))
        try await wait("refused folder") { blocked.unfinished == 0 }
        try expect(blocked.jobs[0].error?.contains("permission to add files") == true,"Refusal not explained")
        let slow = UploadServer(); slow.dropAt = Set(1...500)
        let (cancelled,_) = try upload(content,"cancelled.bin",slow)
        try await wait("first bytes") { slow.sent.count > 1 }
        cancelled.remove(cancelled.jobs[0].id); try await Task.sleep(nanoseconds:100_000_000)
        let count = slow.sent.count; try await Task.sleep(nanoseconds:100_000_000)
        try expect(cancelled.jobs.isEmpty && slow.sent.count == count,"A cancelled upload kept sending")
        let made = UploadServer(); StubProtocol.respond { made.reply($0) }
        let created = try await service(try allowed()).createFolder("Photos",in:nil)
        try expect(created.isFolder && created.name == "Photos" && made.created.count == 1,"Folder not created once")
        print("PASS: damaged, refused and cancelled uploads stop safely, folders are created once")
    }
}
