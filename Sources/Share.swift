import Foundation

// Who can open a file or folder, and folder colours. Changing either needs the same access as moving.
struct DrivePermission: Codable, Identifiable, Hashable {
    struct Detail: Codable, Hashable { var inherited: Bool? }
    var id: String
    var type: String
    var role: String
    var emailAddress: String?
    var displayName: String?
    var domain: String?
    var deleted: Bool?
    var permissionDetails: [Detail]?
    // Comes from a folder above, so it can only be changed there.
    var isInherited: Bool { permissionDetails.map { !$0.isEmpty && $0.allSatisfy { $0.inherited == true } } ?? false }
    var name: String { [displayName,emailAddress,domain].compactMap { $0 }.first { !$0.isEmpty } ?? String(localized:"Someone") }
}
enum ShareRole: String, CaseIterable, Identifiable {
    case reader, commenter, writer
    var id: String { rawValue }
    var title: String { switch self { case .reader: String(localized:"Viewer"); case .commenter: String(localized:"Commenter"); case .writer: String(localized:"Editor") } }
    static func title(_ role: String) -> String { ShareRole(rawValue:role)?.title ?? ["owner":String(localized:"Owner"),"organizer":String(localized:"Manager"),"fileOrganizer":String(localized:"Content manager")][role] ?? role.capitalized }
}
extension DriveService {
    // One change to a file, trying again when Google asks for a slower pace.
    func change(_ path: String,_ method: String,_ query: [URLQueryItem] = [],_ body: [String:Any]? = nil) async throws -> Data {
        var components = URLComponents(string:"https://www.googleapis.com/drive/v3/files/" + path)!
        components.queryItems = query + [.init(name:"supportsAllDrives",value:"true")]
        var request = URLRequest(url:components.url!); request.httpMethod = method
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject:body); request.setValue("application/json; charset=UTF-8",forHTTPHeaderField:"Content-Type") }
        var tries = 0
        while true {
            let (data,response) = try await send(request)
            do { try Self.check(response,data); return data }
            catch let failure as TransferError where failure.retry && tries < 3 { try await Task.sleep(nanoseconds:UInt64(retryDelay(tries) * 1_000_000_000)); tries += 1 }
        }
    }
    // Files Zefi added can be changed with the upload permission. Everything else needs full access.
    func canChange(_ files: [DriveFile]) -> Bool { canMoveAnything || (canAdd && files.allSatisfy { $0.isAppAuthorized == true }) }
    // Nil goes back to the usual colour.
    // Nil goes back to the usual colour, or no icon.
    func style(_ folder: DriveFile,color: String?,symbol: String?) async throws -> DriveFile {
        try JSONDecoder().decode(DriveFile.self,from:try await change(folder.id,"PATCH",[.init(name:"fields",value:Self.fileFields)],["folderColorRgb":color ?? DriveFile.usualColor,"appProperties":["zefiSymbol":symbol.map { $0 as Any } ?? NSNull()]]))
    }
    private static let permissionFields = "id,type,role,emailAddress,displayName,domain,deleted,permissionDetails(inherited)"
    func permissions(of file: DriveFile) async throws -> [DrivePermission] {
        struct Page: Decodable { var permissions: [DrivePermission]; var nextPageToken: String? }
        var all: [DrivePermission] = [], page: String?
        repeat {
            let next = try JSONDecoder().decode(Page.self,from:try await request(path:"files/\(file.id)/permissions",query:[.init(name:"fields",value:"nextPageToken,permissions(\(Self.permissionFields))"),.init(name:"pageSize",value:"100"),.init(name:"supportsAllDrives",value:"true")] + (page.map { [.init(name:"pageToken",value:$0)] } ?? []),key:file.resourceKey,id:file.id))
            all += next.permissions; page = next.nextPageToken
        } while page != nil
        return all.filter { $0.deleted != true }
    }
    // Google emails the person when `notify` is on.
    func share(_ file: DriveFile,with email: String,as role: ShareRole,notify: Bool,message: String) async throws {
        let note = notify && !message.isEmpty ? [URLQueryItem(name:"emailMessage",value:message)] : []
        _ = try await change("\(file.id)/permissions","POST",[.init(name:"sendNotificationEmail",value:notify ? "true" : "false")] + note,["type":"user","role":role.rawValue,"emailAddress":email])
    }
    func shareLink(_ file: DriveFile,as role: ShareRole) async throws { _ = try await change("\(file.id)/permissions","POST",[],["type":"anyone","role":role.rawValue,"allowFileDiscovery":false]) }
    func setRole(_ role: ShareRole,_ permission: DrivePermission,on file: DriveFile) async throws { _ = try await change("\(file.id)/permissions/\(permission.id)","PATCH",[],["role":role.rawValue]) }
    func unshare(_ permission: DrivePermission,on file: DriveFile) async throws { _ = try await change("\(file.id)/permissions/\(permission.id)","DELETE") }
    nonisolated static func explainShare(_ error: Error) -> String {
        guard let failure = error as? TransferError else { return error.localizedDescription }
        switch failure.reason {
        case "sharingRateLimitExceeded": return String(localized:"Google limits how much can be shared at once. Try again later.")
        case "invalidSharingRequest": return String(localized:"Google couldn’t share with that address. If it isn’t a Google account, turn on Send an email.")
        case "cannotRemoveInheritedPermission","cannotModifyInheritedPermission": return String(localized:"This access comes from the folder it’s in, so change it there.")
        default: return isRefusal(error) ? String(localized:"You don’t have permission to change who can open this.") : failure.localizedDescription
        }
    }
}
// One share window. Google keeps only the last of several changes made at once, so they go one at a time.
@MainActor final class ShareModel: ObservableObject {
    let file: DriveFile
    @Published private(set) var people: [DrivePermission] = []
    @Published private(set) var link: DrivePermission?
    @Published private(set) var loading = true
    @Published private(set) var busy = false
    @Published private(set) var problem: String?
    // Who can open it may be hidden from people who cannot change it.
    @Published private(set) var hidden = false
    private let drive: DriveService
    var changed: (DriveFile) -> Void = { _ in }
    init(file: DriveFile,drive: DriveService) { self.file = file; self.drive = drive }
    func load() async {
        do {
            let all = try await drive.permissions(of:file), order = ["owner":0,"organizer":1,"fileOrganizer":2,"writer":3,"commenter":4,"reader":5]
            people = all.filter { $0.type != "anyone" }.sorted { (order[$0.role] ?? 9,$0.name.lowercased()) < (order[$1.role] ?? 9,$1.name.lowercased()) }
            link = all.first { $0.type == "anyone" }; hidden = false
        } catch { hidden = DriveService.isRefusal(error); if !hidden { problem = DriveService.explainShare(error) } }
        loading = false
    }
    // Splits what was typed into addresses, and returns nothing if one of them is not an address.
    nonisolated static func addresses(_ text: String) -> [String]? {
        let parts = text.split { ",; \n\t".contains($0) }.map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ $0.range(of:#"^[^@<>"]+@[^@<>".]+(\.[^@<>".]+)+$"#,options:.regularExpression) != nil }) else { return nil }
        return NSOrderedSet(array:parts).array as? [String]
    }
    // Returns the addresses that were not shared, so they stay in the field.
    func invite(_ emails: [String],as role: ShareRole,notify: Bool,message: String) async -> [String] {
        var left = emails
        await perform { for email in emails { try await self.drive.share(self.file,with:email,as:role,notify:notify,message:message); left.removeFirst() } }
        return left
    }
    func setRole(_ role: ShareRole,_ person: DrivePermission) async { await perform { try await self.drive.setRole(role,person,on:self.file) } }
    func remove(_ person: DrivePermission) async { await perform { try await self.drive.unshare(person,on:self.file) } }
    // Nil means only the people listed.
    func setLink(_ role: ShareRole?) async {
        let link = link
        await perform {
            if let role, let link { try await self.drive.setRole(role,link,on:self.file) }
            else if let role { try await self.drive.shareLink(self.file,as:role) }
            else if let link { try await self.drive.unshare(link,on:self.file) }
        }
    }
    private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; problem = nil
        do { try await work() } catch { problem = DriveService.explainShare(error) }
        await load(); busy = false
        if !hidden { var now = file; now.shared = link != nil || people.count > 1; changed(now) }
    }
}
