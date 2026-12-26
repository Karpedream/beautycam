// Draws the app icon in light, dark and tinted forms.
// Run: swiftc scripts/generate-icon.swift -o /tmp/generate-icon && /tmp/generate-icon BeautyCam/Assets.xcassets
import AppKit

let side: CGFloat = 1024
let center = CGPoint(x: side / 2, y: side / 2)
func rgb(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// A four-pointed sparkle.
func sparkle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let tips = [CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x + r, y: c.y), CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x - r, y: c.y)]
    path.move(to: tips[3])
    for (i, tip) in tips.enumerated() {
        let last = tips[(i + 3) % 4]
        func pull(_ p: CGPoint) -> CGPoint { CGPoint(x: c.x + (p.x - c.x) * 0.22, y: c.y + (p.y - c.y) * 0.22) }
        path.addCurve(to: tip, control1: pull(last), control2: pull(tip))
    }
    path.closeSubpath()
    return path
}

/// A viewfinder's corners around a large sparkle and a small one.
let symbol: CGPath = {
    let path = CGMutablePath()
    let reach: CGFloat = 292, arm: CGFloat = 128, bend: CGFloat = 96
    for (x, y) in [(1, 1), (1, -1), (-1, -1), (-1, 1)] as [(CGFloat, CGFloat)] {
        let corner = CGPoint(x: center.x + x * reach, y: center.y + y * reach)
        path.move(to: CGPoint(x: corner.x - x * (arm + bend), y: corner.y))
        path.addArc(tangent1End: corner, tangent2End: CGPoint(x: corner.x, y: corner.y - y * bend), radius: bend)
        path.addLine(to: CGPoint(x: corner.x, y: corner.y - y * (arm + bend)))
    }
    let shape = CGMutablePath()
    shape.addPath(path.copy(strokingWithWidth: 54, lineCap: .round, lineJoin: .round, miterLimit: 1))
    shape.addPath(sparkle(CGPoint(x: center.x - 26, y: center.y - 22), 206))
    shape.addPath(sparkle(CGPoint(x: center.x + 142, y: center.y + 146), 84))
    return shape
}()

func draw(back: [Int], front: [Int]) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func fill(_ colors: [Int]) {
        let gradient = CGGradient(colorsSpace: space, colors: colors.map(rgb) as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: side), end: CGPoint(x: side, y: 0), options: [])
    }
    fill(back)
    context.addPath(symbol)
    context.clip()
    fill(front)
    return context.makeImage()!
}

let brand = [0xFF9A7B, 0xF2598F, 0x7A4BE3]
let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "BeautyCam/Assets.xcassets")
    .appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var entries: [[String: Any]] = []
for (variant, image) in [("light", draw(back: brand, front: [0xFFFFFF, 0xFFFFFF])),
                         ("dark", draw(back: [0x2A2430, 0x121016], front: brand)),
                         ("tinted", draw(back: [0x000000, 0x000000], front: [0xFFFFFF, 0xB8B8B8]))] {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
        .write(to: folder.appendingPathComponent("\(variant).png"))
    var entry: [String: Any] = ["filename": "\(variant).png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]
    if variant != "light" { entry["appearances"] = [["appearance": "luminosity", "value": variant]] }
    entries.append(entry)
}
try JSONSerialization.data(withJSONObject: ["images": entries, "info": ["author": "xcode", "version": 1]] as [String: Any],
                           options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("Contents.json"))
