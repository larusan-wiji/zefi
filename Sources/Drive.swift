import Foundation
import SwiftUI
import AppKit
import Security
import CryptoKit
import Network

// Messages are written in English and read from the language files, so they appear in the language of the Mac.
struct ZefiError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String.LocalizationValue) { self.message = String(localized:message) }
    // For text that is already in the right language, such as another error's description.
    init(verbatim message: String) { self.message = message }
}
struct OAuthClient: Codable {
    let client_id: String
    let client_secret: String?
}
struct OAuthFile: Codable { let installed: OAuthClient }
struct OAuthToken: Codable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int
    let scope: String?
    let token_type: String?
}
struct StoredToken: Codable {
    var access: String
    var refresh: String?
    var expiry: Date
    // The OAuth client that issued this token. Nil in tokens saved by older builds.
    var clientID: String? = nil
    // The permissions Google granted. Nil in tokens saved by older builds, which were read-only.
    var scope: String? = nil
}
enum Vault {
    static func load(_ key: String) -> Data? {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.zefi.personal", kSecAttrAccount as String: key]
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess else { return nil }
        return value as? Data
    }
    static func save(_ key: String, _ data: Data) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.zefi.personal", kSecAttrAccount as String: key]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = query; new[kSecValueData as String] = data
            guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else { throw ZefiError("Could not save your sign-in in the Keychain.") }
        } else if status != errSecSuccess { throw ZefiError("Could not update your sign-in in the Keychain.") }
    }
    static func remove(_ key: String) throws {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.zefi.personal", kSecAttrAccount as String: key] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ZefiError("Could not remove your sign-in from the Keychain.") }
    }
}
// Credential access is injectable so tests never touch the real Keychain.
struct CredentialStore {
    var load: (String) -> Data?
    var save: (String, Data) throws -> Void
    var remove: (String) throws -> Void
    static let keychain = CredentialStore(load: Vault.load, save: Vault.save, remove: Vault.remove)
    func value<T: Decodable>(_ key: String, as type: T.Type) -> T? { load(key).flatMap { try? JSONDecoder().decode(type, from: $0) } }
    func store<T: Encodable>(_ key: String, _ value: T) throws { try save(key, JSONEncoder().encode(value)) }
}
func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
}
func randomURLSafe(_ count: Int = 32) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
        bytes = (0..<count).map { _ in UInt8.random(in: 0...255) }
    }
    return base64URL(Data(bytes))
}
func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
final class OAuthCallback {
    private let queue = DispatchQueue(label: "zefi.oauth.callback")
    private var listener: NWListener?
    private var completed = false
    func cancel() { queue.async { self.completed = true; self.listener?.cancel(); self.listener = nil } }
    func start(state: String, ready: @escaping (UInt16) -> Void, result: @escaping (Result<String, Error>) -> Void) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        func finish(_ value: Result<String, Error>) {
            guard !self.completed else { return }
            self.completed = true; listener.cancel(); self.listener = nil
            result(value)
        }
        listener.stateUpdateHandler = { s in
            switch s {
            case .ready: if let port = listener.port { ready(port.rawValue) }
            case .failed(let error): finish(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let request = String(data: data ?? Data(), encoding: .utf8) ?? ""
                let path = request.components(separatedBy: " ").dropFirst().first ?? ""
                let components = URLComponents(string: "http://127.0.0.1" + path)
                let items = components?.queryItems ?? []
                let returnedState = items.first { $0.name == "state" }?.value
                let code = items.first { $0.name == "code" }?.value
                let error = items.first { $0.name == "error" }?.value
                let valid = returnedState == state && components?.path == "/"
                let success = valid && code != nil
                let heading = success ? String(localized:"You’re connected.") : String(localized:"Sign-in not completed."), next = String(localized:"Return to Zefi to continue.")
                let body = """
                <!doctype html><html><meta charset="utf-8"><title>Zefi</title><body style="font:18px -apple-system;padding:60px;background:#f5f5f7;color:#202126"><h1>\(escapeHTML(heading))</h1><p>\(escapeHTML(next))</p></body></html>
                """
                let response = "HTTP/1.1 \(success ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    if valid, let code { finish(.success(code)) }
                    else if valid, let error { finish(.failure(error == "access_denied" ? ZefiError("Google did not give Zefi access. Try again and choose Continue on Google’s page.") : ZefiError("Google sign-in: \(error)"))) }
                })
            }
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 180) { finish(.failure(ZefiError("Sign-in timed out. Try again."))) }
    }
}
struct DriveFile: Codable, Identifiable, Hashable {
    struct Capabilities: Codable, Hashable { var canDownload: Bool?; var canAddChildren: Bool?; var canMoveItemWithinDrive: Bool?; var canShare: Bool?; var canEdit: Bool? }
    struct ImageDetails: Codable, Hashable {
        var width: Int?; var height: Int?; var time: String?
        var cameraMake: String?; var cameraModel: String?; var lens: String?
        var exposureTime: Float?; var aperture: Float?; var focalLength: Float?; var isoSpeed: Int?; var exposureBias: Float?; var flashUsed: Bool?
    }
    struct VideoDetails: Codable, Hashable { var width: Int?; var height: Int?; var durationMillis: String? }
    var id: String
    var name: String
    var mimeType: String
    var size: String?
    var modifiedTime: String?
    var md5Checksum: String?
    var thumbnailLink: String?
    var resourceKey: String?
    var capabilities: Capabilities?
    var webViewLink: String?
    // Whether other people can open it, and whether Zefi added it.
    var shared: Bool?
    var isAppAuthorized: Bool?
    var folderColorRgb: String?
    // Zefi's own folder icon. Drive has none, so it is kept where only Zefi reads it.
    var appProperties: [String:String]?
    var symbol: String? { appProperties?["zefiSymbol"].flatMap { name in Self.folderSymbols.contains { $0.key == name } ? name : nil } }
    static let folderSymbols: KeyValuePairs<String,String> = ["photo":String(localized:"Photos"),"film":String(localized:"Videos"),"music.note":String(localized:"Music"),"doc.text":String(localized:"Documents"),"briefcase":String(localized:"Work"),"camera":String(localized:"Camera"),"airplane":String(localized:"Travel"),"house":String(localized:"Home"),"heart":String(localized:"Favourites"),"star":String(localized:"Starred"),"book":String(localized:"Reading"),"graduationcap":String(localized:"School"),"gamecontroller":String(localized:"Games"),"cart":String(localized:"Shopping"),"person.2":String(localized:"People")]
    // Google's folder colours, used until Drive has listed its own.
    static let palette = ["#ac725e","#d06b64","#f83a22","#fa573c","#ff7537","#ffad46","#42d692","#16a765","#7bd148","#b3dc6c","#fbe983","#fad165","#92e1c0","#9fe1e7","#9fc6e7","#4986e7","#9a9cff","#b99aff","#8f8f8f","#cabdbf","#cca6ac","#f691b2","#cd74e6","#a47ae2"]
    // Google's grey for folders without a chosen colour. Zefi shows those as macOS does.
    static let usualColor = "#8f8f8f"
    var color: String? { folderColorRgb.flatMap { $0.lowercased() == Self.usualColor ? nil : $0.lowercased() } }
    var imageMediaMetadata: ImageDetails?
    var videoMediaMetadata: VideoDetails?
    var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }
    var isNative: Bool { mimeType.hasPrefix("application/vnd.google-apps.") && !isFolder }
    // Google Docs, Sheets, Slides and Drawings have no file of their own, so Zefi saves a copy Google exports.
    struct ExportFormat: Hashable {
        let mimeType: String, ext: String
        var name: String {
            switch ext { case "docx": String(localized:"Word document"); case "xlsx": String(localized:"Excel workbook"); case "pptx": String(localized:"PowerPoint presentation"); default: String(localized:"PDF document") }
        }
    }
    static let exportFormats: [String:ExportFormat] = [
        "application/vnd.google-apps.document": ExportFormat(mimeType:"application/vnd.openxmlformats-officedocument.wordprocessingml.document",ext:"docx"),
        "application/vnd.google-apps.spreadsheet": ExportFormat(mimeType:"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",ext:"xlsx"),
        "application/vnd.google-apps.presentation": ExportFormat(mimeType:"application/vnd.openxmlformats-officedocument.presentationml.presentation",ext:"pptx"),
        "application/vnd.google-apps.drawing": ExportFormat(mimeType:"application/pdf",ext:"pdf"),
    ]
    var export: ExportFormat? { Self.exportFormats[mimeType] }
    var downloadable: Bool { !isFolder && (!isNative || export != nil) && capabilities?.canDownload != false }
    var downloadHelp: String {
        switch export?.ext {
        case "docx": String(localized:"Download as a Word document")
        case "xlsx": String(localized:"Download as an Excel workbook")
        case "pptx": String(localized:"Download as a PowerPoint presentation")
        case "pdf": String(localized:"Download as a PDF")
        default: String(localized:"Download the original file")
        }
    }
    // The name the download is saved under. An exported copy ends in its format's extension.
    var saveName: String {
        guard let export, !name.lowercased().hasSuffix("." + export.ext) else { return safeName(name) }
        return safeName(name + "." + export.ext)
    }
    var bytes: Int64? { size.flatMap(Int64.init) }
    var icon: String {
        if isFolder { return "folder.fill" }
        if mimeType.hasPrefix("video/") { return "film.fill" }
        if mimeType.hasPrefix("image/") { return "photo.fill" }
        if mimeType.hasPrefix("audio/") { return "waveform" }
        if mimeType.contains("pdf") { return "doc.richtext.fill" }
        return "doc.fill"
    }
}
struct DriveList: Codable { var nextPageToken: String?; var files: [DriveFile] }
struct DriveAbout: Codable { struct User: Codable { var displayName: String?; var emailAddress: String?; var photoLink: String? }; var user: User?; var storageQuota: DriveStorage?; var folderColorPalette: [String]? }
// Google leaves out the limit for accounts with unlimited storage.
struct DriveStorage: Codable, Equatable {
    var limit: String?
    var usage: String?
    var limitBytes: Int64? { limit.flatMap(Int64.init) }
    var usedBytes: Int64? { usage.flatMap(Int64.init) }
    // Drive does not report the plan itself. Free accounts have 15 GB, sometimes with a few GB of old bonuses.
    var isUpgraded: Bool { limit == nil ? usedBytes != nil : (limitBytes ?? 0) > 20 << 30 }
}
@MainActor final class DriveService: ObservableObject {
    @Published var client: OAuthClient?
    private(set) var hasBundledClient = false
    @Published var token: StoredToken?
    @Published var signingIn = false
    @Published var email = ""
    @Published private(set) var name = ""
    @Published private(set) var photo: NSImage?
    @Published private(set) var storage: DriveStorage?
    // The colours Google offers for folders.
    private(set) var folderColors: [String] = []
    var palette: [String] { (folderColors.isEmpty ? DriveFile.palette : folderColors).filter { $0.lowercased() != DriveFile.usualColor } }
    @Published var error: String?
    private var callback: OAuthCallback?
    private var refreshTask: Task<StoredToken, Error>?
    private var signInAttempt: UUID?
    private let credentials: CredentialStore
    let session: URLSession
    private let openURL: (URL) -> Void
    // Seconds to wait before retry n (from zero): 2, 4, 8, 16, then 32.
    let retryDelay: (Int) -> Double
    static var expiredMessage: String { String(localized:"Your Google session has expired. Sign in again to continue.") }
    static let fileFields = "id,name,mimeType,size,modifiedTime,md5Checksum,thumbnailLink,resourceKey,capabilities(canDownload,canAddChildren,canMoveItemWithinDrive,canShare,canEdit),webViewLink,shared,isAppAuthorized,folderColorRgb,appProperties,imageMediaMetadata(width,height,time,cameraMake,cameraModel,lens,exposureTime,aperture,focalLength,isoSpeed,exposureBias,flashUsed),videoMediaMetadata(width,height,durationMillis)"
    nonisolated static func bundledClient() -> OAuthClient? {
        guard let url = Bundle.main.url(forResource:"ZefiOAuthClient",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let configuration = try? JSONDecoder().decode(OAuthFile.self,from:data).installed,
              configuration.client_id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        return configuration
    }
    init(credentials: CredentialStore = .keychain, session: URLSession = .shared, bundled: OAuthClient? = DriveService.bundledClient(), openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, retryDelay: @escaping (Int) -> Double = { Double(2 << min($0, 4)) }) {
        self.credentials = credentials; self.session = session; self.openURL = openURL; self.retryDelay = retryDelay
        let storedClient = credentials.value("client", as: OAuthClient.self)
        client = bundled ?? storedClient
        hasBundledClient = bundled != nil
        // Never pair a saved refresh token with a different OAuth client.
        if let client, let saved = credentials.value("token", as: StoredToken.self), (saved.clientID ?? storedClient?.client_id) == client.client_id {
            token = saved
        }
        if token != nil { Task { await self.loadAccount() } }
    }
    var connected: Bool { token != nil }
    // Everyone starts read-only. The second permission is requested only when someone first adds a file,
    // and full access only when someone first moves a file that Zefi did not add.
    enum Access { case read, add, move }
    static let readScope = "https://www.googleapis.com/auth/drive.readonly", addScope = "https://www.googleapis.com/auth/drive.file", moveScope = "https://www.googleapis.com/auth/drive"
    private func granted(_ scope: String) -> Bool { token?.scope?.split(separator:" ").contains(Substring(scope)) == true }
    var canMoveAnything: Bool { granted(Self.moveScope) }
    var canAdd: Bool { granted(Self.addScope) || canMoveAnything }
    func importClient(_ url: URL) throws {
        guard !hasBundledClient else { throw ZefiError("This build already has a dedicated Google sign-in client.") }
        let configuration = try JSONDecoder().decode(OAuthFile.self, from: Data(contentsOf: url)).installed
        guard configuration.client_id.hasSuffix(".apps.googleusercontent.com") else { throw ZefiError("Choose a Google OAuth Desktop app JSON file.") }
        // Remove the old token first so it can never sit beside the new client.
        try credentials.remove("token")
        signOut()
        try credentials.store("client", configuration)
        client = configuration
    }
    func signOut() {
        refreshTask?.cancel(); refreshTask = nil
        token = nil; clearAccount()
        do { try credentials.remove("token") } catch { self.error = error.localizedDescription }
    }
    private func expireSession() {
        token = nil; clearAccount(); error = Self.expiredMessage
        try? credentials.remove("token")
    }
    func cancelSignIn() {
        guard signingIn else { return }
        signInAttempt = nil; callback?.cancel(); callback = nil; signingIn = false
    }
    func signIn(_ access: Access = .read) {
        guard let client, !signingIn else { return }
        signingIn = true; error = nil
        // A cancelled attempt must not open a browser, report an error or connect later.
        let attempt = UUID(); signInAttempt = attempt
        let state = randomURLSafe(), verifier = randomURLSafe(48)
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let callback = OAuthCallback(); self.callback = callback
        var redirect = ""
        let hint = connected ? email : ""
        // Refusing full access must not lose the permission to add files.
        let scopes = [Self.readScope] + (access == .add || (access == .move && canAdd) ? [Self.addScope] : []) + (access == .move ? [Self.moveScope] : [])
        do {
            try callback.start(state: state, ready: { port in
                redirect = "http://127.0.0.1:\(port)/"
                var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                components.queryItems = ["client_id":client.client_id,"redirect_uri":redirect,"response_type":"code","scope":scopes.joined(separator:" "),"code_challenge":challenge,"code_challenge_method":"S256","state":state,"access_type":"offline","prompt":"consent"].map { URLQueryItem(name: $0.key, value: $0.value) }
                if hint.contains("@") { components.queryItems?.append(URLQueryItem(name:"login_hint",value:hint)) }
                if let url = components.url { Task { @MainActor in if self.signInAttempt == attempt { self.openURL(url) } } }
            }, result: { result in
                Task { @MainActor in
                    guard self.signInAttempt == attempt else { return }
                    defer { if self.signInAttempt == attempt { self.signingIn = false; self.callback = nil; self.signInAttempt = nil } }
                    do {
                        let code = try result.get()
                        let token = try await self.exchange(["code":code,"code_verifier":verifier,"redirect_uri":redirect,"grant_type":"authorization_code"], client: client)
                        guard self.signInAttempt == attempt else { return }
                        try self.store(token, existingRefresh: nil, client: client, newSignIn: true)
                        if access == .move && !self.canMoveAnything { self.error = String(localized:"Google did not give Zefi permission to move files. Try again and tick that box on Google’s page.") }
                        if access == .add && !self.canAdd { self.error = String(localized:"Google did not give Zefi permission to add files. Try again and tick that box on Google’s page.") }
                        await self.loadAccount()
                    } catch { if self.signInAttempt == attempt { self.error = error.localizedDescription } }
                }
            })
        } catch { self.signingIn = false; self.callback = nil; self.signInAttempt = nil; self.error = error.localizedDescription }
    }
    private func exchange(_ values: [String:String], client: OAuthClient) async throws -> OAuthToken {
        var fields = values; fields["client_id"] = client.client_id
        if let secret = client.client_secret { fields["client_secret"] = secret }
        // application/x-www-form-urlencoded; escape '+' rather than using URL query encoding.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"; request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type"); request.httpBody = Data(body.utf8)
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data)
        return try JSONDecoder().decode(OAuthToken.self, from: data)
    }
    @discardableResult private func store(_ token: OAuthToken, existingRefresh: String?, client: OAuthClient, newSignIn: Bool = false) throws -> StoredToken {
        let stored = StoredToken(access: token.access_token, refresh: token.refresh_token ?? existingRefresh, expiry: Date().addingTimeInterval(Double(token.expires_in)), clientID: client.client_id, scope: token.scope ?? (newSignIn ? nil : self.token?.scope))
        try credentials.store("token", stored)
        if newSignIn {
            do { try credentials.store("client", client) }
            catch { try? credentials.remove("token"); throw error }
        }
        self.token = stored
        return stored
    }
    func accessToken(force: Bool = false) async throws -> String {
        guard let current = token, let client else { throw ZefiError("Connect Google Drive to continue.") }
        if !force && current.expiry.timeIntervalSinceNow > 90 { return current.access }
        if let refreshTask { return try await refreshTask.value.access }
        guard let refresh = current.refresh else { expireSession(); throw ZefiError(verbatim:Self.expiredMessage) }
        let task = Task { @MainActor () throws -> StoredToken in
            do {
                let updated = try await self.exchange(["grant_type":"refresh_token","refresh_token":refresh], client: client)
                try Task.checkCancellation()
                // A new sign-in finished first, so keep its token.
                if let latest = self.token, latest.refresh != refresh { return latest }
                return try self.store(updated, existingRefresh: refresh, client: client)
            } catch let failure as TransferError where failure.reason == "invalid_grant" {
                // Google rejected the saved login, so only a new sign-in can help.
                if self.token?.refresh == refresh { self.expireSession() }
                throw ZefiError(verbatim:Self.expiredMessage)
            }
        }
        refreshTask = task
        defer { if refreshTask == task { refreshTask = nil } }
        return try await task.value.access
    }
    // Patient requests also wait out connection drops; use them for background folder traversal.
    func request(path: String, query: [URLQueryItem], key: String? = nil, id: String? = nil, patient: Bool = false) async throws -> Data {
        var tries = 0
        while true {
            do { return try await requestOnce(path: path, query: query, key: key, id: id) }
            catch {
                let temporary = (error as? TransferError)?.retry == true || (patient && isConnectionError(error))
                guard temporary, tries < (patient ? 5 : 1) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(retryDelay(tries) * 1_000_000_000)); tries += 1
            }
        }
    }
    private func requestOnce(path: String, query: [URLQueryItem], key: String?, id: String?) async throws -> Data {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/" + path)!
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        if let key, let id { request.setValue("\(id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
        request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        var (data,response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            request.setValue("Bearer " + (try await accessToken(force: true)), forHTTPHeaderField: "Authorization")
            (data,response) = try await session.data(for: request)
        }
        try Self.check(response, data); return data
    }
    // An authorized request for file content, used by previews. Streaming callers add their own Range.
    func contentRequest(_ file: DriveFile, exportAs mimeType: String? = nil, forceRefresh: Bool = false) async throws -> URLRequest {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(file.id)" + (mimeType == nil ? "" : "/export"))!
        components.queryItems = mimeType.map { [URLQueryItem(name:"mimeType",value:$0)] } ?? [URLQueryItem(name:"alt",value:"media"),URLQueryItem(name:"supportsAllDrives",value:"true")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer " + (try await accessToken(force: forceRefresh)), forHTTPHeaderField: "Authorization")
        if let key = file.resourceKey { request.setValue("\(file.id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
        return request
    }
    nonisolated static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw failure(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        }
    }
    nonisolated static func failure(status: Int, data: Data) -> TransferError {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
        let details = root?["error"] as? [String:Any]
        let reason = (details?["errors"] as? [[String:Any]])?.first?["reason"] as? String ?? root?["error"] as? String
        let message = details?["message"] as? String ?? root?["error_description"] as? String ?? String(localized:"Request failed")
        // Drive reports some temporary rate limits as 403 rather than 429.
        let limited = status == 429 || (status == 403 && ["rateLimitExceeded","userRateLimitExceeded"].contains(reason))
        return TransferError(verbatim: "\(message) (\(status))", retry: limited || status == 408 || status >= 500, status: status, reason: reason)
    }
    private func clearAccount() { email = ""; name = ""; photo = nil; storage = nil }
    func loadAccount() async {
        guard let data = try? await request(path:"about", query:[.init(name:"fields",value:"user(displayName,emailAddress,photoLink),storageQuota(limit,usage),folderColorPalette")]), let about = try? JSONDecoder().decode(DriveAbout.self, from:data), let user = about.user, connected else { return }
        email = user.emailAddress ?? user.displayName ?? String(localized:"Google Drive"); name = user.displayName ?? ""; storage = about.storageQuota; folderColors = about.folderColorPalette ?? []
        // The photo is public, so it is requested without the access token, and only from Google.
        // Google's links end in a pixel size; ask for one that stays sharp in Settings.
        let link = user.photoLink?.replacingOccurrences(of:"=s[0-9]+$",with:"=s128",options:.regularExpression)
        guard let url = link.flatMap(URL.init(string:)), url.scheme == "https", url.host?.hasSuffix(".googleusercontent.com") == true else { photo = nil; return }
        let account = email
        guard let (image,response) = try? await session.data(from:url), (response as? HTTPURLResponse)?.statusCode == 200, connected, email == account else { return }
        photo = decodeImage(image,maxPixels:128)
    }
    func list(folder: DriveFile? = nil, shared: Bool = false, patient: Bool = false) async throws -> [DriveFile] {
        var result: [DriveFile] = []; var page: String?
        let q = folder.map { "'\($0.id)' in parents" } ?? (shared ? "sharedWithMe" : "'root' in parents")
        repeat {
            var params = [URLQueryItem(name:"q",value:"trashed = false and " + q), .init(name:"fields",value:"nextPageToken,files(\(Self.fileFields))"), .init(name:"pageSize",value:"1000"), .init(name:"orderBy",value:"folder,name_natural"), .init(name:"supportsAllDrives",value:"true"), .init(name:"includeItemsFromAllDrives",value:"true")]
            if let page { params.append(.init(name:"pageToken",value:page)) }
            let data = try await request(path:"files",query:params,key:folder?.resourceKey,id:folder?.id,patient:patient)
            let list = try JSONDecoder().decode(DriveList.self,from:data); result += list.files; page = list.nextPageToken
        } while page != nil
        return result
    }
    func resolve(_ text: String) async throws -> DriveFile {
        var input = text.trimmingCharacters(in:.whitespacesAndNewlines)
        // Browsers often copy addresses without the first part.
        if input.hasPrefix("drive.google.com/") || input.hasPrefix("docs.google.com/") { input = "https://" + input }
        var id = input; var key: String?
        if let url = URLComponents(string:input), let host = url.host {
            guard host == "drive.google.com" || host == "docs.google.com" else { throw ZefiError("Enter a Google Drive link.") }
            let parts = url.path.split(separator:"/").map(String.init)
            id = url.queryItems?.first { $0.name == "id" }?.value ?? ""
            if let i = parts.firstIndex(where:{ $0 == "folders" || $0 == "d" }), i+1 < parts.count { id = parts[i+1] }
            key = url.queryItems?.first { $0.name.lowercased() == "resourcekey" }?.value
        }
        guard !id.isEmpty, id.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95 }) else { throw ZefiError("Enter a valid Drive link or file ID.") }
        let data: Data
        do { data = try await request(path:"files/" + id, query:[.init(name:"fields",value:Self.fileFields),.init(name:"supportsAllDrives",value:"true")],key:key,id:id) }
        catch let failure as TransferError where failure.status == 404 { throw ZefiError("Nothing was found at this link. It may have been deleted, or not shared with this account.") }
        var file = try JSONDecoder().decode(DriveFile.self,from:data)
        if file.resourceKey == nil { file.resourceKey = key }
        return file
    }
}
