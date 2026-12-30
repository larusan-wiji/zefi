import Foundation

// Google Docs, Sheets, Slides and Drawings have no file of their own. Zefi saves the copy Google exports.
extension ReliabilityTests {
    static let docType = "application/vnd.google-apps.document", sheetType = "application/vnd.google-apps.spreadsheet", slidesType = "application/vnd.google-apps.presentation"
    // Each format gets different bytes, so a file saved in the wrong format shows up.
    func exported(_ request: URLRequest) -> StubReply? {
        guard request.url!.path.hasSuffix("/export") else { return nil }
        guard request.value(forHTTPHeaderField:"Range") == nil else { return StubReply(status:500) }
        let format = query(request).components(separatedBy:"mimeType=").last ?? ""
        return StubReply(headers:["Content-Type":format],body:Data(("export:" + format).utf8))
    }
    func exportBody(_ ext: String) -> Data { Data(("export:" + DriveFile.exportFormats.values.first { $0.ext == ext }!.mimeType).utf8) }

    func exports() async throws {
        let drive = try await ready()
        StubProtocol.respond { request in
            if let reply = self.exported(request) { return reply }
            if self.query(request).contains("alt=media") { return StubReply(status:400) }
            if self.query(request).contains("'work' in parents") {
                return self.json(["files":[self.item("notes","Notes",Self.docType),self.item("budget","Budget",Self.sheetType),self.item("talk","Talk",Self.slidesType),self.item("survey","Survey","application/vnd.google-apps.form")]])
            }
            return self.json(["files":[]])
        }
        let downloads = manager(drive,"exports")
        // Something of the person's own already has the name the export would get.
        try FileManager.default.createDirectory(atPath:downloads.directory,withIntermediateDirectories:true)
        let mine = URL(fileURLWithPath:downloads.directory).appendingPathComponent("Plan.docx")
        try Data("mine".utf8).write(to:mine)
        await downloads.enqueue([DriveFile(id:"plan",name:"Plan",mimeType:Self.docType),DriveFile(id:"work",name:"Work",mimeType:Self.folderType)])
        let base = downloads.directory
        try expect(Set(downloads.jobs.map { String($0.path.dropFirst(base.count)) }) == ["/Plan (2).docx","/Work/Notes.docx","/Work/Budget.xlsx","/Work/Talk.pptx"],"Wrong files: \(downloads.jobs.map(\.path))")
        try expect(downloads.toast?.contains("1 item skipped") == true,"Wrong summary: \(downloads.toast ?? "none")")
        try await wait("exports") { downloads.jobs.allSatisfy { [.completed,.failed].contains($0.status) } }
        for job in downloads.jobs {
            try expect(job.status == .completed,"\(job.file.name) failed: \(job.error ?? "")")
            try expect(try Data(contentsOf:job.destination) == exportBody(job.destination.pathExtension),"\(job.path) has the wrong format")
        }
        try expect(try Data(contentsOf:mine) == Data("mine".utf8),"An existing file was replaced")
        // Downloading the same Doc again asks first, as for any file already on this Mac.
        await downloads.enqueue([DriveFile(id:"plan",name:"Plan",mimeType:Self.docType)])
        try expect(downloads.repeats?.files.count == 1 && downloads.jobs.count == 4,"A finished export was queued again without asking")
    }
    func exportTooLarge() async throws {
        let drive = try await ready(), calls = Counter()
        StubProtocol.respond { request in
            guard request.url!.path.hasSuffix("/export") else { return StubReply(status:400) }
            calls.next(); return self.driveError(403,"exportSizeLimitExceeded")
        }
        let downloads = manager(drive,"export-limit")
        await downloads.enqueue([DriveFile(id:"big",name:"Big sheet",mimeType:Self.sheetType)])
        try await wait("refusal") { downloads.jobs.first?.status == .failed }
        try expect(downloads.jobs[0].error?.contains("10 MB") == true,"Unclear message: \(downloads.jobs[0].error ?? "none")")
        try expect(calls.value == 1,"Asked Google \(calls.value) times")
        try expect(!FileManager.default.fileExists(atPath:downloads.jobs[0].path),"Something was saved")
    }
    func exportRestarts() async throws {
        let drive = try await ready(), lookups = Counter()
        StubProtocol.respond { request in
            if let reply = self.exported(request) { return reply }
            lookups.next(); return StubReply(status:400)
        }
        let downloads = manager(drive,"export-restart")
        let job = DownloadJob(file:DriveFile(id:"talk",name:"Talk",mimeType:Self.slidesType),path:downloads.directory + "/Talk.pptx",status:.paused,received:4)
        try FileManager.default.createDirectory(atPath:downloads.directory,withIntermediateDirectories:true)
        try Data("half".utf8).write(to:job.partial); downloads.jobs = [job]; downloads.resume(job.id)
        try await wait("finish") { [.completed,.failed].contains(downloads.jobs[0].status) }
        try expect(downloads.jobs[0].status == .completed,downloads.jobs[0].error ?? "")
        try expect(try Data(contentsOf:job.destination) == exportBody("pptx"),"The old part was joined to the new export")
        try expect(lookups.value == 0,"Zefi asked for something other than the export")
    }
}
