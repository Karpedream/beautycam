// Regenerates the README picture from a screenshot of the app: swift scripts/generate-hero.swift screenshot.png
import AppKit

let folder = URL(fileURLWithPath: "docs/images")
let screenshot = NSImage(contentsOfFile: CommandLine.arguments[1])!
let icon = NSImage(contentsOf: folder.appendingPathComponent("icon.png"))!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func write(_ text: String, at point: NSPoint, size: CGFloat, weight: NSFont.Weight, ink: NSColor, centered: Bool = false) {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    let font = NSFont(descriptor: base.fontDescriptor.withDesign(.rounded)!, size: size)!
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
    string.draw(at: NSPoint(x: centered ? point.x - string.size().width / 2 : point.x, y: point.y))
}

let context = CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.interpolationQuality = .high
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

let canvas = NSRect(x: 0, y: 0, width: 1600, height: 1000)
rounded(canvas, 48).addClip()
NSGradient(starting: color(0xF0719B), ending: color(0x5B2A86))!.draw(in: canvas, angle: -50)

icon.draw(in: NSRect(x: 104, y: 664, width: 192, height: 192))
write("BeautyCam", at: NSPoint(x: 100, y: 478), size: 118, weight: .bold, ink: .white)
write("A camera with live beauty effects,", at: NSPoint(x: 106, y: 400), size: 42, weight: .medium, ink: color(0xFFFFFF, 0.9))
write("private on your device.", at: NSPoint(x: 106, y: 343), size: 42, weight: .medium, ink: color(0xFFFFFF, 0.9))

var x: CGFloat = 106
for device in ["iPhone", "iPad"] {
    let width = CGFloat(device.count) * 19 + 60
    color(0xFFFFFF, 0.16).setFill()
    rounded(NSRect(x: x, y: 200, width: width, height: 76), 22).fill()
    write(device, at: NSPoint(x: x + width / 2, y: 218), size: 32, weight: .semibold, ink: .white, centered: true)
    x += width + 18
}

let height: CGFloat = 860, width = height * screenshot.size.width / screenshot.size.height
let screen = NSRect(x: 1230 - width / 2, y: 70, width: width, height: height)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0x000000, 0.4)
shadow.shadowBlurRadius = 50
shadow.shadowOffset = NSSize(width: 0, height: -18)
shadow.set()
color(0x1C1A22).setFill()
rounded(screen.insetBy(dx: -11, dy: -11), 73).fill()
NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.saveGraphicsState()
rounded(screen, 62).addClip()
screenshot.draw(in: screen)
NSGraphicsContext.restoreGraphicsState()

try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: folder.appendingPathComponent("hero.png"))
