import SwiftUI
import AppKit

extension Color {
    // Google writes colours as #rrggbb.
    init?(hex: String) {
        guard hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(),radix:16) else { return nil }
        self.init(.sRGB,red:Double(value >> 16 & 255)/255,green:Double(value >> 8 & 255)/255,blue:Double(value & 255)/255)
    }
}
// The macOS folder, in the colour chosen in Drive, with Zefi's icon pressed into it like Finder's.
struct FolderIcon: View {
    var color: String?
    var symbol: String? = nil
    var body: some View {
        let icon = Image(nsImage:NSWorkspace.shared.icon(for:.folder)).resizable().scaledToFit()
        Group { if let color = color.flatMap(Color.init(hex:)) { icon.saturation(0).brightness(0.16).colorMultiply(color) } else { icon } }
            .overlay {
                if let symbol {
                    GeometryReader { box in
                        let side = min(box.size.width,box.size.height)
                        if side >= 24 {
                            Image(systemName:symbol).font(.system(size:side*0.3,weight:.semibold)).foregroundStyle(.black.opacity(0.32))
                                .shadow(color:.white.opacity(0.35),radius:0,y:side*0.008)
                                .frame(maxWidth:.infinity,maxHeight:.infinity).offset(y:side*0.07)
                        }
                    }.accessibilityHidden(true)
                }
            }
    }
}
// Colours from Google's palette, and an icon. Used when making a folder and when changing one.
struct FolderStylePicker: View {
    var colors: [String]
    @Binding var color: String?
    @Binding var symbol: String?
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            VStack(alignment:.leading,spacing:8) {
                heading("Colour")
                LazyVGrid(columns:Array(repeating:GridItem(.fixed(22),spacing:8),count:13),alignment:.leading,spacing:8) {
                    swatch(nil,Color(.sRGB,red:0.36,green:0.68,blue:0.96),String(localized:"Standard colour"))
                    ForEach(Array(colors.enumerated()),id:\.element) { n,value in swatch(value,Color(hex:value) ?? .gray,String(localized:"Colour \(n + 1)")) }
                }
            }
            VStack(alignment:.leading,spacing:8) {
                heading("Icon")
                LazyVGrid(columns:Array(repeating:GridItem(.fixed(36),spacing:8),count:8),alignment:.leading,spacing:8) {
                    icon(nil,"nosign",String(localized:"No icon"))
                    ForEach(Array(DriveFile.folderSymbols),id:\.key) { icon($0.key,$0.key,$0.value) }
                }
                Text("Icons show in Zefi. Colours show everywhere in Google Drive.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func heading(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout.weight(.medium)).foregroundStyle(.secondary) }
    private func swatch(_ value: String?,_ fill: Color,_ name: String) -> some View {
        let chosen = color?.lowercased() == value?.lowercased()
        return Button { color = value } label: {
            Circle().fill(fill).frame(width:22,height:22)
                .overlay { if chosen { Image(systemName:"checkmark").font(.system(size:10,weight:.bold)).foregroundStyle(.white).shadow(color:.black.opacity(0.5),radius:1) } }
                .overlay { Circle().strokeBorder(.primary.opacity(chosen ? 0.85 : 0.12),lineWidth:chosen ? 2 : 1) }.contentShape(Circle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(chosen ? .isSelected : [])
    }
    private func icon(_ value: String?,_ image: String,_ name: String) -> some View {
        let chosen = symbol == value
        return Button { symbol = value } label: {
            Image(systemName:image).font(.system(size:15)).foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(value == nil ? .tertiary : .secondary)).frame(width:36,height:36)
                .background(chosen ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.primary.opacity(0.05)),in:RoundedRectangle(cornerRadius:8,style:.continuous))
                .overlay { RoundedRectangle(cornerRadius:8,style:.continuous).strokeBorder(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),lineWidth:1.5) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
// Explains full access before Google does, then waits for the answer.
struct AccessRequest: View {
    @ObservedObject var drive: DriveService
    var why: String
    var cancel: () -> Void
    // Called once Google has said yes for the same account.
    var allowed: () -> Void
    @LegacyState private var asked: String?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(drive.signingIn ? "Finish in your browser" : "Let Zefi make changes?").font(.title3.weight(.semibold))
            Text(drive.signingIn ? String(localized:"Choose the same Google account there, then come back to Zefi.") : String(localized:"\(why) needs full access to your Drive, so Google will show a stronger warning. Zefi only changes what you ask it to."))
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("Cancel"){asked = nil; drive.cancelSignIn(); cancel()}.keyboardShortcut(.cancelAction)
                if !drive.signingIn { Button("Continue"){asked = drive.email; drive.signIn(.move)}.keyboardShortcut(.defaultAction) }
            }
        }
        .onChange(of:drive.signingIn) { _,busy in
            guard let account = asked, !busy else { return }
            if drive.canMoveAnything && drive.email == account { allowed() } else { cancel() }
        }
    }
}
struct ColorRequest: Identifiable { let id = UUID(); let folders: [DriveFile] }
struct ColorSheet: View {
    let services: Services
    let request: ColorRequest
    @ObservedObject private var drive: DriveService
    @LegacyState private var allowed = false
    @LegacyState private var color: String?
    @LegacyState private var symbol: String?
    @LegacyState private var saving = false
    @LegacyState private var problem: String?
    @Environment(\.dismiss) private var dismiss
    init(services: Services,request: ColorRequest) {
        self.services = services; self.request = request; drive = services.drive
        _color = LegacyState(initialValue:request.folders.first?.color); _symbol = LegacyState(initialValue:request.folders.first?.symbol)
    }
    private var changed: Bool { request.folders.contains { $0.color != color?.lowercased() || $0.symbol != symbol } }
    var body: some View {
        Group { if drive.canChange(request.folders) || allowed { chooser } else { AccessRequest(drive:drive,why:String(localized:"Changing a folder’s colour or icon"),cancel:{dismiss()},allowed:{allowed = true}) } }.padding(22).frame(width:440)
    }
    private var chooser: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:12) {
                FolderIcon(color:color,symbol:symbol).frame(width:48,height:48)
                VStack(alignment:.leading,spacing:2) {
                    Text("Colour & Icon").font(.title3.weight(.semibold))
                    Text(request.folders.count == 1 ? request.folders[0].name : String(localized:"\(request.folders.count) folders")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            FolderStylePicker(colors:drive.palette,color:$color,symbol:$symbol)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer()
                Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save"){save()}.keyboardShortcut(.defaultAction).disabled(!changed || saving)
            }
        }
    }
    private func save() {
        saving = true; problem = nil
        Task {
            defer { saving = false }
            do { for folder in request.folders { services.browser.update(try await drive.style(folder,color:color,symbol:symbol)) }; dismiss() }
            catch { problem = DriveService.isRefusal(error) ? String(localized:"You don’t have permission to change this folder.") : error.localizedDescription }
        }
    }
}
// Who can open a file or folder. It follows Drive's own window: invite, people, then the link.
struct ShareSheet: View {
    let services: Services
    @StateObject private var model: ShareModel
    @ObservedObject private var drive: DriveService
    @LegacyState private var emails = ""
    @LegacyState private var role = ShareRole.reader
    @LegacyState private var notify = true
    @LegacyState private var message = ""
    @LegacyState private var asking = false
    @LegacyState private var copied = false
    @Environment(\.dismiss) private var dismiss
    init(services: Services,file: DriveFile) { self.services = services; drive = services.drive; _model = StateObject(wrappedValue:ShareModel(file:file,drive:services.drive)) }
    private var hasAccess: Bool { drive.canChange([model.file]) }
    // Google's answer can reflect a missing permission, so it only counts once Zefi has full access.
    private var canShare: Bool { hasAccess && !model.hidden && !(drive.canMoveAnything && model.file.capabilities?.canShare == false) }
    var body: some View {
        Group { if asking { AccessRequest(drive:drive,why:String(localized:"Changing who can open something"),cancel:{asking = false},allowed:{asking = false; Task { await model.load() }}) } else { content } }
            .padding(22).frame(width:480)
            .task { model.changed = { [weak browser = services.browser] in browser?.update($0) }; await model.load() }
    }
    private var content: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                FileIcon(file:model.file).frame(width:32,height:32)
                Text("Share “\(model.file.name)”").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                if model.busy { ProgressView().controlSize(.small) }
            }
            if canShare { invite }
            else if !hasAccess && !model.loading {
                HStack(spacing:12) { Text("To change who can open this, Zefi needs full access to your Drive.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true); Spacer(minLength:0); Button("Allow…"){asking = true} }
            }
            if model.loading { ProgressView().frame(maxWidth:.infinity,minHeight:90).accessibilityLabel("Loading people") }
            else if model.hidden { Text("Only people who can share this can see who has access.").foregroundStyle(.secondary) }
            else { people; general }
            if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                if let link = model.file.webViewLink { Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link,forType:.string); copied = true } label: { Label(copied ? "Link Copied" : "Copy Link",systemImage:copied ? "checkmark" : "link") } }
                Spacer()
                if !emails.isEmpty && canShare {
                    Button("Cancel"){emails = ""; message = ""}
                    Button(notify ? "Send" : "Share"){send()}.keyboardShortcut(.defaultAction).disabled(model.busy || ShareModel.addresses(emails) == nil)
                } else { Button("Done"){dismiss()}.keyboardShortcut(.defaultAction) }
            }
        }
        // Escape closes the window from anywhere in it.
        .background { Button("Close"){dismiss()}.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
    @ViewBuilder private var invite: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:8) {
                TextField("Add people by email",text:$emails).textFieldStyle(.roundedBorder).controlSize(.large)
                Picker("Role",selection:$role) { ForEach(ShareRole.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            }
            if !emails.isEmpty {
                Toggle("Send an email",isOn:$notify)
                if notify { TextField("Message (optional)",text:$message,axis:.vertical).lineLimit(2...4).textFieldStyle(.roundedBorder) }
            }
        }
    }
    private var people: some View {
        VStack(alignment:.leading,spacing:8) {
            heading("People with access")
            let list = VStack(spacing:0) { ForEach(model.people) { person in row(person) } }
            // A long list scrolls instead of growing the window.
            if model.people.count > 4 { ScrollView { list }.frame(height:196) } else { list }
        }
    }
    private func row(_ person: DrivePermission) -> some View {
        HStack(spacing:10) {
            Image(systemName:person.type == "user" ? "person.crop.circle.fill" : "person.2.circle.fill").font(.system(size:26)).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:1) {
                Text(person.emailAddress != nil && person.emailAddress == drive.email ? String(localized:"\(person.name) (you)") : person.name).lineLimit(1).truncationMode(.middle)
                if let email = person.emailAddress, email != person.name { Text(email).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength:8)
            if canShare, let role = ShareRole(rawValue:person.role), !person.isInherited {
                Menu(role.title) {
                    ForEach(ShareRole.allCases) { new in Button { Task { await model.setRole(new,person) } } label: { if new == role { Label(new.title,systemImage:"checkmark") } else { Text(new.title) } }.disabled(new == role) }
                    Divider(); Button("Remove Access",role:.destructive){Task { await model.remove(person) }}
                }.menuStyle(.borderlessButton).fixedSize().disabled(model.busy).accessibilityLabel("\(person.name), \(role.title)")
            } else { Text(ShareRole.title(person.role)).foregroundStyle(.secondary).help(person.isInherited ? String(localized:"This access comes from the folder it’s in") : "") }
        }.padding(.vertical,6)
    }
    private var general: some View {
        VStack(alignment:.leading,spacing:8) {
            heading("General access")
            HStack(spacing:10) {
                Image(systemName:model.link == nil ? "lock.circle.fill" : "globe").font(.system(size:model.link == nil ? 26 : 22)).frame(width:28).foregroundStyle(model.link == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:1) {
                    if canShare && model.link?.isInherited != true {
                        Menu(model.link == nil ? "Restricted" : "Anyone with the link") {
                            Button("Restricted"){Task { await model.setLink(nil) }}.disabled(model.link == nil)
                            Button("Anyone with the link"){Task { await model.setLink(.reader) }}.disabled(model.link != nil)
                        }.menuStyle(.borderlessButton).fixedSize().disabled(model.busy)
                    } else { Text(model.link == nil ? "Restricted" : "Anyone with the link") }
                    Text(model.link.map { "Anyone on the internet with the link can \(["reader":"view","commenter":"comment","writer":"edit"][$0.role] ?? "open it")" } ?? "Only people with access can open the link").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength:8)
                if canShare, let link = model.link, !link.isInherited, let role = ShareRole(rawValue:link.role) {
                    Menu(role.title) { ForEach(ShareRole.allCases) { new in Button(new.title){Task { await model.setLink(new) }}.disabled(new == role) } }.menuStyle(.borderlessButton).fixedSize().disabled(model.busy).accessibilityLabel("Link, \(role.title)")
                }
            }
        }
    }
    private func heading(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout.weight(.semibold)) }
    private func send() {
        guard let list = ShareModel.addresses(emails) else { return }
        Task { let left = await model.invite(list,as:role,notify:notify,message:message); emails = left.joined(separator:", "); if left.isEmpty { message = "" } }
    }
}
