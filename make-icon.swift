// Generates icon.png (1024×1024) for TextShot. Kept in-tree so the icon can be
// regenerated or tweaked without a design tool:  swift make-icon.swift
//
// Motif: a capture marquee around "가A" — Korean and Latin together, which is
// exactly what this tool exists to read. Emerald palette deliberately avoids
// AIShot's blue/purple so the two are distinguishable in ~/Applications.

import AppKit

let S: CGFloat = 1024
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

// Squircle body, sized like a stock macOS icon (824pt inside a 1024 canvas).
let inset: CGFloat = 100
let body = NSRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

ctx.saveGState()
squircle.setClip()
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(srgbRed: 0.16, green: 0.83, blue: 0.71, alpha: 1).cgColor,
                                   NSColor(srgbRed: 0.02, green: 0.47, blue: 0.51, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.maxY),
                       end: CGPoint(x: body.maxX, y: body.minY), options: [])

// Soft top-left sheen so the flat gradient reads as a physical surface.
let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [NSColor(white: 1, alpha: 0.22).cgColor,
                                NSColor(white: 1, alpha: 0).cgColor] as CFArray,
                       locations: [0, 1])!
ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: body.minX + 180, y: body.maxY - 120),
                       startRadius: 0, endCenter: CGPoint(x: body.minX + 180, y: body.maxY - 120),
                       endRadius: 620, options: [])
ctx.restoreGState()

// Capture marquee: four corner brackets rather than a dashed frame, which stays
// legible when the icon is scaled down to 16pt in the Finder sidebar.
let m: CGFloat = 236          // bracket box inset from the canvas edge
let arm: CGFloat = 118
let box = NSRect(x: m, y: m, width: S - m * 2, height: S - m * 2)
NSColor(white: 1, alpha: 0.95).setStroke()
let brackets = NSBezierPath()
brackets.lineWidth = 42
brackets.lineCapStyle = .round
brackets.lineJoinStyle = .round
for (cx, cy, dx, dy) in [(box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0),
                         (box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1.0, 1.0)]
    as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
    brackets.move(to: NSPoint(x: cx + dx * arm, y: cy))
    brackets.line(to: NSPoint(x: cx, y: cy))
    brackets.line(to: NSPoint(x: cx, y: cy + dy * arm))
}
brackets.stroke()

// "가A" — the two scripts this tool is tuned for.
let label = "가A"
let font = NSFont(name: "AppleSDGothicNeo-Bold", size: 238)
    ?? NSFont.systemFont(ofSize: 238, weight: .bold)
let attrs: [NSAttributedString.Key: Any] = [
    .font: font, .foregroundColor: NSColor.white, .kern: -8,
]
let str = NSAttributedString(string: label, attributes: attrs)
let sz = str.size()
str.draw(at: NSPoint(x: (S - sz.width) / 2, y: (S - sz.height) / 2 + 6))

NSGraphicsContext.restoreGraphicsState()

let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("icon.png")
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: out)
print("wrote \(out.path)")
