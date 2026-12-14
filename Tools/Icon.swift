import AppKit
let output = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
for base in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = base * scale
        let bmp = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,
                                    samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bmp)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
        let outer = NSBezierPath(roundedRect:NSRect(x:95,y:95,width:834,height:834),xRadius:188,yRadius:188)
        let blue = NSColor(srgbRed:0.055,green:0.25,blue:0.66,alpha:1)
        let aqua = NSColor(srgbRed:0.08,green:0.82,blue:0.77,alpha:1)
        NSGradient(starting:blue,ending:aqua)!.draw(in:outer,angle:64)
        NSColor.white.withAlphaComponent(0.3).setStroke()
        outer.lineWidth = 5
        outer.stroke()
        let plate = NSBezierPath(roundedRect:NSRect(x:218,y:246,width:588,height:178),xRadius:73,yRadius:73)
        NSColor.white.setFill()
        plate.fill()
        blue.setFill()
        NSBezierPath(ovalIn:NSRect(x:667,y:304,width:56,height:56)).fill()
        let slot = NSBezierPath(roundedRect:NSRect(x:292,y:313,width:236,height:40),xRadius:18,yRadius:18)
        slot.fill()
        func sparkle(_ x:CGFloat, _ y:CGFloat, _ r:CGFloat) {
            let p = NSBezierPath()
            p.move(to:.init(x:x,y:y+r))
            p.curve(to:.init(x:x+r,y:y),controlPoint1:.init(x:x+r*0.14,y:y+r*0.21),controlPoint2:.init(x:x+r*0.23,y:y+r*0.14))
            p.curve(to:.init(x:x,y:y-r),controlPoint1:.init(x:x+r*0.23,y:y-r*0.14),controlPoint2:.init(x:x+r*0.14,y:y-r*0.21))
            p.curve(to:.init(x:x-r,y:y),controlPoint1:.init(x:x-r*0.14,y:y-r*0.21),controlPoint2:.init(x:x-r*0.23,y:y-r*0.14))
            p.curve(to:.init(x:x,y:y+r),controlPoint1:.init(x:x-r*0.23,y:y+r*0.14),controlPoint2:.init(x:x-r*0.14,y:y+r*0.21))
            NSColor.white.setFill()
            p.fill()
        }
        sparkle(460,633,192)
        sparkle(687,722,84)
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bmp.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}
