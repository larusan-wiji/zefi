import Foundation
import CryptoKit

// Release cases for the parts behind the screens. The names match Tests/RELEASE-TEST.md.
// Every case runs and reports, so one failure does not hide the next.
extension ReliabilityTests {
    static let folderType = "application/vnd.google-apps.folder"
    func item(_ id: String,_ name: String,_ type: String = "application/octet-stream",_ extra: [String:Any] = [:]) -> [String:Any] {
        var value: [String:Any] = ["id":id,"name":name,"mimeType":type]
        if !type.hasPrefix("application/vnd.google-apps") { value["size"] = "10" }
        return value.merging(extra) { $1 }
    }
    var ten: Data { Data("0123456789".utf8) }
    func content() -> StubReply { StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"10"],body:ten) }
    func query(_ request: URLRequest) -> String { request.url!.query?.removingPercentEncoding ?? "" }
    func ready(_ vault: MemoryVault? = nil) async throws -> DriveService {
        StubProtocol.respond { _ in self.about() }
        let drive = service(try vault ?? signedIn()); try await wait("account") { !drive.email.isEmpty }; return drive
    }

    func release() async throws {
        var failed: [String] = []
        func test(_ id: String,_ name: String,_ body: () async throws -> Void) async {
            do { try await body(); print("PASS: \(id) \(name)") } catch { failed.append(id); print("FAIL: \(id) \(name): \(error.localizedDescription)") }
        }
        await test("A1","first sign-in asks only to read, with PKCE, and refuses a forged reply",firstSignIn)
        await test("A2","an imported client must be a Desktop client and drops the old sign-in",importing)
        await test("A3","an expired access token refreshes and the download carries on",tokenRefresh)
        await test("A4","a revoked sign-in pauses the download and it finishes after signing in again",revokedSignIn)
        await test("D1","folder downloads keep their structure, across pages, and skip what cannot be saved",folderDownload)
        await test("D2","three files download at once, never more",threeAtOnce)
        await test("D3","empty files and files that were already complete finish",edgeSizes)
        await test("D4","a file changed in Drive is not joined to the old part",changedSource)
        await test("D5","a folder that cannot be written fails clearly and the rest carry on",unwritable)
        await test("D6","after a relaunch a paused download resumes to the same bytes",relaunch)
        await test("D7","a second copy never replaces the first, and duplicates are skipped",copies)
        await test("D8","removing deletes only the unfinished part, clearing keeps files",removing)
        await test("D9","unsafe and very long names stay inside the chosen folder",unsafeNames)
        await test("D10","a file and a folder with the same name both arrive",sameName)
        await test("D11","a folder of 3,000 files queues, pauses and resumes without freezing",largeFolder)
        await test("D14","1,000 small files finish without slowing the window",manySmallFiles)
        await test("D12","Resume All while signed out does not strand downloads",resumeSignedOut)
        await test("D13","showing a file that was moved or deleted says so",missingFile)
        await test("D15","folders show as a plain name, not a path",folderNames)
        await test("D16","Google Docs, Sheets and Slides save as Office files, alone and in folders, beside existing files",exports)
        await test("D17","a Google file too large to export says so and is not retried",exportTooLarge)
        await test("D18","an interrupted export starts again rather than joining parts",exportRestarts)
        await test("B1","links open in every Google form, and others are refused",links)
        await test("B2","a slow folder never replaces the one opened after it",staleListing)
        await test("B3","a folder that fails to load explains why and loads on retry",listingFailure)
        await test("U1","a folder of 3,000 files uploads, pauses and resumes without freezing",largeUpload)
        await test("U2","signing out stops uploads and says why",uploadSignOut)
        await test("S1","tokens stay out of the queue file and go only to Google",tokenPrivacy)
        if !failed.isEmpty { throw ZefiError(verbatim:"Release cases failed: " + failed.joined(separator:", ")) }
    }

    func firstSignIn() async throws {
        let vault = MemoryVault(); var opened: [URL] = []
        let drive = service(vault,bundled:clientA) { opened.append($0) }
        let bodies = Counter()
        StubProtocol.respond { request in
            if request.url!.host == "oauth2.googleapis.com" { bodies.next(); return self.json(["access_token":"n","refresh_token":"r","expires_in":3600,"scope":DriveService.readScope]) }
            return self.about()
        }
        drive.signIn(); try await wait("browser") { opened.count == 1 }
        let parts = URLComponents(url:opened[0],resolvingAgainstBaseURL:false)!
        func value(_ name: String) -> String { parts.queryItems?.first { $0.name == name }?.value ?? "" }
        try expect(parts.scheme == "https" && parts.host == "accounts.google.com","Wrong sign-in page")
        try expect(value("scope") == DriveService.readScope,"Asked for more than read access: \(value("scope"))")
        try expect(value("code_challenge_method") == "S256" && value("code_challenge").count == 43,"PKCE missing")
        try expect(value("redirect_uri").hasPrefix("http://127.0.0.1:"),"The reply does not stay on this Mac")
        _ = try? await URLSession.shared.data(from:URL(string:value("redirect_uri") + "?state=forged&code=stolen")!)
        try await Task.sleep(nanoseconds:150_000_000)
        try expect(!drive.connected && bodies.value == 0,"A forged reply was accepted")
        _ = try? await URLSession.shared.data(from:URL(string:value("redirect_uri") + "?state=" + value("state") + "&error=access_denied")!)
        try await wait("refusal") { !drive.signingIn }
        try expect(!drive.connected && drive.error != nil,"Refusing access was not reported")
        try expect(drive.error?.contains("access_denied") == false,"Refusing access shows a code instead of words: \(drive.error ?? "")")
    }
    func importing() async throws {
        let vault = try signedIn(), drive = try await ready(vault)
        let web = root.appendingPathComponent("web.json"), desktop = root.appendingPathComponent("desktop.json"), odd = root.appendingPathComponent("odd.json")
        try Data(#"{"web":{"client_id":"w.apps.googleusercontent.com","client_secret":"s"}}"#.utf8).write(to:web)
        try Data(#"{"installed":{"client_id":"new.apps.googleusercontent.com","client_secret":"s"}}"#.utf8).write(to:desktop)
        try Data(#"{"installed":{"client_id":"example.com","client_secret":"s"}}"#.utf8).write(to:odd)
        for file in [web,odd] {
            var refused = false; do { try drive.importClient(file) } catch { refused = true }
            try expect(refused && drive.connected && drive.client?.client_id == clientA.client_id,"\(file.lastPathComponent) was accepted or ended the session")
        }
        try drive.importClient(desktop)
        try expect(!drive.connected && vault.items["token"] == nil && drive.client?.client_id == "new.apps.googleusercontent.com","The old sign-in stayed with the new client")
        var refused = false; do { try service(vault,bundled:clientB).importClient(desktop) } catch { refused = true }
        try expect(refused,"A built-in client could be replaced")
    }
    func tokenRefresh() async throws {
        let drive = try await ready(), refreshes = Counter()
        StubProtocol.respond { request in
            if request.url!.host == "oauth2.googleapis.com" { refreshes.next(); return self.json(["access_token":"second","expires_in":3600]) }
            return request.value(forHTTPHeaderField:"Authorization") == "Bearer second" ? self.content() : StubReply(status:401)
        }
        let downloads = manager(drive,"refresh"); await downloads.enqueue([file("a.bin")])
        try await wait("finish") { [.completed,.failed].contains(downloads.jobs[0].status) }
        try expect(downloads.jobs[0].status == .completed && refreshes.value == 1,"\(downloads.jobs[0].status) after \(refreshes.value) refreshes")
    }
    func revokedSignIn() async throws {
        let vault = try signedIn(), drive = try await ready(vault)
        StubProtocol.respond { request in
            if request.url!.host == "oauth2.googleapis.com" { return self.json(["error":"invalid_grant"],status:400) }
            return StubReply(status:401)
        }
        let downloads = manager(drive,"revoked")
        let job = DownloadJob(file:file("a.bin"),path:downloads.directory + "/a.bin",status:.paused,total:10)
        try FileManager.default.createDirectory(at:job.partial.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("0123".utf8).write(to:job.partial); downloads.jobs = [job]; downloads.resume(job.id)
        try await wait("sign-out") { !drive.connected }
        try await wait("pause") { downloads.jobs[0].status == .paused }
        try expect(sizeOnDisk(downloads.jobs[0].partial) == 4 && drive.error != nil,"The part was lost or nothing was said")
        try vault.store.store("token",StoredToken(access:"again",refresh:"r2",expiry:Date().addingTimeInterval(3600),clientID:clientA.client_id))
        StubProtocol.respond { request in
            if self.query(request).contains("alt=media") { return StubReply(status:206,headers:["Content-Length":"6","Content-Range":"bytes 4-9/10"],body:Data("456789".utf8)) }
            return request.url!.path.hasSuffix("about") ? self.about() : self.json(self.item("file","a.bin"))
        }
        drive.token = vault.store.value("token",as:StoredToken.self)
        downloads.resume(downloads.jobs[0].id)
        try await wait("finish") { [.completed,.failed].contains(downloads.jobs[0].status) }
        try expect(downloads.jobs[0].status == .completed,downloads.jobs[0].error ?? "Did not finish")
        try expect(try Data(contentsOf:downloads.jobs[0].destination) == ten,"The finished file is wrong")
    }
    func folderDownload() async throws {
        let drive = try await ready(), keys = Counter()
        StubProtocol.respond { request in
            let query = self.query(request)
            if query.contains("alt=media") { return self.content() }
            if let reply = self.exported(request) { return reply }
            if query.contains("'top' in parents") {
                if request.value(forHTTPHeaderField:"X-Goog-Drive-Resource-Keys") == "top/key" { keys.next() }
                if !query.contains("pageToken=next") { return self.json(["nextPageToken":"next","files":[self.item("sub","Day 1",Self.folderType),self.item("one","one.bin")]]) }
                return self.json(["files":[self.item("two","two.bin"),self.item("doc","Notes","application/vnd.google-apps.document"),self.item("no","locked.bin","application/octet-stream",["capabilities":["canDownload":false]])]])
            }
            if query.contains("'sub' in parents") { return self.json(["files":[self.item("deep","deep.bin"),self.item("top","Loop",Self.folderType)]]) }
            return self.json(["files":[]])
        }
        let downloads = manager(drive,"folders")
        await downloads.enqueue([DriveFile(id:"top",name:"Trip",mimeType:Self.folderType,resourceKey:"key")])
        let base = downloads.directory
        try expect(Set(downloads.jobs.map { String($0.path.dropFirst(base.count)) }) == ["/Trip/Day 1/deep.bin","/Trip/one.bin","/Trip/two.bin","/Trip/Notes.docx"],"Wrong files: \(downloads.jobs.map(\.path))")
        try expect(keys.value == 2,"The shared folder's key was not sent with every page")
        try expect(downloads.recentJobs.count == 4 && downloads.toast?.contains("2 items skipped") == true,"Wrong summary: \(downloads.toast ?? "none")")
        try await wait("files") { downloads.jobs.allSatisfy { $0.status == .completed } }
        for job in downloads.jobs { try expect(try Data(contentsOf:job.destination) == (job.file.isNative ? exportBody("docx") : ten),"\(job.path) is wrong") }
    }
    func threeAtOnce() async throws {
        let drive = try await ready()
        // The connection stays open for 0.2 seconds, so transfers overlap.
        StubProtocol.respond { _ in StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"10"],body:Data("01234".utf8),error:URLError(.cannotParseResponse)) }
        let folder = root.appendingPathComponent("three")
        let downloads = DownloadManager(drive:drive,storeURL:folder.appendingPathComponent("queue.json"),protocolClasses:[StubProtocol.self]); downloads.directory = folder.path
        try expect(downloads.limit == 3,"The limit is \(downloads.limit)")
        await downloads.enqueue((1...9).map { file("\($0).bin",id:"\($0)") })
        var most = 0
        for _ in 0..<60 { most = max(most,downloads.jobs.filter { $0.status == .downloading }.count,downloads.activeCount); try await Task.sleep(nanoseconds:10_000_000) }
        downloads.pauseAll(); try await wait("stop") { downloads.activeCount == 0 }
        try expect(most == 3,"\(most) at once")
        try expect(downloads.jobs.allSatisfy { $0.status == .paused },"Pause All left something running")
    }
    func edgeSizes() async throws {
        let drive = try await ready()
        StubProtocol.respond { _ in StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"0"]) }
        var empty = file("empty.txt",id:"empty",size:0); empty.md5Checksum = "d41d8cd98f00b204e9800998ecf8427e"
        let downloads = manager(drive,"sizes"); await downloads.enqueue([empty])
        try await wait("empty file") { [.completed,.failed].contains(downloads.jobs[0].status) }
        try expect(downloads.jobs[0].status == .completed && FileManager.default.fileExists(atPath:downloads.jobs[0].path),downloads.jobs[0].error ?? "Empty file missing")
        // Everything arrived, but Zefi closed before the file was put in place.
        StubProtocol.respond { request in request.value(forHTTPHeaderField:"Range") == nil ? self.json(self.item("file","whole.bin")) : StubReply(status:416) }
        let whole = DownloadJob(file:file("whole.bin"),path:root.appendingPathComponent("sizes/whole.bin").path,status:.paused,total:10)
        try ten.write(to:whole.partial); downloads.jobs.append(whole); downloads.resume(whole.id)
        try await wait("whole file") { [.completed,.failed].contains(downloads.jobs[1].status) }
        try expect(downloads.jobs[1].status == .completed,downloads.jobs[1].error ?? "")
        try expect(try Data(contentsOf:whole.destination) == ten,"The complete file is wrong")
    }
    func changedSource() async throws {
        let drive = try await ready()
        StubProtocol.respond { _ in self.json(self.item("file","a.bin","application/octet-stream",["modifiedTime":"2026-12-20T10:00:00Z"])) }
        let downloads = manager(drive,"changed")
        var old = file("a.bin"); old.modifiedTime = "2026-12-01T10:00:00Z"
        let job = DownloadJob(file:old,path:root.appendingPathComponent("changed/a.bin").path,status:.paused,total:10)
        try FileManager.default.createDirectory(at:job.partial.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("0123".utf8).write(to:job.partial); downloads.jobs = [job]; downloads.resume(job.id)
        try await wait("refusal") { downloads.jobs[0].status == .failed }
        try expect(downloads.jobs[0].error?.contains("changed") == true && sizeOnDisk(job.partial) == 4 && !FileManager.default.fileExists(atPath:job.path),"Wrong result: \(downloads.jobs[0].error ?? "")")
    }
    func unwritable() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in self.content() }
        let locked = root.appendingPathComponent("locked"); try FileManager.default.createDirectory(at:locked,withIntermediateDirectories:true,attributes:[.posixPermissions:0o500])
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path) }
        let downloads = manager(drive,"unwritable"); let good = downloads.directory
        downloads.directory = locked.path; await downloads.enqueue([file("a.bin",id:"1")])
        downloads.directory = good; await downloads.enqueue([file("b.bin",id:"2")])
        try await wait("both") { downloads.jobs.allSatisfy { [.completed,.failed].contains($0.status) } }
        try expect(downloads.jobs[0].status == .failed && downloads.jobs[0].error?.isEmpty == false && downloads.jobs[1].status == .completed,"\(downloads.jobs.map(\.status))")
    }
    func relaunch() async throws {
        let drive = try await ready()
        StubProtocol.respond { _ in StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"10"],body:Data("01234".utf8),error:URLError(.networkConnectionLost)) }
        let first = manager(drive,"relaunch"); await first.enqueue([file("a.bin")])
        try await wait("part") { sizeOnDisk(first.jobs[0].partial) == 5 }
        first.pauseAll(); try await wait("stop") { first.activeCount == 0 }
        StubProtocol.respond { request in
            guard self.query(request).contains("alt=media") else { return self.json(self.item("file","a.bin")) }
            return request.value(forHTTPHeaderField:"Range") == "bytes=5-" ? StubReply(status:206,headers:["Content-Length":"5","Content-Range":"bytes 5-9/10"],body:Data("56789".utf8)) : StubReply(status:500)
        }
        let second = manager(drive,"relaunch")
        try expect(second.jobs.count == 1 && second.jobs[0].status == .paused && second.jobs[0].received == 5,"The queue did not come back")
        second.resumeAll(); try await wait("finish") { [.completed,.failed].contains(second.jobs[0].status) }
        try expect(try second.jobs[0].status == .completed && Data(contentsOf:second.jobs[0].destination) == ten,"The resumed file is wrong")
    }
    func copies() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"copies"); await downloads.enqueue([file("a.bin")])
        try await wait("first") { downloads.jobs[0].status == .completed }
        try Data("edited".utf8).write(to:downloads.jobs[0].destination)
        await downloads.enqueue([file("a.bin"),file("a.bin")]); try expect(downloads.jobs.count == 1 && downloads.repeats != nil,"A repeat did not ask"); downloads.downloadAgain(downloads.repeats!)
        try expect(downloads.jobs.count == 2,"A duplicate was queued")
        try await wait("second") { downloads.jobs[1].status == .completed }
        try expect(try Data(contentsOf:downloads.jobs[0].destination) == Data("edited".utf8) && downloads.jobs[1].path.hasSuffix("a (2).bin"),"The first copy was replaced")
    }
    func removing() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"removing"); await downloads.enqueue([file("done.bin",id:"1")])
        try await wait("done") { downloads.jobs[0].status == .completed }
        let part = DownloadJob(file:file("part.bin",id:"2"),path:downloads.directory + "/part.bin",status:.paused,received:4,total:10)
        try Data("0123".utf8).write(to:part.partial); downloads.jobs.append(part)
        let saved = downloads.jobs[0].destination
        downloads.remove(part.id); downloads.clearCompleted()
        try expect(downloads.jobs.isEmpty && !FileManager.default.fileExists(atPath:part.partial.path) && FileManager.default.fileExists(atPath:saved.path),"Wrong files left behind")
    }
    func unsafeNames() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"unsafe")
        let names = ["../../escape.bin","..","/etc/hosts","a:b.txt",".hidden","new\nline.txt",String(repeating:"写真",count:120) + ".jpg",String(repeating:"é",count:200) + ".txt",String(repeating:"한글",count:80) + ".txt","👩‍👩‍👧‍👦 family.mov","trailing. "]
        await downloads.enqueue(names.enumerated().map { file($1,id:"\($0)") })
        try expect(downloads.jobs.count == names.count,"Only \(downloads.jobs.count) were queued")
        try await wait("files") { downloads.jobs.allSatisfy { [.completed,.failed].contains($0.status) } }
        for job in downloads.jobs {
            try expect(job.status == .completed,"“\(job.file.name.prefix(20))” failed: \(job.error ?? "")")
            try expect(job.destination.deletingLastPathComponent().standardizedFileURL.path == URL(fileURLWithPath:downloads.directory).standardizedFileURL.path,"“\(job.file.name)” left the folder")
        }
    }
    func sameName() async throws {
        let drive = try await ready()
        StubProtocol.respond { request in
            let query = self.query(request)
            if query.contains("alt=media") { return self.content() }
            if query.contains("'top' in parents") { return self.json(["files":[self.item("sub","Album",Self.folderType),self.item("plain","Album")]]) }
            return self.json(["files":[self.item(query.contains("'sub2'") ? "inner2" : "inner","song.bin")]])
        }
        let downloads = manager(drive,"same-name")
        // The plain file is chosen first, so it lands before the folder of the same name.
        await downloads.enqueue([file("Album",id:"first"),DriveFile(id:"sub2",name:"Album",mimeType:Self.folderType),DriveFile(id:"top",name:"Top",mimeType:Self.folderType)])
        try await wait("files") { downloads.jobs.allSatisfy { [.completed,.failed].contains($0.status) } }
        try expect(downloads.jobs.count == 4 && downloads.jobs.allSatisfy { $0.status == .completed },"\(downloads.jobs.filter { $0.status == .failed }.map { "\($0.path.suffix(24)): \($0.error ?? "")" })")
    }
    func largeFolder() async throws {
        let drive = try await ready(), count = 3000
        StubProtocol.respond { request in
            if self.query(request).contains("alt=media") { return StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"10"],body:Data("0".utf8),error:URLError(.notConnectedToInternet)) }
            return self.json(["files":(0..<count).map { self.item("f\($0)","Photo \($0).jpg","image/jpeg") }])
        }
        let downloads = manager(drive,"large"); downloads.limit = 3
        func time(_ work: () async -> Void) async -> Double { let start = Date(); await work(); return Date().timeIntervalSince(start) }
        let queued = await time { await downloads.enqueue([DriveFile(id:"big",name:"Big",mimeType:Self.folderType)]) }
        try expect(downloads.jobs.count == count,"Queued \(downloads.jobs.count)")
        let paused = await time { downloads.pauseAll() }
        try await wait("stop") { downloads.activeCount == 0 }
        let resumed = await time { downloads.resumeAll() }
        downloads.pauseAll(); try await wait("stop") { downloads.activeCount == 0 }
        let times = String(format:"queue %.2f s, pause %.2f s, resume %.2f s",queued,paused,resumed)
        try expect(downloads.jobs.allSatisfy { $0.status == .paused },"Pause All left something running")
        try expect(queued < 2 && paused < 0.5 && resumed < 0.5,"The window would freeze: " + times)
        print("      3,000 files: " + times)
    }
    func manySmallFiles() async throws {
        let drive = try await ready(), count = 1000
        StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"small"); downloads.limit = 3
        await downloads.enqueue((0..<count).map { file("s\($0).bin",id:"s\($0)") })
        // Measures how long the main thread, which draws the window, is kept waiting.
        var longest = 0.0; let start = Date()
        while downloads.jobs.contains(where:{ $0.status != .completed }), Date().timeIntervalSince(start) < 60 {
            let before = Date(); try await Task.sleep(nanoseconds:5_000_000); longest = max(longest,Date().timeIntervalSince(before))
        }
        let total = Date().timeIntervalSince(start), text = String(format:"%.1f s, longest wait %.0f ms",total,longest*1000)
        try expect(downloads.jobs.allSatisfy { $0.status == .completed },"Not finished after " + text)
        print("      1,000 files: " + text)
        try expect(longest < 0.25 && total < 30,text)
    }
    func resumeSignedOut() async throws {
        let vault = try signedIn(), drive = try await ready(vault); StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"signed-out"); let saved = drive.token
        downloads.jobs = [DownloadJob(file:file("a.bin"),path:downloads.directory + "/a.bin",status:.paused,total:10)]
        drive.signOut(); downloads.resumeAll()
        try expect(downloads.jobs[0].status == .paused,"It shows as \(downloads.jobs[0].status.rawValue), but nothing can start it")
        drive.token = saved; downloads.resumeAll()
        try await wait("finish") { downloads.jobs[0].status == .completed }
    }
    func missingFile() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in self.content() }
        let downloads = manager(drive,"missing"); await downloads.enqueue([file("gone.bin")])
        try await wait("finish") { downloads.jobs[0].status == .completed }
        try FileManager.default.removeItem(at:downloads.jobs[0].destination); downloads.message = nil
        downloads.reveal(downloads.jobs[0])
        try expect(downloads.message?.contains("gone.bin") == true,"Nothing was said")
    }
    func folderNames() async throws {
        let home = NSHomeDirectory()
        for (path,name) in [(defaultFolder,"Downloads"),(defaultFolder + "/","Downloads"),(home + "/Downloads","Downloads"),(defaultFolder + "/Trip","Trip"),("/Volumes/Missing Disk/Movies","Movies")] {
            try expect(folderName(path) == name,"\(path.replacingOccurrences(of:home,with:"~")) shows as \(folderName(path))")
        }
    }
    func links() async throws {
        let drive = try await ready(); var asked: [(String,String?)] = []; let lock = NSLock()
        StubProtocol.respond { request in
            let id = request.url!.lastPathComponent; lock.withLock { asked.append((id,request.value(forHTTPHeaderField:"X-Goog-Drive-Resource-Keys"))) }
            return id == "missing1" ? self.driveError(404,"notFound") : self.json(self.item(id,"x"))
        }
        for link in ["https://drive.google.com/file/d/Ab_1-x/view?usp=sharing","https://drive.google.com/drive/folders/Ab_1-x","https://drive.google.com/drive/u/1/folders/Ab_1-x?usp=drive_link","https://drive.google.com/open?id=Ab_1-x","https://docs.google.com/document/d/Ab_1-x/edit#heading","  Ab_1-x \n","drive.google.com/file/d/Ab_1-x/view"] {
            do { let found = try await drive.resolve(link); try expect(found.id == "Ab_1-x","\(link) opened \(found.id)") }
            catch { throw ZefiError(verbatim:"\(link): \(error.localizedDescription)") }
        }
        let keyed = try await drive.resolve("https://drive.google.com/drive/folders/Ab_1-x?resourcekey=0-abc")
        try expect(keyed.resourceKey == "0-abc" && lock.withLock { asked.last?.1 } == "Ab_1-x/0-abc","The link's key was lost")
        let before = lock.withLock { asked.count }
        for link in ["https://example.com/file/d/Ab_1-x","https://drive.google.com.example.com/file/d/Ab_1-x","https://drive.google.com/drive/my-drive","../about","","a b"] {
            var refused = false; do { _ = try await drive.resolve(link) } catch { refused = true }
            try expect(refused,"“\(link)” was accepted")
        }
        try expect(lock.withLock { asked.count } == before,"A refused link was still sent to Google")
        do { _ = try await drive.resolve("missing1"); throw ZefiError(verbatim:"A missing file opened") }
        catch { try expect(!error.localizedDescription.contains("Simulated"),"A missing file shows Google's raw error: \(error.localizedDescription)") }
    }
    func staleListing() async throws {
        let drive = try await ready()
        StubProtocol.respond { request in
            let query = self.query(request)
            if query.contains("sharedWithMe") { Thread.sleep(forTimeInterval:0.3); return self.json(["files":[self.item("shared","Shared.bin")]]) }
            return self.json(["files":[self.item("mine","Mine.bin")]])
        }
        let browser = BrowserModel(drive:drive); browser.place = .shared; try await Task.sleep(nanoseconds:50_000_000); browser.place = .drive
        try await wait("files") { !browser.files.isEmpty }; try await Task.sleep(nanoseconds:500_000_000)
        try expect(browser.files.map(\.id) == ["mine"] && browser.title == "My Drive","The wrong folder is showing")
    }
    func listingFailure() async throws {
        let drive = try await ready(); StubProtocol.respond { _ in StubReply(error:URLError(.notConnectedToInternet)) }
        let browser = BrowserModel(drive:drive); browser.reload(fresh:true)
        try await wait("error") { browser.error != nil }; try expect(!browser.loading,"Still loading")
        StubProtocol.respond { _ in self.json(["files":[self.item("a","a.bin")]]) }
        browser.reload(fresh:true); try await wait("files") { browser.files.count == 1 && browser.error == nil }
    }
    func largeUpload() async throws {
        let folder = root.appendingPathComponent("large-upload"); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for n in 0..<3000 { try Data("x".utf8).write(to:folder.appendingPathComponent("\(n).txt")) }
        let server = UploadServer(); server.delay = 0.05; StubProtocol.respond { server.reply($0) }
        let uploads = UploadManager(drive:service(try allowed()))
        uploads.add([folder],to:nil); try await wait("list") { uploads.jobs.count == 3000 }
        var start = Date(); uploads.pauseAll(); let paused = Date().timeIntervalSince(start)
        try expect(UploadSummary(uploads.jobs).paused,"Something kept going")
        start = Date(); uploads.resumeAll(); let resumed = Date().timeIntervalSince(start)
        try expect(!UploadSummary(uploads.jobs).paused && uploads.unfinished > 2900,"Nothing resumed"); uploads.stopAll()
        let times = String(format:"pause %.2f s, resume %.2f s",paused,resumed); print("      3,000 uploads: " + times)
        try expect(paused < 0.3 && resumed < 0.3,"The window would freeze: " + times)
    }
    func uploadSignOut() async throws {
        let url = root.appendingPathComponent("leaving.bin"); try Data(count:300_000).write(to:url)
        let server = UploadServer(); server.delay = 0.05; StubProtocol.respond { server.reply($0) }
        let uploads = UploadManager(drive:service(try allowed()),chunk:64*1024)
        uploads.add([url,url],to:nil); try await wait("start") { uploads.jobs[0].sent > 0 }; uploads.stopAll()
        try await Task.sleep(nanoseconds:200_000_000)
        try expect(uploads.unfinished == 0 && uploads.jobs.allSatisfy { $0.status == .failed && $0.error?.contains("signed out") == true },"\(uploads.jobs.map(\.status))")
    }
    func tokenPrivacy() async throws {
        let vault = MemoryVault(); try vault.store.store("client",clientA)
        try vault.store.store("token",StoredToken(access:"SECRET-ACCESS",refresh:"SECRET-REFRESH",expiry:Date().addingTimeInterval(3600),clientID:clientA.client_id))
        let drive = try await ready(vault), outside = Counter()
        StubProtocol.respond { request in
            let host = request.url!.host ?? ""
            if request.value(forHTTPHeaderField:"Authorization") != nil, !(host == "www.googleapis.com" || host.hasSuffix(".googleusercontent.com")) || request.url!.scheme != "https" { outside.next() }
            if request.url!.absoluteString.contains("SECRET") { outside.next() }
            return self.content()
        }
        let downloads = manager(drive,"privacy")
        var one = file("a.bin"); one.thumbnailLink = "https://example.com/t=s220"
        await downloads.enqueue([one]); _ = await ThumbnailStore(drive:drive).image(one)
        try await wait("finish") { downloads.jobs[0].status == .completed }
        let queue = try String(contentsOf:root.appendingPathComponent("privacy/queue.json"),encoding:.utf8)
        try expect(!queue.contains("SECRET") && outside.value == 0,"A token left the Keychain or Google")
    }
}
