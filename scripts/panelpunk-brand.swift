import AppKit
import Foundation

let root = URL(fileURLWithPath: "Yomi/Assets.xcassets", isDirectory: true)
let red = NSColor(srgbRed: 1, green: 0.12, blue: 0.17, alpha: 1)
let black = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.045, alpha: 1)
func polygon(_ points: [CGPoint], _ color: NSColor) {
    let p = NSBezierPath()
    p.move(to: points[0])
    for point in points.dropFirst() { p.line(to: point) }
    p.close(); color.setFill(); p.fill()
}
func label(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
    let base = NSFont.systemFont(ofSize: size, weight: .black)
    let font = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
}
func bubble(x: CGFloat, y: CGFloat, scale: CGFloat, outline: NSColor) {
    func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: x+a*scale, y: y+b*scale) }
    polygon([p(12,15),p(28,100),p(150,112),p(134,29),p(65,22),p(0,0),p(30,31)], outline)
    polygon([p(34,42),p(43,86),p(132,95),p(122,43),p(61,36),p(24,16)], black)
    polygon([p(44,48),p(51,78),p(122,85),p(114,51),p(63,44),p(38,29)], red)
}
func render(_ w: Int, _ h: Int, background: NSColor?, _ draw: () -> Void) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: background == nil ? 4 : 3, hasAlpha: background == nil, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    if let background { background.setFill(); NSBezierPath(rect: CGRect(x: 0,y: 0,width: w,height: h)).fill() }
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:])!
}
func save(_ data: Data, _ path: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}
let icon = render(1024,1024,background: black) {
    for x in stride(from: 24, to: 1024, by: 32) {
        for y in stride(from: 24, to: 1024, by: 32) where x+y < 500 || x+y > 1550 {
            NSColor(white: 0.16, alpha: 1).setFill()
            NSBezierPath(ovalIn: CGRect(x:x,y:y,width:8,height:8)).fill()
        }
    }
    polygon([CGPoint(x:100,y:220),CGPoint(x:220,y:835),CGPoint(x:950,y:915),CGPoint(x:820,y:260),CGPoint(x:590,y:220),CGPoint(x:475,y:105),CGPoint(x:485,y:210)], .white)
    polygon([CGPoint(x:130,y:245),CGPoint(x:245,y:810),CGPoint(x:914,y:884),CGPoint(x:795,y:287),CGPoint(x:570,y:245),CGPoint(x:510,y:175),CGPoint(x:520,y:238)], black)
    label("PANEL", x: 190,y: 485,size: 204,color: .white)
    label("PUNK", x: 155,y: 275,size: 235,color: red)
}
try save(icon,"AppIcon.appiconset/AppIcon-Ink-1024.png")
try save(icon,"AppIcon-Paper.appiconset/AppIcon-Paper-1024.png")
try save(icon,"OnboardingIcon.imageset/AppIcon-Ink-1024.png")
func wordmark(_ light: Bool) -> Data {
    render(900,180,background:nil) {
        let ink = light ? black : NSColor.white
        bubble(x:15,y:20,scale:1.2,outline:ink)
        label("PANEL",x:210,y:25,size:110,color:ink)
        label("PUNK",x:565,y:25,size:110,color:red)
    }
}
func json(_ value: [String:Any], _ path: String) throws {
    try save(JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]),path)
}
let info: [String:Any] = ["author":"xcode","version":1]
try save(wordmark(true),"PanelPunkWordmark.imageset/light.png")
try save(wordmark(false),"PanelPunkWordmark.imageset/dark.png")
try json(["info":info,"images":[["idiom":"universal","filename":"light.png"],["idiom":"universal","filename":"dark.png","appearances":[["appearance":"luminosity","value":"dark"]]]]],"PanelPunkWordmark.imageset/Contents.json")
let launch = render(300,150,background:nil) {
    bubble(x:105,y:60,scale:0.6,outline:.white)
    label("PANEL",x:22,y:8,size:42,color:.white)
    label("PUNK",x:158,y:8,size:42,color:red)
}
try save(launch,"PanelPunkLaunch.imageset/logo.png")
try json(["info":info,"images":[["idiom":"universal","filename":"logo.png","scale":"1x"]]],"PanelPunkLaunch.imageset/Contents.json")
try json(["info":info,"colors":[["idiom":"universal","color":["color-space":"srgb","components":["red":"0.035","green":"0.035","blue":"0.045","alpha":"1.000"]]]]],"PanelPunkLaunchBackground.colorset/Contents.json")
