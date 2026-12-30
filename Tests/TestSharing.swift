import Foundation
import ImageIO
import CoreGraphics

// A simulated Drive that keeps who can open each file.
final class ShareServer: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String:Any]] = [["id":"me","type":"user","role":"owner","emailAddress":"tester@example.com","displayName":"Tester"]], requests: [(method: String,url: URL,body: [String:Any])] = []
    private var busy = 0, overlap = false
    var refuse: Int?, reason = "insufficientFilePermissions"
    var permissions: [[String:Any]] { lock.withLock { list } }
    var sent: [(method: String,url: URL,body: [String:Any])] { lock.withLock { requests } }
    var overlapped: Bool { lock.withLock { overlap } }
    func reply(_ request: URLRequest,_ content: Data) -> StubReply {
        func json(_ value: Any,_ status: Int = 200) -> StubReply { StubReply(status:status,body:try! JSONSerialization.data(withJSONObject:value)) }
        if request.url!.path.hasSuffix("about") { return json(["user":["emailAddress":"tester@example.com"],"folderColorPalette":["#ac725e","#4986e7"]]) }
        return lock.withLock {
            let body = (try? JSONSerialization.jsonObject(with:content)) as? [String:Any] ?? [:], method = request.httpMethod!, id = request.url!.lastPathComponent
            if method != "GET" { requests.append((method,request.url!,body)); if let refuse { return json(["error":["message":"No","errors":[["reason":reason]]]],refuse) } }
            switch method {
            case "GET": return json(["permissions":list])
            case "POST": var new = body; new["id"] = "p\(requests.count)"; list.append(new); return json(new)
            case "DELETE": list.removeAll { $0["id"] as? String == id }; return StubReply(status:204)
            default:
                if let color = body["folderColorRgb"] { return json(["id":id,"name":"Trip","mimeType":"application/vnd.google-apps.folder","folderColorRgb":color]) }
                if let i = list.firstIndex(where:{ $0["id"] as? String == id }) { list[i]["role"] = body["role"] }; return json([:])
            }
        }
    }
}
extension ReliabilityTests {
    private func fullAccess(_ server: ShareServer) async throws -> DriveService {
        let vault = try signedIn(), reader = UploadServer()
        try vault.store.store("token",StoredToken(access:"access",refresh:"refresh",expiry:Date().addingTimeInterval(3600),clientID:clientA.client_id,scope:DriveService.readScope + " " + DriveService.moveScope))
        StubProtocol.respond { server.reply($0,reader.body($0)) }
        let drive = service(vault); try await wait("account") { !drive.email.isEmpty }; return drive
    }
    func sharing() async throws {
        let server = ShareServer(), drive = try await fullAccess(server), file = DriveFile(id:"doc",name:"Plan",mimeType:"text/plain")
        let model = ShareModel(file:file,drive:drive); var shared: [Bool?] = []; model.changed = { shared.append($0.shared) }
        await model.load(); try expect(model.people.map(\.role) == ["owner"] && model.link == nil && server.sent.isEmpty,"Opening the window changed something")
        try expect(ShareModel.addresses("a@example.com, b@example.org a@example.com") == ["a@example.com","b@example.org"] && ShareModel.addresses("a@example") == nil && ShareModel.addresses("a@example.com, bob") == nil && ShareModel.addresses(" ") == nil,"Addresses were read wrongly")
        let left = await model.invite(["a@example.com","b@example.org"],as:.commenter,notify:true,message:"Hello & welcome")
        let first = server.sent[0], query = URLComponents(url:first.url,resolvingAgainstBaseURL:false)!.queryItems!
        try expect(left.isEmpty && model.people.count == 3 && first.body["role"] as? String == "commenter" && first.body["type"] as? String == "user" && query.contains(.init(name:"sendNotificationEmail",value:"true")) && query.contains(.init(name:"emailMessage",value:"Hello & welcome")),"Inviting people went wrong")
        let person = model.people.first { $0.emailAddress == "a@example.com" }!
        await model.setRole(.writer,person); try expect(model.people.first { $0.id == person.id }?.role == "writer","The role did not change")
        await model.remove(person); try expect(!model.people.contains { $0.id == person.id },"The person was not removed")
        await model.setLink(.reader); try expect(model.link?.role == "reader" && server.sent.last!.body["allowFileDiscovery"] as? Bool == false,"The link was not shared, or can be found by searching")
        await model.setLink(.writer); try expect(model.link?.role == "writer" && server.permissions.filter { $0["type"] as? String == "anyone" }.count == 1,"The link role was added twice")
        await model.setLink(nil); try expect(model.link == nil && shared.last == true,"The link stayed open")
        // A refusal keeps the address and says why. Access from a folder above cannot be changed here.
        server.refuse = 403; let kept = await model.invite(["c@example.com"],as:.reader,notify:false,message:"")
        try expect(kept == ["c@example.com"] && model.problem?.contains("permission") == true,"A refused invitation was lost: \(model.problem ?? "")")
        try expect(DrivePermission(id:"1",type:"user",role:"reader",permissionDetails:[.init(inherited:true)]).isInherited && !DrivePermission(id:"1",type:"user",role:"reader",permissionDetails:[]).isInherited,"Inherited access was misread")
        // Folder colours, and going back to the usual one.
        server.refuse = nil; let folder = DriveFile(id:"trip",name:"Trip",mimeType:"application/vnd.google-apps.folder")
        try expect(try await drive.style(folder,color:"#4986E7",symbol:"star").color == "#4986e7" && drive.folderColors.count == 2 && (server.sent.last!.body["appProperties"] as? [String:String]) == ["zefiSymbol":"star"],"The colour or icon was not set"); let usual = try await drive.style(folder,color:nil,symbol:nil); try expect(usual.color == nil && (server.sent.last!.body["appProperties"] as? [String:Any])?["zefiSymbol"] is NSNull,"The usual colour still counts as chosen, or the icon stayed")
        var odd = folder; odd.appProperties = ["zefiSymbol":"trash"]; try expect(odd.symbol == nil,"An unknown icon was shown")
        try expect(server.sent.allSatisfy { $0.url.host == "www.googleapis.com" },"A change left Google")
        print("PASS: sharing invites, changes roles, opens and closes the link, and folder colours are set")
    }
    func localCopies() async throws {
        let drive = service(try signedIn()); StubProtocol.respond { request in request.url!.path.hasSuffix("about") ? self.about() : StubReply(headers:["Content-Length":"10"],body:Data("0123456789".utf8)) }
        let downloads = manager(drive,"local"); var one = file("a.bin",id:"1"); one.modifiedTime = "2026-01-01T00:00:00Z"
        await downloads.enqueue([one]); try expect(downloads.showing && downloads.recentJobs.count == 1,"A download did not open the panel")
        try await wait("download") { downloads.jobs.first?.status == .completed }
        downloads.clearCompleted(); downloads.hide(); downloads.local.save()
        // The mark survives clearing the list and a relaunch.
        let folder = downloads.directory, again = manager(drive,"local"); try expect(again.jobs.isEmpty,"The list was not cleared")
        guard case .current(let path) = again.local.copy(of:one,in:"/nowhere") else { throw ZefiError(verbatim:"A downloaded file was forgotten") }
        await again.enqueue([one]); try expect(again.jobs.isEmpty && again.repeats?.files.count == 1 && again.toast == nil,"A repeat download did not ask")
        again.repeats = nil; try expect(again.jobs.isEmpty,"Skipping downloaded anyway")
        await again.enqueue([one,file("b.bin",id:"2")]); try expect(again.jobs.map(\.file.id) == ["2"] && again.repeats?.files.count == 1,"A new file waited for the question")
        again.downloadAgain(again.repeats!); try await wait("copy") { again.jobs.allSatisfy { $0.status == .completed } }
        try expect(again.jobs.last!.path.hasSuffix("a (2).bin") && FileManager.default.fileExists(atPath:path),"The first copy was replaced")
        // A file changed in Drive downloads without asking. A deleted one is no longer marked.
        var newer = one; newer.modifiedTime = "2026-02-02T00:00:00Z"; newer.size = "11"
        guard case .outdated = again.local.copy(of:newer,in:folder) else { throw ZefiError(verbatim:"A changed file looks up to date") }
        try FileManager.default.removeItem(atPath:again.jobs.last!.path); try FileManager.default.removeItem(atPath:path); try expect(again.local.copy(of:one,in:folder) == nil,"A deleted file is still marked")
        // A file that arrived another way counts when its name and size match.
        try Data(count:10).write(to:URL(fileURLWithPath:folder + "/c.bin")); try expect(again.local.copy(of:file("c.bin",id:"3"),in:folder) != nil && again.local.copy(of:file("c.bin",id:"3",size:9),in:folder) == nil,"A matching file was missed")
        print("PASS: files already on this Mac are marked, and downloading them again asks and never overwrites")
    }
}
extension ReliabilityTests {
    func mediaFacts() throws {
        typealias F = MediaFacts
        try expect([F.shutter(0.004),F.shutter(1/60),F.shutter(0.5),F.shutter(0.3),F.shutter(2),F.shutter(1.5)] == ["1/250 s","1/60 s","1/2 s","0.3 s","2 s","1.5 s"],"Shutter speeds read wrongly")
        try expect(F.aperture(1.78) == "ƒ/1.8" && F.aperture(8) == "ƒ/8" && F.focal(6.765) == "6.8 mm" && F.bias(0) == nil && F.bias(-0.67) == "−0.7 EV" && F.iso(80) == "ISO 80","Exposure read wrongly")
        try expect(F.camera("Apple","iPhone 16 Pro") == "Apple iPhone 16 Pro" && F.camera("Canon","Canon EOS R5") == "Canon EOS R5" && F.camera("NIKON CORPORATION","NIKON Z 6") == "NIKON Z 6" && F.camera(" ",nil) == nil && F.camera("Sony",nil) == "Sony","Camera names read wrongly")
        try expect(F.pixels(4032,3024) == "4032 × 3024 · 12.2 MP" && F.frame(3840,2160) == "3840 × 2160 · 4K" && F.frame(1080,1920) == "1080 × 1920 · 1080p" && F.frame(640,360) == "640 × 360","Sizes read wrongly")
        try expect(F.codec(0x68766331) == "HEVC (H.265)" && F.codec(0x61766331) == "H.264" && F.codec(0x61703468) == "ProRes 4444" && F.bits(45_200_000) == "45.2 Mbit/s" && F.bits(256_000) == "256 kbit/s","Codecs read wrongly")
        var file = DriveFile(id:"p",name:"a.jpg",mimeType:"image/jpeg"); file.imageMediaMetadata = .init(width:10,height:10,time:"2026:07:14 18:42:10",cameraMake:"Apple",cameraModel:"iPhone 16 Pro",isoSpeed:80)
        var extra = MediaFacts(); extra.iso = "ISO 1"; extra.lens = "Wide"
        let facts = MediaFacts(file).adding(extra)
        try expect(facts.camera == "Apple iPhone 16 Pro" && facts.iso == "ISO 80" && facts.lens == "Wide" && facts.taken != nil && facts.exposure == ["ISO 80"],"Drive's details and the file's were combined wrongly")
        // A real photo with EXIF, written here and read back.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zefi-exif-\(UUID().uuidString).jpg"); defer { try? FileManager.default.removeItem(at:url) }
        let image = CGImage(width:8,height:6,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:32,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:CGDataProvider(data:Data(count:192) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let writer = CGImageDestinationCreateWithURL(url as CFURL,"public.jpeg" as CFString,1,nil)!
        CGImageDestinationAddImage(writer,image,[kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFMake:"FUJIFILM",kCGImagePropertyTIFFModel:"X-T5"],kCGImagePropertyExifDictionary:[kCGImagePropertyExifISOSpeedRatings:[400],kCGImagePropertyExifExposureTime:0.008,kCGImagePropertyExifFNumber:2.8,kCGImagePropertyExifFocalLength:23,kCGImagePropertyExifLensModel:"XF23mmF1.4 R LM WR"]] as CFDictionary)
        try expect(CGImageDestinationFinalize(writer),"The sample photo was not written")
        let read = MediaFacts.photo(at:url)
        try expect(read?.camera == "FUJIFILM X-T5" && read?.lens == "XF23mmF1.4 R LM WR" && read?.exposure == ["ISO 400","23 mm","ƒ/2.8","1/125 s"] && read?.resolution == "8 × 6","EXIF read wrongly: \(String(describing:read))")
        print("PASS: photo and video details read the camera, lens, exposure, size and codec")
    }
}
