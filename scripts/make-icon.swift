// Renders the Keepwise app icon (1024px PNG). Usage: swift make-icon.swift out.png
import AppKit

let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: 100, dy: 100)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.29, green: 0.36, blue: 0.95, alpha: 1),
                    NSColor(calibratedRed: 0.62, green: 0.29, blue: 0.86, alpha: 1)])!.draw(in: path, angle: -60)

func symbol(_ name: String, _ pt: CGFloat, _ color: NSColor, at p: NSPoint) {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: .semibold).applying(.init(paletteColors: [color]))
    guard let s = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
    s.draw(in: NSRect(x: p.x - s.size.width / 2, y: p.y - s.size.height / 2, width: s.size.width, height: s.size.height))
}
symbol("photo.stack.fill", 400, .white, at: NSPoint(x: 490, y: 530))
symbol("sparkles", 190, NSColor(calibratedRed: 1, green: 0.86, blue: 0.35, alpha: 1), at: NSPoint(x: 720, y: 720))
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
