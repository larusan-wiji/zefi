import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let s = 1024
let space = CGColorSpace(name:CGColorSpace.sRGB)!
let ctx = CGContext(data:nil,width:s,height:s,bitsPerComponent:8,bytesPerRow:s*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
let rect = CGRect(x:100,y:100,width:824,height:824)
let shape = CGPath(roundedRect:rect,cornerWidth:190,cornerHeight:190,transform:nil)
ctx.setShadow(offset:CGSize(width:0,height:-20),blur:30,color:CGColor(red:0.02,green:0.05,blue:0.3,alpha:0.28))
ctx.addPath(shape); ctx.setFillColor(CGColor(red:0.03,green:0.21,blue:0.72,alpha:1));ctx.fillPath()
ctx.setShadow(offset:.zero,blur:0,color:nil)
ctx.saveGState();ctx.addPath(shape);ctx.clip()
let gradient = CGGradient(colorsSpace:space,colors:[CGColor(red:0.19,green:0.55,blue:1,alpha:1),CGColor(red:0.08,green:0.30,blue:0.94,alpha:1),CGColor(red:0.08,green:0.19,blue:0.73,alpha:1)] as CFArray,locations:[0,0.5,1])!
ctx.drawLinearGradient(gradient,start:CGPoint(x:180,y:940),end:CGPoint(x:830,y:100),options:[])
ctx.restoreGState()
let bolt = CGMutablePath()
bolt.move(to:CGPoint(x:262,y:570))
bolt.addLine(to:CGPoint(x:533,y:751))
bolt.addQuadCurve(to:CGPoint(x:570,y:715),control:CGPoint(x:576,y:766))
bolt.addLine(to:CGPoint(x:500,y:562))
bolt.addLine(to:CGPoint(x:750,y:562))
bolt.addQuadCurve(to:CGPoint(x:767,y:519),control:CGPoint(x:793,y:562))
bolt.addLine(to:CGPoint(x:484,y:283))
bolt.addQuadCurve(to:CGPoint(x:443,y:315),control:CGPoint(x:436,y:256))
bolt.addLine(to:CGPoint(x:523,y:480))
bolt.addLine(to:CGPoint(x:280,y:480))
bolt.addQuadCurve(to:CGPoint(x:262,y:570),control:CGPoint(x:210,y:488))
bolt.closeSubpath()
ctx.setShadow(offset:CGSize(width:0,height:-8),blur:12,color:CGColor(red:0,green:0.10,blue:0.4,alpha:0.2))
ctx.addPath(bolt);ctx.setFillColor(CGColor(gray:1,alpha:1));ctx.fillPath()
let image = ctx.makeImage()!
let writer = CGImageDestinationCreateWithURL(out as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(writer,image,nil);CGImageDestinationFinalize(writer)
