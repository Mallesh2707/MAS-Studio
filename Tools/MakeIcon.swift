import AppKit
import CoreText

// Draw at the destination pixel size so the Dock receives a distinct bitmap for each scale.
let output = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 330, nil)
let line = CTLineCreateWithAttributedString(NSAttributedString(string:"MAs", attributes:[.font:font]))
let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
let scale = 700 / ink.width
for base in [16,32,128,256,512] {
    for retina in [1,2] {
        let pixels = base * retina
        let ctx = CGContext(data:nil, width:pixels, height:pixels, bitsPerComponent:8, bytesPerRow:0,
                            space:CGColorSpace(name:CGColorSpace.sRGB)!,
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
        ctx.setFillColor(red:0.045,green:0.045,blue:0.045,alpha:1)
        ctx.addPath(CGPath(roundedRect:CGRect(x:62,y:62,width:900,height:900),cornerWidth:195,cornerHeight:195,transform:nil))
        ctx.fillPath()
        ctx.translateBy(x:512-ink.midX*scale,y:512-ink.midY*scale)
        ctx.scaleBy(x:scale,y:scale)
        ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
        let white = CTLineCreateWithAttributedString(NSAttributedString(string:"MAs",attributes:[.font:font,.foregroundColor:NSColor.white]))
        CTLineDraw(white,ctx)
        let data=NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
        let suffix=retina==2 ? "@2x" : ""
        try data.write(to:output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}
