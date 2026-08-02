// Derives icon.png from art/icon-source.jpg:  swift make-icon.swift
//
// The source artwork renders the icon sitting on a desktop mock-up, so the
// squircle has to be cut out of the scene and re-masked — otherwise the app
// icon carries a slice of fake Finder window in its corners. Output follows the
// macOS icon grid: 824pt of artwork centred in a 1024pt canvas, corners cut to
// the standard radius so everything outside the squircle is transparent.

import AppKit

// Squircle bounds measured in the 1024×1024 source (top-left origin) by walking
// the luminance step at each edge: x 163…846, y 166…844. Inset a few pixels so
// the desk surface the artwork sits on cannot bleed into the bottom edge.
let crop = (x: 172, y: 172, side: 666)

// macOS icon grid. The mask radius is a hair wider than the artwork's own
// corner curve, so the cut bites into the rim rather than leaving background.
let canvas: CGFloat = 1024
let content: CGFloat = 824
let radius: CGFloat = 185

let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let srcURL = here.appendingPathComponent("art/icon-source.jpg")
guard let loaded = NSImage(contentsOf: srcURL)?
    .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write("cannot read \(srcURL.path)\n".data(using: .utf8)!)
    exit(1)
}
guard let square = loaded.cropping(to: CGRect(x: crop.x, y: crop.y,
                                              width: crop.side, height: crop.side)) else {
    FileHandle.standardError.write("crop out of bounds\n".data(using: .utf8)!)
    exit(1)
}

let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

let inset = (canvas - content) / 2
let body = CGRect(x: inset, y: inset, width: content, height: content)
ctx.saveGState()
NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).setClip()
ctx.interpolationQuality = .high
ctx.draw(square, in: body)
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

let out = here.appendingPathComponent("icon.png")
let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: out)
print("wrote \(out.path)")
