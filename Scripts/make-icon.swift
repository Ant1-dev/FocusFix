// Renders FocusFix's app icon and writes the AppIcon asset catalog.
//
//   xcrun swift Scripts/make-icon.swift
//
// Design: macOS-style rounded square, blue→indigo gradient, white keyboard
// (the thing that stops working), with an orange notification dot.

import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("FocusFix/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size) / 1024 // design on a 1024 grid

    // Apple's macOS icon grid: 824pt body centered on 1024, corner radius ~185.
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(starting: NSColor(srgbRed: 0.33, green: 0.52, blue: 1.00, alpha: 1),
               ending: NSColor(srgbRed: 0.24, green: 0.25, blue: 0.86, alpha: 1))!
        .draw(in: shape, angle: -90)

    // Keyboard glyph.
    let config = NSImage.SymbolConfiguration(pointSize: 400 * s, weight: .medium)
        .applying(.init(paletteColors: [.white]))
    if let glyph = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let g = glyph.size
        glyph.draw(in: NSRect(x: (CGFloat(size) - g.width) / 2, y: (CGFloat(size) - g.height) / 2 - 20 * s,
                              width: g.width, height: g.height))
    }

    // Notification dot, top right, with a ring in the background color so it reads at small sizes.
    let dot = NSRect(x: 650 * s, y: 650 * s, width: 170 * s, height: 170 * s)
    NSColor(srgbRed: 0.30, green: 0.44, blue: 0.96, alpha: 1).setFill() // gradient color at the dot's height
    NSBezierPath(ovalIn: dot.insetBy(dx: -22 * s, dy: -22 * s)).fill()
    NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1).setFill()
    NSBezierPath(ovalIn: dot).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// (point size, scale)
let slots: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (points, scale) in slots {
    let pixels = points * scale
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(size: pixels).write(to: iconset.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}

let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconset.appendingPathComponent("Contents.json"))
try #"{"info":{"author":"xcode","version":1}}"#.data(using: .utf8)!
    .write(to: iconset.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("wrote \(slots.count) icons to \(iconset.path)")
