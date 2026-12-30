import Foundation
import AVFoundation
import ImageIO

// What the preview says about a photo, a video or a song: the camera and its settings, or the format inside the file.
// Google Drive knows the camera details without downloading anything. The rest comes from the file once it is open.
struct MediaFacts: Equatable {
    var camera, lens, iso, shutter, aperture, focal, bias, flash: String?
    var taken: Date?
    var resolution, frameRate, video, audio, bitRate, colour: String?
    var exposure: [String] { [iso,focal,bias,aperture,shutter].compactMap { $0 } }
    var hasCamera: Bool { camera != nil || lens != nil || !exposure.isEmpty }
    // Fills what is missing from another source, keeping what is already known.
    func adding(_ other: MediaFacts?) -> MediaFacts {
        guard let other else { return self }
        var merged = self
        let keys: [WritableKeyPath<MediaFacts,String?>] = [\.camera,\.lens,\.iso,\.shutter,\.aperture,\.focal,\.bias,\.flash,\.resolution,\.frameRate,\.video,\.audio,\.bitRate,\.colour]
        for key in keys where merged[keyPath:key] == nil { merged[keyPath:key] = other[keyPath:key] }
        if merged.taken == nil { merged.taken = other.taken }
        return merged
    }
    init() {}
    init(_ file: DriveFile) {
        if let photo = file.imageMediaMetadata {
            camera = Self.camera(photo.cameraMake,photo.cameraModel); lens = Self.clean(photo.lens)
            iso = photo.isoSpeed.map(Self.iso); shutter = photo.exposureTime.map { Self.shutter(Double($0)) }
            aperture = photo.aperture.map { Self.aperture(Double($0)) }; focal = photo.focalLength.map { Self.focal(Double($0)) }
            bias = photo.exposureBias.flatMap { Self.bias(Double($0)) }; flash = photo.flashUsed.map { $0 ? "Fired" : "Off" }
            taken = photo.time.flatMap(Self.exifDate)
            if let width = photo.width, let height = photo.height { resolution = Self.pixels(width,height) }
        }
        if let movie = file.videoMediaMetadata, let width = movie.width, let height = movie.height { resolution = Self.frame(width,height) }
    }
    // Reads a photo's own EXIF, for files Drive has no details for.
    static func photo(at url: URL) -> MediaFacts? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil), let all = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any] else { return nil }
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString:Any] ?? [:], tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString:Any] ?? [:]
        func number(_ key: CFString) -> Double? { (exif[key] as? NSNumber)?.doubleValue }
        var facts = MediaFacts()
        facts.camera = camera(tiff[kCGImagePropertyTIFFMake] as? String,tiff[kCGImagePropertyTIFFModel] as? String)
        facts.lens = clean(exif[kCGImagePropertyExifLensModel] as? String)
        facts.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first.map { iso($0.intValue) }
        facts.shutter = number(kCGImagePropertyExifExposureTime).map(shutter)
        facts.aperture = number(kCGImagePropertyExifFNumber).map(aperture)
        facts.focal = number(kCGImagePropertyExifFocalLength).map(focal)
        facts.bias = number(kCGImagePropertyExifExposureBiasValue).flatMap(bias)
        facts.flash = (exif[kCGImagePropertyExifFlash] as? NSNumber).map { $0.intValue & 1 == 1 ? "Fired" : "Off" }
        facts.taken = (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(exifDate)
        if let width = all[kCGImagePropertyPixelWidth] as? Int, let height = all[kCGImagePropertyPixelHeight] as? Int { facts.resolution = pixels(width,height) }
        facts.colour = (all[kCGImagePropertyProfileName] as? String).flatMap(clean)
        return facts
    }
    // Reads the tracks inside a video or audio file. Over a stream this needs only the file's index.
    static func media(_ asset: AVAsset) async -> MediaFacts? {
        guard let tracks = try? await asset.load(.tracks) else { return nil }
        var facts = MediaFacts()
        if let picture = tracks.first(where:{ $0.mediaType == .video }) {
            if let (size,transform,rate,data,formats) = try? await picture.load(.naturalSize,.preferredTransform,.nominalFrameRate,.estimatedDataRate,.formatDescriptions) {
                let shown = size.applying(transform); facts.resolution = frame(Int(abs(shown.width).rounded()),Int(abs(shown.height).rounded()))
                if rate > 0 { facts.frameRate = String(format:rate.truncatingRemainder(dividingBy:1) == 0 ? "%.0f fps" : "%.2f fps",rate) }
                if data > 0 { facts.bitRate = bits(Double(data)) }
                facts.video = formats.first.map { codec(CMFormatDescriptionGetMediaSubType($0)) }
            }
            if (try? await picture.load(.mediaCharacteristics))?.contains(.containsHDRVideo) == true { facts.colour = "HDR" }
        }
        if let sound = tracks.first(where:{ $0.mediaType == .audio }), let formats = try? await sound.load(.formatDescriptions), let format = formats.first {
            var words = [codec(CMFormatDescriptionGetMediaSubType(format))]
            if let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                if stream.mSampleRate > 0 { words.append(String(format:stream.mSampleRate.truncatingRemainder(dividingBy:1000) == 0 ? "%.0f kHz" : "%.1f kHz",stream.mSampleRate/1000)) }
                words.append([1:String(localized:"Mono"),2:String(localized:"Stereo"),6:"5.1",8:"7.1"][Int(stream.mChannelsPerFrame)] ?? String(localized:"\(Int(stream.mChannelsPerFrame)) channels"))
            }
            facts.audio = words.joined(separator:" · ")
            if facts.bitRate == nil, let data = try? await sound.load(.estimatedDataRate), data > 0 { facts.bitRate = bits(Double(data)) }
        }
        return facts
    }
    // Cameras often repeat their maker in the model name: "Canon" and "Canon EOS R5".
    static func camera(_ make: String?,_ model: String?) -> String? {
        let make = clean(make), model = clean(model)
        guard let model else { return make }
        guard let make, !model.lowercased().hasPrefix(make.lowercased().components(separatedBy:" ").first ?? make.lowercased()) else { return model }
        return make + " " + model
    }
    static func clean(_ text: String?) -> String? { text.map { $0.trimmingCharacters(in:.whitespacesAndNewlines.union(.controlCharacters)) }.flatMap { $0.isEmpty ? nil : $0 } }
    static func iso(_ value: Int) -> String { "ISO \(value)" }
    static func shutter(_ seconds: Double) -> String {
        guard seconds > 0 else { return "0 s" }
        if seconds >= 1 { return seconds.truncatingRemainder(dividingBy:1) == 0 ? "\(Int(seconds)) s" : String(format:"%.1f s",seconds) }
        let inverse = 1/seconds
        return inverse < 4 && abs(inverse - inverse.rounded()) > 0.05 ? String(format:"%.1f s",seconds) : "1/\(Int(inverse.rounded())) s"
    }
    static func aperture(_ value: Double) -> String { "ƒ/" + trim(value) }
    static func focal(_ value: Double) -> String { trim(value) + " mm" }
    static func bias(_ value: Double) -> String? { abs(value) < 0.05 ? nil : (value > 0 ? "+" : "−") + trim(abs(value)) + " EV" }
    static func trim(_ value: Double) -> String { value.truncatingRemainder(dividingBy:1) == 0 ? String(format:"%.0f",value) : String(format:"%.1f",value) }
    static func pixels(_ width: Int,_ height: Int) -> String {
        let megapixels = Double(width*height)/1_000_000
        return "\(width) × \(height)" + (megapixels >= 1 ? " · \(trim((megapixels*10).rounded()/10)) MP" : "")
    }
    static func frame(_ width: Int,_ height: Int) -> String {
        let short = min(width,height), long = max(width,height)
        let name = long >= 7600 ? "8K" : long >= 3800 ? "4K" : short >= 1440 ? "1440p" : short >= 1080 ? "1080p" : short >= 720 ? "720p" : nil
        return "\(width) × \(height)" + (name.map { " · \($0)" } ?? "")
    }
    static func bits(_ perSecond: Double) -> String { perSecond >= 1_000_000 ? String(format:"%.1f Mbit/s",perSecond/1_000_000) : String(format:"%.0f kbit/s",perSecond/1000) }
    static func codec(_ code: FourCharCode) -> String {
        let names: [String:String] = ["avc1":"H.264","avc3":"H.264","hvc1":"HEVC (H.265)","hev1":"HEVC (H.265)","dvh1":"HEVC, Dolby Vision","dvhe":"HEVC, Dolby Vision","av01":"AV1","vp09":"VP9","vp08":"VP8","mp4v":"MPEG-4","jpeg":"Motion JPEG",
            "apcn":"ProRes 422","apch":"ProRes 422 HQ","apcs":"ProRes 422 LT","apco":"ProRes 422 Proxy","ap4h":"ProRes 4444","ap4x":"ProRes 4444 XQ","aprn":"ProRes RAW","aprh":"ProRes RAW HQ",
            "aac ":"AAC","mp4a":"AAC","aach":"HE-AAC",".mp3":"MP3","alac":"Apple Lossless","flac":"FLAC","lpcm":"PCM","ac-3":"Dolby Digital","ec-3":"Dolby Digital Plus","opus":"Opus"]
        let text = String(bytes:[24,16,8,0].map { UInt8(code >> $0 & 255) },encoding:.macOSRoman) ?? "?"
        return names[text] ?? text.trimmingCharacters(in:.whitespaces).uppercased()
    }
    // Drive and EXIF both write "2024:05:01 12:34:56", in the camera's own time.
    static func exifDate(_ text: String) -> Date? {
        let reader = DateFormatter(); reader.locale = Locale(identifier:"en_US_POSIX"); reader.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return reader.date(from:String(text.prefix(19)))
    }
}
