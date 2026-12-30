import SwiftUI
import AppKit
import AVKit
import PDFKit
import QuickLookUI

struct PreviewView: View {
    let services: Services
    @Binding var showDetails: Bool
    @ObservedObject private var preview: PreviewModel
    init(services: Services,showDetails: Binding<Bool>) { self.services = services; _showDetails = showDetails; preview = services.preview }
    // Keeps the arrows clear of page text and scroll bars.
    private var gutter: CGFloat { preview.items.count > 1 ? 56 : 0 }
    var body: some View {
        HStack(spacing:0) {
            VStack(spacing:0) {
                stage.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            .background(.quaternary.opacity(0.35))
            .overlay(alignment:.leading) { arrow("chevron.left","Previous file",-1) }
            .overlay(alignment:.trailing) { arrow("chevron.right","Next file",1) }
            if showDetails, let file = preview.item?.file { Divider(); PreviewDetails(services:services,file:file,preview:preview).frame(width:250) }
        }
        .background { ArrowKeys { preview.step($0) } }
    }
    @ViewBuilder private func arrow(_ icon: String,_ name: LocalizedStringKey,_ step: Int) -> some View {
        if preview.items.indices.contains(preview.index + step) {
            Button { preview.step(step) } label: { Image(systemName:icon).font(.system(size:15,weight:.semibold)).frame(width:36,height:36).background(.regularMaterial,in:Circle()).contentShape(Circle()) }
                .buttonStyle(.plain).padding(12).help(name).accessibilityLabel(name)
        }
    }
    @ViewBuilder private var stage: some View {
        switch preview.content {
        case .image(let image): ZoomableImage(image:image).id(ObjectIdentifier(image)).accessibilityLabel(preview.item?.file.name ?? String(localized:"Image"))
        case .pdf(let document): PDFPreview(document:document).id(ObjectIdentifier(document)).padding(.horizontal,gutter)
        case .media(let player): PlayerPreview(player:player).id(ObjectIdentifier(player))
        case .document(let url): DocumentPreview(url:url).id(url).padding(.horizontal,gutter)
        case .loading(let progress):
            still {
                if let progress, progress > 0 { ProgressView(value:progress).frame(width:160).accessibilityLabel("Loading preview") }
                else { ProgressView().controlSize(.small).accessibilityLabel("Loading preview") }
            }
        case .confirm(let size): still { Text("This preview needs the whole file.").foregroundStyle(.secondary); Button("Load \(bytes(size))"){preview.load(confirmed:true)}.controlSize(.large) }
        case .unavailable(let reason,let canRetry): still { Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:380); if canRetry, services.drive.connected { Button("Try Again"){preview.load()}.buttonStyle(.link) } }
        }
    }
    // The thumbnail stands in while a file loads, or when it can't be shown.
    private func still<Below: View>(@ViewBuilder _ below: () -> Below) -> some View {
        VStack(spacing:16) {
            if let poster = preview.poster { Image(nsImage:poster).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:6)).frame(maxWidth:min(900,poster.size.width),maxHeight:poster.size.height) }
            else if let file = preview.item?.file { FileIcon(file:file).frame(width:96,height:96) }
            below()
        }.padding(.horizontal,64).padding(.vertical,24)
    }
}
private struct PreviewDetails: View {
    let services: Services
    var file: DriveFile
    @ObservedObject var preview: PreviewModel
    var body: some View {
        let facts = MediaFacts(file).adding(preview.item.flatMap { preview.facts[$0.id] })
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                if facts.hasCamera { camera(facts) }
                if facts.video != nil || facts.audio != nil || facts.frameRate != nil {
                    section(file.mimeType.hasPrefix("audio/") ? String(localized:"Audio") : String(localized:"Video")) {
                        if let value = facts.resolution { line("Resolution",value) }
                        if let value = facts.video { line(file.mimeType.hasPrefix("audio/") ? "Format" : "Codec",value + (facts.colour.map { " · \($0)" } ?? "")) }
                        if let value = facts.frameRate { line("Frame rate",value) }
                        if let value = facts.bitRate { line("Bit rate",value) }
                        if let value = file.duration { line("Length",value) }
                        if let value = facts.audio { line("Audio",value) }
                    }
                }
                section(facts.hasCamera || facts.video != nil || facts.audio != nil ? String(localized:"File") : nil) {
                    line("Kind",file.kindName)
                    if file.bytes != nil { line("Size",bytes(file.bytes)) }
                    if facts.video == nil && facts.audio == nil, let value = facts.resolution ?? file.dimensions { line(file.mimeType.hasPrefix("image/") ? "Resolution" : "Dimensions",value) }
                    if facts.video == nil && facts.audio == nil, let value = file.duration { line("Length",value) }
                    if let value = facts.taken { line("Taken",value.formatted(date:.long,time:.shortened)) }
                    if let value = file.modified { line("Modified",value.formatted(date:.long,time:.shortened)) }
                }
                if file.webViewLink != nil { Button("Open in Google Drive"){services.openInDrive(file)}.buttonStyle(.link) }
            }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    // Like Photos: the camera, its lens, and the exposure in one row.
    private func camera(_ facts: MediaFacts) -> some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:6) { Image(systemName:"camera").foregroundStyle(.secondary).accessibilityHidden(true); Text(facts.camera ?? String(localized:"Camera")).fontWeight(.semibold).lineLimit(2) }
                if let lens = facts.lens { Text(lens).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                if let resolution = facts.resolution { Text(resolution).font(.callout).foregroundStyle(.secondary) }
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            if !facts.exposure.isEmpty {
                Divider()
                HStack(spacing:0) {
                    ForEach(Array(facts.exposure.enumerated()),id:\.offset) { n,value in
                        if n > 0 { Divider().frame(height:14) }
                        Text(value).font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:.infinity)
                    }
                }.padding(.vertical,8).padding(.horizontal,4)
            }
            if let flash = facts.flash { Divider(); Text(Self.flash(flash)).font(.callout).foregroundStyle(.secondary).padding(.horizontal,12).padding(.vertical,7) }
        }
        .background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:10,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:10,style:.continuous).strokeBorder(.primary.opacity(0.1),lineWidth:0.5) }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(([facts.camera,facts.lens,facts.resolution] + facts.exposure.map { Optional($0) } + [facts.flash.map(Self.flash)]).compactMap { $0 }.joined(separator:", "))
    }
    @ViewBuilder private func section<Content: View>(_ title: String?,@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:12) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            content()
        }
    }
    private func line(_ name: LocalizedStringKey,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:2) { Text(name).font(.callout).foregroundStyle(.secondary); Text(value).textSelection(.enabled) }.accessibilityElement(children:.ignore).accessibilityLabel(Text(name) + Text(", " + value))
    }
    // MediaFacts records whether the flash fired as "Fired" or "Off".
    private static func flash(_ value: String) -> String { value == "Fired" ? String(localized:"Flash fired") : String(localized:"Flash off") }
}
// Left and right change file wherever focus is; lists, players and PDFs would otherwise take these keys.
private struct ArrowKeys: NSViewRepresentable {
    var step: (Int) -> Void
    final class Listener: NSView {
        var step: (Int) -> Void = { _ in }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty, event.keyCode == 123 || event.keyCode == 124 else { return event }
                self.step(event.keyCode == 123 ? -1 : 1); return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }
    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener,context: Context) { view.step = step }
    static func dismantleNSView(_ view: Listener,coordinator: ()) { view.stop() }
}
private struct PlayerPreview: NSViewRepresentable {
    var player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView { let view = AVPlayerView(); view.player = player; view.controlsStyle = .inline; view.videoGravity = .resizeAspect; view.showsFullScreenToggleButton = true; player.play(); return view }
    func updateNSView(_ view: AVPlayerView,context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView,coordinator: ()) { view.player?.pause(); view.player = nil }
}
private struct PDFPreview: NSViewRepresentable {
    var document: PDFDocument
    func makeNSView(context: Context) -> PDFView { let view = PDFView(); view.autoScales = true; view.backgroundColor = .clear; view.document = document; return view }
    func updateNSView(_ view: PDFView,context: Context) {}
}
private struct DocumentPreview: NSViewRepresentable {
    var url: URL
    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame:.zero,style:.normal) else { return NSView() }
        view.shouldCloseWithWindow = false; view.previewItem = url as NSURL; return view
    }
    func updateNSView(_ view: NSView,context: Context) {}
    static func dismantleNSView(_ view: NSView,coordinator: ()) { (view as? QLPreviewView)?.close() }
}
// Fits the window until you pinch or double-click to zoom.
private struct ZoomableImage: NSViewRepresentable {
    var image: NSImage
    final class Centered: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            guard let content = documentView?.frame else { return rect }
            if rect.width > content.width { rect.origin.x = (content.width - rect.width)/2 }
            if rect.height > content.height { rect.origin.y = (content.height - rect.height)/2 }
            return rect
        }
    }
    final class Scroller: NSScrollView {
        private var fitted: CGFloat = 0
        private var fit: CGFloat {
            guard let size = documentView?.frame.size, size.width > 0, size.height > 0 else { return 1 }
            return min(1,(frame.width - 24)/size.width,(frame.height - 24)/size.height)
        }
        override func layout() {
            super.layout()
            guard frame.width > 40, frame.height > 40 else { return }
            let untouched = fitted == 0 || abs(magnification - fitted) < 0.001, value = fit
            if untouched, abs(value - fitted) > 0.0001 { minMagnification = min(value,0.05); fitted = value; magnification = value }
        }
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2, let documentView else { return super.mouseDown(with:event) }
            let zoomed = magnification > fit * 1.01
            animator().setMagnification(zoomed ? fit : max(1,fit * 2.5),centeredAt:documentView.convert(event.locationInWindow,from:nil))
        }
    }
    func makeNSView(context: Context) -> Scroller {
        let view = Scroller(); view.contentView = Centered(); view.drawsBackground = false; view.contentView.drawsBackground = false
        view.hasVerticalScroller = true; view.hasHorizontalScroller = true; view.autohidesScrollers = true
        let picture = NSImageView(frame:NSRect(origin:.zero,size:image.size)); picture.image = image; picture.imageScaling = .scaleProportionallyUpOrDown
        picture.unregisterDraggedTypes()
        view.documentView = picture; view.allowsMagnification = true; view.maxMagnification = 8
        return view
    }
    func updateNSView(_ view: Scroller,context: Context) {}
}
