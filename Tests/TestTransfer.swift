import Foundation
import CryptoKit
final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let content = Data((0..<1_048_576).map { UInt8($0 % 251) })
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        var start = 0
        var status = 200
        var headers: [String:String] = [:]
        var data = Self.content
        if let range = request.value(forHTTPHeaderField:"Range"), !["/ignore","/corrupt"].contains(path) {
            start = Int(range.dropFirst(6).split(separator:"-").first!)!
            status = 206
            headers["Content-Range"] = "bytes \(start + (path == "/bad" ? 1 : 0))-\(data.count-1)/\(data.count)"
        }
        if path == "/corrupt" { data = Data(repeating: 0x78,count:data.count) }
        headers["Content-Length"] = String(data.count-start)
        let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        if path == "/interrupt" {
            client?.urlProtocol(self,didLoad:Data(data[start..<start+123456]))
            DispatchQueue.global().asyncAfter(deadline:.now()+0.5) { [self] in client?.urlProtocol(self,didFailWithError:URLError(.networkConnectionLost)) }
        } else {
            client?.urlProtocol(self,didLoad:Data(data.dropFirst(start)))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@main struct TransferTests {
    static func main() async throws {
        setvbuf(stdout,nil,_IOLBF,0) // Results still show if a later test stops the run.
        let root = URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("zefi-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:root)}
        let content = Data((0..<1_048_576).map {UInt8($0 % 251)})
        let md5 = Insecure.MD5.hash(data:content).map{String(format:"%02x",$0)}.joined()
        let file = DriveFile(id:"fixture",name:"file.bin",mimeType:"application/octet-stream",size:String(content.count),md5Checksum:md5)
        func run(_ job: DownloadJob,_ path: String) async throws {
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                let transfer = Transfer(job:job,progress:{ _,_,_ in },completion:{ continuation.resume(with:$0.map { _ in }) })
                do { try transfer.start(url:URL(string:"https://fixture.invalid"+path),token:"",protocolClasses:[FixtureProtocol.self]) }
                catch { continuation.resume(throwing:error) }
            }
        }
        let normal = DownloadJob(file:file,path:root.appendingPathComponent("original.bin").path,total:Int64(content.count))
        try await run(normal,"/file")
        guard try Data(contentsOf:normal.destination) == content else {throw ZefiError(verbatim:"Full download corrupted")}
        print("PASS: complete download and checksum")
        let resume = DownloadJob(file:file,path:root.appendingPathComponent("resumed.bin").path,total:Int64(content.count))
        try content.prefix(345_678).write(to:resume.partial)
        try await run(resume,"/file")
        guard try Data(contentsOf:resume.destination) == content else {throw ZefiError(verbatim:"Range resume corrupted")}
        print("PASS: byte-range resume")
        let ignore = DownloadJob(file:file,path:root.appendingPathComponent("ignored-range.bin").path,total:Int64(content.count))
        try content.prefix(20_000).write(to:ignore.partial)
        try await run(ignore,"/ignore")
        guard try Data(contentsOf:ignore.destination) == content else {throw ZefiError(verbatim:"Ignored range corrupted")}
        print("PASS: server ignoring Range safely restarts")
        let bad = DownloadJob(file:file,path:root.appendingPathComponent("bad.bin").path,total:Int64(content.count))
        try content.prefix(20_000).write(to:bad.partial)
        var rejected = false
        do {try await run(bad,"/bad")} catch {rejected = true}
        guard rejected,!FileManager.default.fileExists(atPath:bad.destination.path),sizeOnDisk(bad.partial)==20_000 else{throw ZefiError(verbatim:"Incorrect range not rejected")}
        print("PASS: wrong byte range rejected, partial file retained")
        let corrupt = DownloadJob(file:file,path:root.appendingPathComponent("corrupt.bin").path,total:Int64(content.count))
        rejected = false
        do {try await run(corrupt,"/corrupt")} catch {rejected = true}
        guard rejected,!FileManager.default.fileExists(atPath:corrupt.destination.path) else {throw ZefiError(verbatim:"Bad checksum not rejected")}
        print("PASS: checksum mismatch rejected")
        let interrupted = DownloadJob(file:file,path:root.appendingPathComponent("interrupted.bin").path,total:Int64(content.count))
        rejected = false
        do {try await run(interrupted,"/interrupt")} catch {rejected = true}
        guard rejected,sizeOnDisk(interrupted.partial)==123456 else {throw ZefiError(verbatim:"Partial transfer lost: \(sizeOnDisk(interrupted.partial)) bytes")}
        try await run(interrupted,"/file")
        guard try Data(contentsOf:interrupted.destination) == content else {throw ZefiError(verbatim:"Interrupted transfer resume corrupted")}
        print("PASS: interrupted transfer resumes with original bytes")
        try await ReliabilityTests(root:root).run()
    }
}
