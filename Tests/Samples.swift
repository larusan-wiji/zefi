import AppKit
import AVFoundation
import PDFKit

// Real sample media, generated locally, for preview tests.
enum Samples {
    static func image(_ width: Int,_ height: Int,hue: CGFloat = 0.6) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
        let rect = NSRect(x:0,y:0,width:width,height:height)
        NSGradient(starting:NSColor(hue:hue,saturation:0.7,brightness:0.9,alpha:1),ending:NSColor(hue:hue+0.15,saturation:0.6,brightness:0.35,alpha:1))!.draw(in:rect,angle:60)
        NSColor.white.withAlphaComponent(0.5).setFill(); NSBezierPath(ovalIn:NSRect(x:width/5,y:height/4,width:height/2,height:height/2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using:.jpeg,properties:[.compressionFactor:0.8])!
    }
    static func pdf(_ text: String) -> Data {
        let data = NSMutableData(); var box = CGRect(x:0,y:0,width:595,height:842)
        let context = CGContext(consumer:CGDataConsumer(data:data)!,mediaBox:&box,nil)!
        for page in 1...2 {
            context.beginPDFPage(nil); NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:false)
            ("\(text) — page \(page)" as NSString).draw(at:NSPoint(x:60,y:740),withAttributes:[.font:NSFont.systemFont(ofSize:26,weight:.bold)])
            NSGraphicsContext.restoreGraphicsState(); context.endPDFPage()
        }
        context.closePDF(); return data as Data
    }
    static func video(at url: URL,seconds: Int = 4) async throws -> Data {
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:640,AVVideoHeightKey:360])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:640,kCVPixelBufferHeightKey as String:360])
        writer.add(input); guard writer.startWriting() else { throw writer.error! }; writer.startSession(atSourceTime:.zero)
        for frame in 0..<(seconds*15) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds:5_000_000) }
            var buffer: CVPixelBuffer?; CVPixelBufferCreate(nil,640,360,kCVPixelFormatType_32BGRA,nil,&buffer)
            CVPixelBufferLockBaseAddress(buffer!,[]); let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to:UInt8.self), stride = CVPixelBufferGetBytesPerRow(buffer!)
            for y in 0..<360 { for x in 0..<640 { let p = base + y*stride + x*4; p[0] = UInt8((x+frame*6)%256); p[1] = UInt8(y*255/360); p[2] = 170; p[3] = 255 } }
            CVPixelBufferUnlockBaseAddress(buffer!,[]); adaptor.append(buffer!,withPresentationTime:CMTime(value:Int64(frame),timescale:15))
        }
        input.markAsFinished(); await writer.finishWriting(); return try Data(contentsOf:url)
    }
}
