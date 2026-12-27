import AppKit

let directory = URL(fileURLWithPath: "build/Still.iconset")
try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
    for scale in 1...2 {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)!
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(pixels)/1024,y: CGFloat(pixels)/1024)
        func rgb(_ r: Int,_ g: Int,_ b: Int) -> NSColor {
            NSColor(srgbRed:CGFloat(r)/255,green:CGFloat(g)/255,blue:CGFloat(b)/255,alpha:1)
        }
        let base = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:191,yRadius:191)
        NSGradient(starting:rgb(20,21,24), ending:rgb(58,60,66))!.draw(in:base,angle:90)
        rgb(74,75,78).setStroke()
        base.lineWidth = 4
        base.stroke()
        ctx.translateBy(x:512,y:512)
        for i in 0..<3 {
            ctx.saveGState()
            ctx.rotate(by:CGFloat(2-i) * 0.145)
            ctx.translateBy(x: CGFloat(i-1) * 18, y: CGFloat(1-i) * 25)
            let frame = NSBezierPath(roundedRect:NSRect(x:-270,y:-220,width:540,height:410),xRadius:46,yRadius:46)
            ctx.setShadow(offset: CGSize(width:0,height:-12),blur:22,color:NSColor.black.withAlphaComponent(0.35).cgColor)
            [rgb(217,122,80),rgb(255,189,113),rgb(255,233,189)][i].setFill()
            frame.fill()
            if i == 2 {
                ctx.setShadow(offset:.zero,blur:0,color:nil)
                frame.addClip()
                rgb(255,156,67).setFill()
                NSBezierPath(ovalIn:NSRect(x:49,y:-10,width:144,height:144)).fill()
                let hill = NSBezierPath()
                hill.move(to:NSPoint(x:-290,y:0))
                hill.curve(to:NSPoint(x:280,y:-150),controlPoint1:NSPoint(x:0,y:50),controlPoint2:NSPoint(x:-30,y:-220))
                hill.line(to:NSPoint(x:280,y:-250))
                hill.line(to:NSPoint(x:-290,y:-250))
                rgb(212,102,68).setFill()
                hill.fill()
                let front = NSBezierPath()
                front.move(to:NSPoint(x:-280,y:-150))
                front.curve(to:NSPoint(x:280,y:-24),controlPoint1:NSPoint(x:38,y:-210),controlPoint2:NSPoint(x:94,y:5))
                front.line(to:NSPoint(x:280,y:-250))
                front.line(to:NSPoint(x:-280,y:-250))
                rgb(117,52,58).setFill()
                front.fill()
            }
            ctx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(name))
    }
}
