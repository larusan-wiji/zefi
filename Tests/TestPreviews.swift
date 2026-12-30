import AppKit
import AVFoundation
import PDFKit

extension ReliabilityTests {
    func serve(_ data: Data,_ request: URLRequest) -> StubReply {
        guard let range = request.value(forHTTPHeaderField:"Range") else { return StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":String(data.count)],body:data) }
        let ends = range.dropFirst(6).split(separator:"-").compactMap { Int($0) }, last = ends.count > 1 ? min(ends[1],data.count-1) : data.count-1
        return StubReply(status:206,headers:["Content-Type":"application/octet-stream","Content-Length":String(last-ends[0]+1),"Content-Range":"bytes \(ends[0])-\(last)/\(data.count)"],body:data[ends[0]...last])
    }
    func sample(_ name: String,_ mime: String,_ size: Int? = nil) -> DriveFile { DriveFile(id:name.filter(\.isLetter),name:name,mimeType:mime,size:size.map(String.init)) }
    func settle(_ model: PreviewModel) async throws { try await wait("preview") { if case .loading = model.content { return false }; return true } }

    func previews() async throws {
        let drive = service(try signedIn()); StubProtocol.respond { _ in self.about() }
        try await wait("account") { !drive.email.isEmpty }
        let photo = Samples.image(1200,800), pdf = Samples.pdf("Sample"), text = Data("name,total\nA,1".utf8)
        let movie = try await Samples.video(at:root.appendingPathComponent("sample.mp4"))
        let ranges = Counter(), whole = Counter(), exports = Counter()
        StubProtocol.respond { request in
            let path = request.url!.path, query = request.url!.query ?? ""
            guard request.value(forHTTPHeaderField:"Authorization") == "Bearer access" else { return StubReply(status:401) }
            if path.hasSuffix("/export") { exports.next(); return query.contains("application/pdf") ? self.serve(pdf,request) : StubReply(status:400) }
            guard query.contains("alt=media") else { return self.json(["id":"x"]) }
            if path.hasSuffix("clipmp") || path.hasSuffix("wrongmkv") {
                if request.value(forHTTPHeaderField:"Range") == nil { whole.next() } else { ranges.next() }
                return self.serve(path.hasSuffix("clipmp") ? movie : text,request)
            }
            return self.serve(path.hasSuffix("photojpg") ? photo : path.hasSuffix("paperpdf") ? pdf : text,request)
        }
        let model = PreviewModel(drive:drive,thumbnails:ThumbnailStore(drive:drive))
        let files = [sample("photo.jpg","image/jpeg",photo.count),sample("paper.pdf","application/octet-stream",pdf.count),sample("clip.mp4","video/mp4",movie.count),sample("sheet.csv","text/csv",text.count),
                     sample("notes","application/vnd.google-apps.document"),sample("page.html","text/html",text.count),sample("backup.zip","application/zip",5),sample("wrong.mkv","video/x-matroska",text.count),sample("huge.pdf","application/pdf",900_000_000)]
        model.open(files.map { PreviewItem(file:$0) },at:"photojpg"); try await settle(model)
        guard case .image(let image) = model.content, image.size == NSSize(width:1200,height:800) else { throw ZefiError(verbatim:"Image preview failed: \(model.content)") }
        model.step(1); try await settle(model)
        guard case .pdf(let document) = model.content, document.pageCount == 2 else { throw ZefiError(verbatim:"PDF with a generic type was not recognised: \(model.content)") }
        model.step(1); try await settle(model)
        guard case .media(let player) = model.content else { throw ZefiError(verbatim:"Video preview failed: \(model.content)") }
        try await wait("video ready") { player.currentItem?.status == .readyToPlay }
        let length = try await player.currentItem!.asset.load(.duration).seconds
        try expect(abs(length - 4) < 0.2,"Wrong video length \(length)")
        await player.seek(to:CMTime(seconds:3,preferredTimescale:600)); player.play()
        try await wait("playback") { player.currentTime().seconds > 3.2 }
        try expect(ranges.value > 0 && whole.value == 0,"Video was not streamed in ranges")
        model.step(1); try await settle(model)
        try expect(player.currentItem == nil,"Leaving a video did not stop it")
        guard case .document(let sheet) = model.content, sheet.lastPathComponent == "sheet.csv", try Data(contentsOf:sheet) == text else { throw ZefiError(verbatim:"Document preview failed: \(model.content)") }
        model.step(1); try await settle(model)
        guard case .pdf = model.content, exports.value == 1 else { throw ZefiError(verbatim:"Google Doc preview failed: \(model.content)") }
        model.step(1); try await settle(model)
        guard case .document(let page) = model.content, page.pathExtension == "txt" else { throw ZefiError(verbatim:"Web page was not shown as text") }
        for name in ["archive","unplayable video"] { model.step(1); try await settle(model); guard case .unavailable = model.content else { throw ZefiError(verbatim:"Expected no preview for \(name): \(model.content)") } }
        model.step(1); try await settle(model)
        guard case .confirm(900_000_000) = model.content else { throw ZefiError(verbatim:"A large file loaded without asking") }
        model.step(1); try expect(model.index == files.count-1,"Stepped past the last file")
        model.close(); try expect(!FileManager.default.fileExists(atPath:sheet.path) && !model.isOpen,"Preview copies were left behind")
        // A finished download previews from disk, even signed out.
        let saved = root.appendingPathComponent("saved.jpg"); try photo.write(to:saved)
        let offline = service(MemoryVault()), local = PreviewModel(drive:offline,thumbnails:ThumbnailStore(drive:offline))
        local.open([PreviewItem(file:files[0],local:saved)],at:files[0].id + saved.path); try await settle(local)
        guard case .image = local.content else { throw ZefiError(verbatim:"Downloaded file did not preview from disk") }
        local.close(); try expect(FileManager.default.fileExists(atPath:saved.path),"Closing a preview removed the download")
        print("PASS: images, PDFs, video, documents and Google Docs preview, and copies are removed")
    }
    func thumbnails() async throws {
        let drive = service(try signedIn()); StubProtocol.respond { _ in self.about() }
        try await wait("account") { !drive.email.isEmpty }
        let small = Samples.image(400,300), calls = Counter()
        StubProtocol.respond { request in
            if request.url!.host == "www.googleapis.com" { return self.json(["thumbnailLink":"https://lh3.googleusercontent.com/fresh=s220"]) }
            calls.next(); return request.url!.path == "/fresh=s400" ? self.serve(small,request) : StubReply(status:404)
        }
        var file = sample("a.jpg","image/jpeg",10); file.thumbnailLink = "https://lh3.googleusercontent.com/expired=s220"
        let store = ThumbnailStore(drive:drive), copy = file
        async let one = store.image(copy); async let two = store.image(copy); let both = await (one,two)
        try expect(both.0 != nil && both.1 != nil && calls.value == 2,"Expired thumbnail link was not replaced once")
        _ = await store.image(file); try expect(calls.value == 2 && store.cached(file) != nil,"Thumbnail was not cached: \(calls.value) requests, cached \(store.cached(file) != nil)")
        let cache = ImageCache(limit:4*100*100*4)
        for n in 0..<5 { cache.set("\(n)",NSImage(size:NSSize(width:100,height:100))); _ = cache.get("0") }
        try expect(cache.get("0") != nil && cache.get("4") != nil && cache.get("1") == nil,"Cache evicted the wrong image")
        for link in ["https://example.com/x=s220","http://lh3.googleusercontent.com/x=s220","https://googleusercontent.com.example.com/x"] { try expect(ThumbnailStore.sized(link,400) == nil,"Token could go to \(link)") }
        print("PASS: thumbnails refresh expired links, load once and stay with Google")
    }
    func browsing() async throws {
        let drive = service(try signedIn())
        StubProtocol.respond { request in
            if request.url!.path.hasSuffix("about") { return self.about() }
            let query = request.url!.query!.removingPercentEncoding!
            if query.contains("'sub' in parents") { return self.json(["files":[["id":"inner","name":"inner.txt","mimeType":"text/plain"]]]) }
            return self.json(["files":[["id":"b","name":"File 10.jpg","mimeType":"image/jpeg","size":"5"],["id":"a","name":"File 2.mp4","mimeType":"video/mp4","size":"9"],["id":"sub","name":"Zed","mimeType":"application/vnd.google-apps.folder"]]])
        }
        let browser = BrowserModel(drive:drive); browser.reload(fresh:true)
        try await wait("files") { browser.files.count == 3 }
        try expect(browser.visible.map(\.id) == ["sub","a","b"],"Wrong order: \(browser.visible.map(\.name))")
        browser.click("a"); browser.click("b",extend:true); try expect(browser.selection == ["a","b"],"Range selection failed")
        browser.kind = .image; try expect(browser.visible.map(\.id) == ["b"] && browser.selection == ["b"],"Hidden files stayed selected")
        browser.kind = nil; browser.order = [BrowserModel.bySize]; try expect(browser.visible.map(\.id) == ["sub","a","b"],"Size order failed")
        browser.open(browser.files.first { $0.id == "sub" }!); try await wait("subfolder") { browser.files.map(\.id) == ["inner"] }
        try expect(browser.title == "Zed" && browser.selection.isEmpty,"Folder did not open")
        browser.back(); try expect(browser.files.count == 3 && !browser.loading && browser.title == "My Drive","Going back was not instant")
        browser.signedOut(); try expect(browser.files.isEmpty && browser.visible.isEmpty,"Files stayed after sign-out")
        print("PASS: browsing sorts, filters, selects and goes back")
    }
    func removeWhileActive() async throws {
        let drive = service(try signedIn()); StubProtocol.respond { _ in self.about() }
        try await wait("account") { !drive.email.isEmpty }
        StubProtocol.respond { _ in StubReply(headers:["Content-Type":"application/octet-stream","Content-Length":"10"],body:Data("01234".utf8),error:URLError(.networkConnectionLost)) }
        let downloads = manager(drive,"remove"); await downloads.enqueue([file("a.bin")])
        try await wait("transfer") { downloads.jobs[0].received > 0 || downloads.jobs[0].status == .retrying }
        let partial = downloads.jobs[0].partial; downloads.remove(downloads.jobs[0].id)
        try await wait("removal") { downloads.jobs.isEmpty }
        try expect(!FileManager.default.fileExists(atPath:partial.path),"Partial file left behind")
        print("PASS: an active download can be removed directly")
    }
}
