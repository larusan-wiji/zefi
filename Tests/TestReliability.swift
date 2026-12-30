import AppKit

// Simulated Google endpoints. These tests use an in-memory credential store and
// a temporary queue: they never touch the real Keychain, queue or a Google account.
struct StubReply { var status = 200; var headers: [String:String] = [:]; var body = Data(); var error: URLError? = nil }
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: (URLRequest) -> StubReply = { _ in StubReply(status:500) }
    static func respond(_ value: @escaping (URLRequest) -> StubReply) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.lock.withLock { Self.handler(request) }
        if let error = reply.error, reply.body.isEmpty { client?.urlProtocol(self,didFailWithError:error); return }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:reply.status,httpVersion:"HTTP/1.1",headerFields:reply.headers)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:reply.body)
        if let error = reply.error {
            DispatchQueue.global().asyncAfter(deadline:.now()+0.2) { [self] in client?.urlProtocol(self,didFailWithError:error) }
        } else { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {}
}
final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    @discardableResult func next() -> Int { lock.withLock { n += 1; return n } }
    var value: Int { lock.withLock { n } }
}
@MainActor final class MemoryVault {
    var items: [String:Data] = [:]
    var failing: Set<String> = []
    var store: CredentialStore {
        CredentialStore(load:{ key in MainActor.assumeIsolated { self.items[key] } },
                        save:{ key,data in try MainActor.assumeIsolated { if self.failing.contains(key) { throw ZefiError(verbatim:"Simulated Keychain failure") }; self.items[key] = data } },
                        remove:{ key in MainActor.assumeIsolated { self.items[key] = nil } })
    }
}
@MainActor struct ReliabilityTests {
    let root: URL
    let clientA = OAuthClient(client_id:"a.apps.googleusercontent.com",client_secret:"test")
    let clientB = OAuthClient(client_id:"b.apps.googleusercontent.com",client_secret:"test")
    func expect(_ condition: Bool,_ message: String) throws { if !condition { throw ZefiError(verbatim:message) } }
    func wait(_ what: String,_ condition: () -> Bool) async throws {
        for _ in 0..<1000 { if condition() { return }; try await Task.sleep(nanoseconds:10_000_000) }
        throw ZefiError(verbatim:"Timed out waiting for: " + what)
    }
    func json(_ value: Any,status: Int = 200) -> StubReply { StubReply(status:status,body:try! JSONSerialization.data(withJSONObject:value)) }
    func driveError(_ status: Int,_ reason: String) -> StubReply { json(["error":["code":status,"message":"Simulated","errors":[["reason":reason]]]],status:status) }
    func service(_ vault: MemoryVault,bundled: OAuthClient? = nil,openURL: @escaping (URL) -> Void = { _ in }) -> DriveService {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        return DriveService(credentials:vault.store,session:URLSession(configuration:config),bundled:bundled,openURL:openURL,retryDelay:{ _ in 0.01 })
    }
    func signedIn(expired: Bool = false) throws -> MemoryVault {
        let vault = MemoryVault()
        try vault.store.store("client",clientA)
        try vault.store.store("token",StoredToken(access:"access",refresh:"refresh",expiry:Date().addingTimeInterval(expired ? -10 : 3600),clientID:clientA.client_id))
        return vault
    }
    func manager(_ drive: DriveService,_ name: String) -> DownloadManager {
        let folder = root.appendingPathComponent(name)
        let result = DownloadManager(drive:drive,storeURL:folder.appendingPathComponent("queue.json"),protocolClasses:[StubProtocol.self])
        result.directory = folder.appendingPathComponent("files").path; result.limit = 1
        return result
    }
    func file(_ name: String,id: String = "file",size: Int = 10) -> DriveFile { DriveFile(id:id,name:name,mimeType:"application/octet-stream",size:String(size)) }
    func about() -> StubReply { json(["user":["emailAddress":"tester@example.com"]]) }

    func accountDetails() async throws {
        let picture = NSImage(size:NSSize(width:8,height:8),flipped:false) { NSColor.red.setFill(); $0.fill(); return true }
        let png = NSBitmapImageRep(data:picture.tiffRepresentation!)!.representation(using:.png,properties:[:])!
        let photos = Counter(), leaks = Counter(), others = Counter()
        func respond(_ link: String) {
            StubProtocol.respond { request in
                if request.url!.host == "www.googleapis.com" { return self.json(["user":["displayName":"Test Person","emailAddress":"tester@example.com","photoLink":link],"storageQuota":["limit":"2199023255552","usage":"1073741824"]]) }
                if request.url!.host != "lh3.googleusercontent.com" { others.next() }
                photos.next(); if request.value(forHTTPHeaderField:"Authorization") != nil { leaks.next() }
                return StubReply(body:png)
            }
        }
        respond("https://lh3.googleusercontent.com/a/photo=s64")
        let drive = service(try signedIn())
        try await wait("profile photo") { drive.photo != nil }
        try expect(drive.name == "Test Person" && drive.email == "tester@example.com","Account name or email missing")
        try expect(drive.storage?.usedBytes == 1 << 30 && drive.storage?.isUpgraded == true,"Storage missing")
        try expect(!DriveStorage(limit:"16106127360",usage:"1").isUpgraded && !DriveStorage(limit:"18253611008",usage:"1").isUpgraded,"A free account was marked as upgraded")
        try expect(DriveStorage(limit:nil,usage:"1").isUpgraded && !DriveStorage().isUpgraded,"Unlimited or unknown storage misread")
        try expect(photos.value > 0 && leaks.value == 0,"The access token was sent with the photo request")
        drive.signOut(); try expect(drive.name.isEmpty && drive.email.isEmpty && drive.photo == nil && drive.storage == nil,"Sign-out kept account details")
        respond("https://example.com/photo.png")
        let other = service(try signedIn()); try await wait("account") { !other.email.isEmpty }
        try await Task.sleep(nanoseconds:100_000_000)
        try expect(other.photo == nil && others.value == 0,"A photo was requested outside Google")
        print("PASS: account name and photo load safely and clear on sign-out")
    }
    func signInCancellation() async throws {
        let vault = MemoryVault(); var opened: [URL] = []
        let drive = service(vault,bundled:clientA) { opened.append($0) }
        StubProtocol.respond { request in
            request.url!.host == "oauth2.googleapis.com" ? self.json(["access_token":"new","refresh_token":"r","expires_in":3600]) : self.about()
        }
        func callback(_ url: URL) -> URL {
            let items = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
            func value(_ name: String) -> String { items.first { $0.name == name }!.value! }
            return URL(string:value("redirect_uri") + "?state=" + value("state") + "&code=code")!
        }
        drive.signIn(); try await wait("browser") { opened.count == 1 }
        drive.cancelSignIn()
        try expect(!drive.signingIn && drive.error == nil,"Cancelling did not reset sign-in")
        drive.signIn(); try await wait("second browser") { opened.count == 2 }
        _ = try? await URLSession.shared.data(from:callback(opened[0]))
        try expect(!drive.connected && drive.signingIn,"A cancelled attempt affected the new one")
        _ = try? await URLSession.shared.data(from:callback(opened[1]))
        try await wait("connection") { drive.connected && !drive.signingIn }
        try expect(vault.store.value("token",as:StoredToken.self)?.clientID == clientA.client_id,"Token not tied to its client")
        drive.signOut(); try expect(vault.items["token"] == nil,"Sign-out kept the token")
        // Cancelling during the token exchange must not connect afterwards.
        let exchanging = Counter()
        StubProtocol.respond { _ in exchanging.next(); Thread.sleep(forTimeInterval:0.3); return self.json(["access_token":"late","refresh_token":"r","expires_in":3600]) }
        drive.signIn(); try await wait("third browser") { opened.count == 3 }
        _ = try? await URLSession.shared.data(from:callback(opened[2]))
        try await wait("exchange") { exchanging.value > 0 }
        drive.cancelSignIn(); try await Task.sleep(nanoseconds:600_000_000)
        try expect(!drive.connected && vault.items["token"] == nil,"Cancelled exchange still connected")
        print("PASS: sign-in cancels, retries and ignores cancelled attempts")
    }
    func expiredSession() async throws {
        let vault = try signedIn(expired:true)
        StubProtocol.respond { _ in self.json(["error":"invalid_grant","error_description":"Token has been expired or revoked."],status:400) }
        let drive = service(vault)
        try await wait("expiry") { !drive.connected }
        try expect(drive.error == DriveService.expiredMessage && vault.items["token"] == nil,"Expired session not cleared")
        let other = try signedIn(expired:true)
        StubProtocol.respond { _ in self.json(["error":"server_error"],status:503) }
        let kept = service(other); _ = try? await kept.accessToken()
        try expect(kept.connected && other.items["token"] != nil,"A temporary error ended the session")
        print("PASS: expired session signs out, temporary failure does not")
    }
    func tokenPairing() async throws {
        StubProtocol.respond { _ in self.about() }
        let vault = try signedIn()
        try expect(service(vault).connected,"Matching token rejected")
        try expect(!service(vault,bundled:clientB).connected,"Token crossed to a bundled client")
        try vault.store.store("client",clientB)
        try expect(!service(vault).connected,"Token crossed to a replaced client")
        // Tokens from older builds have no client ID and follow the stored client.
        vault.items["token"] = Data(#"{"access":"a","refresh":"r","expiry":\#(Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate)}"#.utf8)
        try expect(service(vault).connected,"Older saved token rejected")
        try expect(!service(vault,bundled:clientA).connected,"Older token crossed clients")
        // A failed save during sign-in must not leave a mismatched pair.
        for key in ["token","client"] {
            let failing = MemoryVault(); failing.items = vault.items; failing.failing = [key]
            StubProtocol.respond { request in request.url!.host == "oauth2.googleapis.com" ? self.json(["access_token":"n","refresh_token":"n","expires_in":3600]) : self.about() }
            var opened: URL?
            let drive = service(failing,bundled:clientA) { opened = $0 }
            drive.signIn(); try await wait("browser") { opened != nil }
            let items = URLComponents(url:opened!,resolvingAgainstBaseURL:false)!.queryItems!
            let redirect = items.first { $0.name == "redirect_uri" }!.value!, state = items.first { $0.name == "state" }!.value!
            _ = try? await URLSession.shared.data(from:URL(string:redirect + "?state=" + state + "&code=c")!)
            try await wait("failure") { !drive.signingIn }
            try expect(!drive.connected && drive.error != nil && !service(failing,bundled:clientA).connected,"Failed \(key) save left a usable mismatch")
        }
        print("PASS: saved tokens never cross OAuth clients")
    }
    func retries() async throws {
        let content = Data("0123456789".utf8), calls = Counter()
        let drive = service(try signedIn()); StubProtocol.respond { _ in self.about() }
        try await wait("account") { !drive.email.isEmpty }
        // More drops than the server-error limit, then the network returns.
        StubProtocol.respond { _ in calls.next() <= 12 ? StubReply(error:URLError(.notConnectedToInternet)) : StubReply(headers:["Content-Length":"10"],body:content) }
        let offline = manager(drive,"offline"); await offline.enqueue([file("a.bin")])
        try await wait("recovery") { offline.jobs[0].status == .completed }
        try expect(try Data(contentsOf:offline.jobs[0].destination) == content,"Recovered file is wrong")
        // Server errors without progress stop after five retries.
        let failures = Counter(); StubProtocol.respond { _ in failures.next(); return StubReply(status:503) }
        let limited = manager(drive,"limited"); await limited.enqueue([file("a.bin")])
        try await wait("limit") { limited.jobs[0].status == .failed }
        try expect(failures.value == 6,"Expected 6 requests, got \(failures.value)")
        // Every request sends one byte, then fails with a non-connection error.
        StubProtocol.respond { request in
            if !request.url!.query!.contains("alt=media") { return self.json(["id":"file","name":"a.bin","mimeType":"application/octet-stream","size":"10"]) }
            let start = request.value(forHTTPHeaderField:"Range").flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
            return StubReply(status:start == 0 ? 200 : 206,headers:["Content-Type":"application/octet-stream","Content-Length":String(10-start),"Content-Range":"bytes \(start)-9/10"],body:content[start..<start+1],error:start == 9 ? nil : URLError(.cannotParseResponse))
        }
        let slow = manager(drive,"slow"); await slow.enqueue([file("a.bin")])
        try await wait("progress") { [.completed,.failed].contains(slow.jobs[0].status) }
        try expect(slow.jobs[0].status == .completed,"Progress did not reset retries: \(slow.jobs[0].error ?? "")")
        try expect(try Data(contentsOf:slow.jobs[0].destination) == content,"Pieced-together file is wrong")
        // Pausing during a retry must stop it.
        StubProtocol.respond { _ in StubReply(error:URLError(.notConnectedToInternet)) }
        let paused = manager(drive,"paused"); await paused.enqueue([file("a.bin")])
        try await wait("retrying") { paused.jobs[0].status == .retrying }
        paused.pause(paused.jobs[0].id); try await Task.sleep(nanoseconds:200_000_000)
        try expect(paused.jobs[0].status == .paused,"Retry resumed a paused download")
        print("PASS: dropped connections recover, server retries are limited, progress resets them")
    }
    func rateLimits() async throws {
        let drive = service(try signedIn()); StubProtocol.respond { _ in self.about() }
        try await wait("account") { !drive.email.isEmpty }
        let calls = Counter()
        StubProtocol.respond { _ in calls.next() <= 2 ? self.driveError(403,"userRateLimitExceeded") : StubReply(headers:["Content-Length":"10"],body:Data("0123456789".utf8)) }
        let limited = manager(drive,"rate"); await limited.enqueue([file("a.bin")])
        try await wait("rate limit") { limited.jobs[0].status == .completed }
        let denied = Counter(); StubProtocol.respond { _ in denied.next(); return self.driveError(403,"downloadQuotaExceeded") }
        let quota = manager(drive,"quota"); await quota.enqueue([file("a.bin")])
        try await wait("quota") { quota.jobs[0].status == .failed }
        try expect(denied.value == 1,"Permanent denial was retried")
        let listing = Counter()
        StubProtocol.respond { request in
            if request.url!.query!.contains("alt=media") { return StubReply(headers:["Content-Length":"10"],body:Data("0123456789".utf8)) }
            switch listing.next() {
            case 1: return StubReply(status:503)
            case 2: return self.driveError(403,"rateLimitExceeded")
            case 3: return StubReply(error:URLError(.networkConnectionLost))
            default: return self.json(["files":[["id":"child","name":"c.bin","mimeType":"application/octet-stream","size":"10"]]])
            }
        }
        let folder = manager(drive,"folder")
        await folder.enqueue([DriveFile(id:"folder",name:"Folder",mimeType:"application/vnd.google-apps.folder")])
        try expect(folder.jobs.count == 1,"Folder listing was not retried: \(folder.message ?? "")")
        try await wait("folder file") { folder.jobs[0].status == .completed }
        // The metadata check before a resume is retried too.
        let checks = Counter()
        StubProtocol.respond { request in
            if request.url!.query!.contains("alt=media") { return StubReply(status:206,headers:["Content-Length":"6","Content-Range":"bytes 4-9/10"],body:Data("456789".utf8)) }
            return checks.next() <= 4 ? StubReply(status:503) : self.json(["id":"file","name":"a.bin","mimeType":"application/octet-stream","size":"10"])
        }
        let resumed = manager(drive,"resume-check")
        let job = DownloadJob(file:file("a.bin"),path:root.appendingPathComponent("resume-check/a.bin").path,status:.paused,total:10)
        try FileManager.default.createDirectory(at:job.partial.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("0123".utf8).write(to:job.partial); resumed.jobs = [job]; resumed.resume(job.id)
        try await wait("resume check") { resumed.jobs[0].status == .completed }
        try expect(try Data(contentsOf:job.destination) == Data("0123456789".utf8),"Resumed file is wrong")
        print("PASS: temporary limits are retried, permanent denials are not")
    }
    func names() async throws {
        let long = safeName(String(repeating:"a",count:300) + ".mp4"), emoji = safeName(String(repeating:"👩‍👩‍👧‍👦",count:100) + ".mov")
        try expect(long.hasSuffix(".mp4") && long.utf16.count == 180,"Long name lost its extension")
        try expect(emoji.hasSuffix(".mov") && emoji.utf16.count <= 180,"Emoji name is too long")
        try expect(safeName("short.txt") == "short.txt" && safeName("..") == "Untitled","Ordinary names changed")
        let drive = service(try signedIn())
        StubProtocol.respond { request in request.url!.path.hasSuffix("about") ? self.about() : StubReply(headers:["Content-Length":"10"],body:Data("0123456789".utf8)) }
        let downloads = manager(drive,"names")
        await downloads.enqueue([file("Report.txt",id:"1"),file("report.txt",id:"2")])
        try expect(downloads.jobs.map { $0.destination.lastPathComponent } == ["Report.txt","report (2).txt"],"Names differing in capitals clash")
        try await wait("both files") { downloads.jobs.allSatisfy { $0.status == .completed } }
        // A file that appears after queueing is kept, and the download gets a new name.
        let existing = root.appendingPathComponent("names/files/late.txt"); try Data("mine".utf8).write(to:existing)
        let late = DownloadJob(file:file("LATE.txt",id:"3"),path:existing.deletingLastPathComponent().appendingPathComponent("LATE.txt").path,status:.paused,total:10)
        downloads.jobs.append(late); downloads.resume(late.id)
        try await wait("late clash") { downloads.jobs.last!.status == .completed }
        try expect(try Data(contentsOf:existing) == Data("mine".utf8) && downloads.jobs.last!.path.hasSuffix("LATE (2).txt"),"Existing file not preserved")
        print("PASS: name clashes and long names are handled without overwriting")
    }
    func queue() async throws {
        let folder = root.appendingPathComponent("queue"); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let store = folder.appendingPathComponent("queue.json"), damaged = Data("[{damaged".utf8); try damaged.write(to:store)
        let drive = service(MemoryVault())
        let broken = DownloadManager(drive:drive,storeURL:store); broken.save()
        let backups = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix("queue-unreadable-") }
        try expect(backups.count == 1 && broken.message != nil,"Unreadable queue was not kept")
        try expect(try Data(contentsOf:backups[0]) == damaged,"Queue backup changed")
        // The format written by 0.2.0 build 3 must still load.
        try Data(#"[{"id":"6F0E1B62-6E0B-4B43-9B0C-0F6C1B7C2A11","file":{"id":"f","name":"n.bin","mimeType":"a/b","size":"10"},"path":"/nonexistent/n.bin","status":"downloading","received":4,"total":10,"attempts":1,"created":780000000}]"#.utf8).write(to:store)
        let loaded = DownloadManager(drive:drive,storeURL:store)
        try expect(loaded.jobs.count == 1 && loaded.jobs[0].status == .paused && loaded.message == nil,"Existing queue did not load")
        print("PASS: unreadable queue is kept, existing queue still loads")
    }
    func run() async throws {
        try await accountDetails(); try await signInCancellation(); try await expiredSession(); try await tokenPairing()
        try await retries(); try await rateLimits(); try await names(); try await queue()
        try await uploadPermission(); try await uploadTransfers(); try await uploadFolders(); try await uploadProblems(); try uploadSummary(); try await uploadPanel(); try await moving(); try await moveRules(); try await sharing(); try await localCopies(); try mediaFacts()
        try await previews(); try await thumbnails(); try await browsing(); try await removeWhileActive()
        try await release()
    }
}
