import Foundation

// A small simulated Google Drive for the window test. Nothing here reaches the network, the Keychain or a real account.
final class FakeGoogle: URLProtocol, @unchecked Sendable {
    enum Mode { case normal, offline, slow }
    private static let lock = NSLock()
    private static var _mode = Mode.normal, _photo = Data(), _files: [String:Data] = [:], _made: [[String:Any]] = [], _sessions: [Int:(stored: Int,total: Int)] = [:], _outside: [String] = [], _moved: [String:String] = [:], _colors: [String:String] = [:], _symbols: [String:String] = [:], _people: [[String:Any]] = [["id":"me","type":"user","role":"owner","emailAddress":"sam@example.com","displayName":"Sam Taylor"],["id":"p1","type":"user","role":"writer","emailAddress":"alex@example.com","displayName":"Alex Morgan"]]
    static var people: [[String:Any]] { lock.withLock { _people } }
    static var colors: [String:String] { lock.withLock { _colors } }
    static var symbols: [String:String] { lock.withLock { _symbols } }
    static var mode: Mode { get { lock.withLock { _mode } } set { lock.withLock { _mode = newValue } } }
    static var moved: [String:String] { lock.withLock { _moved } }
    static var made: [[String:Any]] { lock.withLock { _made } }
    // Hosts other than Google that were sent the access token.
    static var outside: [String] { lock.withLock { _outside } }
    static func provide(photo: Data,files: [String:Data]) { lock.withLock { _photo = photo; _files = files } }
    static let folder = "application/vnd.google-apps.folder", big = 80_000_000

    private static func file(_ id: String,_ name: String,_ type: String,_ size: Int? = nil,_ extra: [String:Any] = [:]) -> [String:Any] {
        var value: [String:Any] = ["id":id,"name":name,"mimeType":type,"modifiedTime":"2026-12-\(10 + abs(id.unicodeScalars.reduce(0) { $0 + Int($1.value) }) % 12)T09:30:00.000Z","webViewLink":"https://drive.google.com/x/\(id)"]
        if let size { value["size"] = String(_files[id]?.count ?? size) }
        if type.hasPrefix("image/") || type.hasPrefix("video/") { value["thumbnailLink"] = "https://lh3.googleusercontent.com/\(id)=s220" }
        if let color = _colors[id] { value["folderColorRgb"] = color }
        if let symbol = _symbols[id] { value["appProperties"] = ["zefiSymbol":symbol] }
        return value.merging(extra) { $1 }
    }
    // Everything, with moved files in their new folders.
    static func all() -> [String:[[String:Any]]] {
        var files = original()
        for (id,parent) in _moved {
            guard let old = files.first(where:{ $0.key != "shared" && $0.value.contains { $0["id"] as? String == id } })?.key, let file = files[old]!.first(where:{ $0["id"] as? String == id }) else { continue }
            files[old]!.removeAll { $0["id"] as? String == id }; files[parent,default:[]].append(file)
        }
        return files
    }
    private static func original() -> [String:[[String:Any]]] {
        ["root":[file("trip","Iceland trip",folder),file("clients","Client work",folder,nil,["shared":true]),file("empty","Empty folder",folder),
                 file("photo","Waterfall.jpg","image/jpeg",100,["imageMediaMetadata":["width":1600,"height":1000,"cameraMake":"Apple","cameraModel":"iPhone 16 Pro","lens":"iPhone 16 Pro back triple camera 6.765mm f/1.78","isoSpeed":80,"exposureTime":0.004,"aperture":1.78,"focalLength":6.765,"exposureBias":0,"flashUsed":false,"time":"2026:07:14 18:42:10"]]),file("clip","Drone clip.mp4","video/mp4",100,["videoMediaMetadata":["width":640,"height":360,"durationMillis":"4000"]]),
                 file("paper","Itinerary.pdf","application/pdf",100),file("sheet","Budget.csv","text/csv",100),file("doc","Packing notes","application/vnd.google-apps.document"),
                 file("big","Raw footage.zip","application/zip",big),file("huge","Print layout.pdf","application/pdf",900_000_000),file("locked","Contract.docx","application/vnd.openxmlformats-officedocument.wordprocessingml.document",40_000,["capabilities":["canDownload":false]]),
                 file("long","A very long file name that keeps going so the end has to be shortened in every place it is shown.wav","audio/wav",3_400_000)] + _made.filter { $0["parent"] == nil },
         "trip":[file("day1","Day 1",folder),file("map","Map.png","image/png",100)],"day1":[file("sunset","Sunset.jpg","image/jpeg",100)],"clients":[file("brief","Brief.pdf","application/pdf",100)],"empty":[],
         "shared":[file("viewonly","Sound effects",folder,nil,["capabilities":["canAddChildren":false]]),file("song","Theme.mp3","audio/mpeg",5_000_000),file("archive","Sessions.zip","application/zip",big)],"viewonly":[file("boom","Boom.wav","audio/wav",900_000)],
         "linked":[file("inside","From a friend.pdf","application/pdf",100)]]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var stopped = false
    override func stopLoading() { Self.lock.withLock { stopped = true } }
    private func send(_ body: Data,status: Int = 200,headers: [String:String] = [:],delay: Double = 0) {
        DispatchQueue.global().asyncAfter(deadline:.now() + delay) { [self] in
            guard !Self.lock.withLock({ stopped }) else { return }
            client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:body); client?.urlProtocolDidFinishLoading(self)
        }
    }
    private func send(_ value: [String:Any],status: Int = 200,delay: Double = 0) { send(try! JSONSerialization.data(withJSONObject:value),status:status,delay:delay) }
    private func body() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open(); defer { stream.close() }; var data = Data(), buffer = [UInt8](repeating:0,count:65536)
        while true { let n = stream.read(&buffer,maxLength:buffer.count); if n <= 0 { return data }; data.append(buffer,count:n) }
    }
    override func startLoading() {
        let url = request.url!, host = url.host ?? "", path = url.path, query = url.query?.removingPercentEncoding ?? "", id = url.lastPathComponent, mode = Self.mode
        if request.value(forHTTPHeaderField:"Authorization") != nil, host != "www.googleapis.com", !host.hasSuffix(".googleusercontent.com") { Self.lock.withLock { Self._outside.append(host) } }
        if mode == .offline { client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet,userInfo:[NSLocalizedDescriptionKey:"The Internet connection appears to be offline."])); return }
        if host == "oauth2.googleapis.com" {
            let sent = String(data:body(),encoding:.utf8)!, google = "https://www.googleapis.com/auth/drive"
            let scope = google + ".readonly" + (sent.contains("code=add") || sent.contains("code=move") ? " " + google + ".file" : "") + (sent.contains("code=move") ? " " + google : "")
            return send(["access_token":"test","refresh_token":"test","expires_in":3600,"scope":scope])
        }
        if host.hasSuffix("googleusercontent.com") { return send(Self.lock.withLock { Self._photo }) }
        if path.hasSuffix("/about") { return send(["user":["displayName":"Sam Taylor","emailAddress":"sam@example.com","photoLink":"https://lh3.googleusercontent.com/me=s64"],"storageQuota":["limit":"2199023255552","usage":"412316860416"],"folderColorPalette":["#ac725e","#d06b64","#f83a22","#fa573c","#ff7537","#ffad46","#42d692","#16a765","#7bd148","#b3dc6c","#fbe983","#fad165","#92e1c0","#9fe1e7","#9fc6e7","#4986e7","#9a9cff","#b99aff","#8f8f8f","#cabdbf","#cca6ac","#f691b2","#cd74e6","#a47ae2"]]) }
        if path.hasSuffix("/generateIds") { return send(["ids":[UUID().uuidString]]) }
        if path.contains("/permissions") {
            let detail = (try? JSONSerialization.jsonObject(with:body())) as? [String:Any] ?? [:]
            Self.lock.withLock {
                if request.httpMethod == "POST" { Self._people.append(detail.merging(["id":"p\(Self._people.count)x"]) { $1 }) }
                if request.httpMethod == "DELETE" { Self._people.removeAll { $0["id"] as? String == id } }
                if request.httpMethod == "PATCH", let i = Self._people.firstIndex(where:{ $0["id"] as? String == id }) { Self._people[i]["role"] = detail["role"] }
            }
            return send(["permissions":Self.people])
        }
        if request.httpMethod == "POST" {
            let detail = (try? JSONSerialization.jsonObject(with:body())) as? [String:Any] ?? [:], type = detail["mimeType"] as? String ?? ""
            if path.hasPrefix("/upload/") {
                let size = Int(request.value(forHTTPHeaderField:"X-Upload-Content-Length") ?? "0")!
                let n = Self.lock.withLock { let n = Self._sessions.count + 1; Self._sessions[n] = (0,size); return n }
                return send(Data(),headers:["Location":"https://www.googleapis.com/upload/x?n=\(n)"])
            }
            var new: [String:Any] = ["id":detail["id"] ?? UUID().uuidString,"name":detail["name"] ?? "","mimeType":type,"modifiedTime":"2026-12-23T10:00:00.000Z"]
            if let parent = (detail["parents"] as? [String])?.first { new["parent"] = parent }
            for key in ["folderColorRgb","appProperties"] { if let value = detail[key] { new[key] = value } }
            Self.lock.withLock { Self._made.append(new) }; return send(new)
        }
        if request.httpMethod == "PATCH" {
            if id == "locked" { return send(["error":["code":403,"message":"No","errors":[["reason":"insufficientFilePermissions"]]]],status:403,delay:0.3) }
            if let detail = (try? JSONSerialization.jsonObject(with:body())) as? [String:Any], let color = detail["folderColorRgb"] as? String {
                return send(Self.lock.withLock { Self._colors[id] = color; Self._symbols[id] = (detail["appProperties"] as? [String:Any])?["zefiSymbol"] as? String; return Self.all().values.joined().first { $0["id"] as? String == id } ?? [:] })
            }
            let parent = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.first { $0.name == "addParents" }!.value!
            Self.lock.withLock { Self._moved[id] = parent }
            return send(Self.lock.withLock { Self.all() }.values.joined().first { $0["id"] as? String == id } ?? [:],delay:0.3)
        }
        if request.httpMethod == "PUT" {
            let n = Int(query.dropFirst(2))!, range = request.value(forHTTPHeaderField:"Content-Range")!.dropFirst(6).split(separator:"/")[0].split(separator:"-").compactMap { Int($0) }
            let (stored,total) = Self.lock.withLock { () -> (Int,Int) in if range.count == 2 { Self._sessions[n]!.stored = range[1] + 1 }; return Self._sessions[n]! }
            let delay = range.count == 2 ? Double(range[1] - range[0])/1_500_000 : 0
            if stored == total { return send(["id":"u\(n)","name":"n","mimeType":"x/y","size":String(total)],delay:delay) }
            return send(Data(),status:308,headers:stored > 0 ? ["Range":"bytes=0-\(stored - 1)"] : [:],delay:delay)
        }
        let files = Self.lock.withLock { Self.all() }, known = files.values.joined()
        if path.hasSuffix("/export") { return send(Self.lock.withLock { Self._files["paper"]! }) }
        if query.contains("alt=media") {
            if let data = Self.lock.withLock({ Self._files[id] }) { return serve(data) }
            return trickle(Int(known.first { $0["id"] as? String == id }?["size"] as? String ?? "0")!)
        }
        if path.hasSuffix("/files") {
            let key = query.contains("sharedWithMe") ? "shared" : files.keys.first { query.contains("'\($0)' in parents") } ?? ""
            return send(["files":files[key] ?? []],delay:mode == .slow ? 1.5 : 0)
        }
        if query.contains("fields=parents") { return send(["parents":files.filter { $0.key != "shared" && $0.value.contains { $0["id"] as? String == id } }.map(\.key)]) }
        if id == "linked" { return send(Self.file("linked","Final delivery files",Self.folder)) }
        if let one = known.first(where:{ $0["id"] as? String == id }) { return send(one) }
        send(["error":["code":404,"message":"File not found: \(id).","errors":[["reason":"notFound"]]]],status:404)
    }
    private func serve(_ data: Data) {
        guard let range = request.value(forHTTPHeaderField:"Range") else { return send(data,headers:["Content-Length":String(data.count)]) }
        let ends = range.dropFirst(6).split(separator:"-").compactMap { Int($0) }, last = ends.count > 1 ? min(ends[1],data.count - 1) : data.count - 1
        send(data[ends[0]...last],status:206,headers:["Content-Length":String(last - ends[0] + 1),"Content-Range":"bytes \(ends[0])-\(last)/\(data.count)"])
    }
    // Sends a large file slowly, so transfers can be watched and paused.
    private func trickle(_ size: Int) {
        let start = request.value(forHTTPHeaderField:"Range").flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:start > 0 ? 206 : 200,httpVersion:"HTTP/1.1",headerFields:["Content-Length":String(size - start),"Content-Range":"bytes \(start)-\(size - 1)/\(size)"])!,cacheStoragePolicy:.notAllowed)
        DispatchQueue.global().async { [self] in
            var sent = start
            while sent < size {
                if Self.lock.withLock({ stopped }) { return }
                let count = min(400_000,size - sent); client?.urlProtocol(self,didLoad:Data(count:count)); sent += count; Thread.sleep(forTimeInterval:0.1)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
