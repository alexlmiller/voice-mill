import AppKit
let space = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data:nil, width:1024, height:1024, bitsPerComponent:8, bytesPerRow:4096, space:space, bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
func paint(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->CGColor { CGColor(red:r,green:g,blue:b,alpha:1) }
let gradient = CGGradient(colorsSpace:space,colors:[paint(0.02,0.46,0.42),paint(0.01,0.14,0.19)] as CFArray, locations:[0,1])!
c.drawLinearGradient(gradient,start:CGPoint(x:100,y:1024),end:CGPoint(x:810,y:0),options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
c.translateBy(x:512,y:512)
for i in 0...3 {
    c.setFillColor(i % 2 == 0 ? paint(0.94,1,0.94) : paint(0.49,0.94,0.78))
    for (j,h) in [264,171,68].enumerated() {
        let x = CGFloat(3 + 88*j)
        let y = CGFloat(87)
        c.addPath(CGPath(roundedRect:CGRect(x:x,y:y,width:68,height:CGFloat(h)),cornerWidth:34,cornerHeight:34,transform:nil))
        c.fillPath()
    }
    c.rotate(by:.pi/2)
}
let bitmap = NSBitmapImageRep(cgImage:c.makeImage()!)
try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"App/Assets.xcassets/AppIcon.appiconset/Icon.png"))
