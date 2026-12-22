// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
// Draws the OpenPEP Assinador icon from the OpenPEP mark: the bird on a light macOS plate with a small
// "signed" seal, written as an .iconset for iconutil; with rx, the seal of the OpenPEP Rx.
// Usage: mac-icon <mark.png> <out.iconset> [rx]
import AppKit

let arguments = CommandLine.arguments
guard (3...4).contains(arguments.count), let mark = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write(Data("uso: mac-icon <marca.png> <saida.iconset>\n".utf8)); exit(1)
}
let out = URL(fileURLWithPath: arguments[2])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// The icon drawn on a 1024-point grid (macOS: an 824-point plate centred, room below for the shadow).
func draw(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.interpolationQuality = .high

    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.28)
    shadow.shadowBlurRadius = 22
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    color(0xffffff).setFill()
    plate.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    plate.addClip()
    NSGradient(starting: color(0xffffff), ending: color(0xeef1e8))!.draw(in: plate, angle: -90)
    mark.draw(in: NSRect(x: 172, y: 178, width: 680, height: 680), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    // The seal: the site's green with its yellow tick, at the lower right, over the plate's edge.
    let seal = NSBezierPath(ovalIn: NSRect(x: 640, y: 110, width: 250, height: 250))
    NSGraphicsContext.saveGraphicsState()
    let sealShadow = NSShadow()
    sealShadow.shadowColor = color(0x000000, 0.25)
    sealShadow.shadowBlurRadius = 12
    sealShadow.shadowOffset = NSSize(width: 0, height: -4)
    sealShadow.set()
    color(0x102c25).setFill()
    seal.fill()
    NSGraphicsContext.restoreGraphicsState()
    color(0xffffff).setStroke()
    seal.lineWidth = 14
    seal.stroke()
    if arguments.count == 4 {
        let font = NSFont(descriptor: NSFont.systemFont(ofSize: 124, weight: .bold).fontDescriptor.withDesign(.rounded)!, size: 124)!
        let letters = NSAttributedString(string: "Rx", attributes: [.font: font, .foregroundColor: color(0xf2d84e)]), box = letters.size()
        letters.draw(at: NSPoint(x: 765 - box.width / 2, y: 235 - box.height / 2))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
    let tick = NSBezierPath()
    tick.move(to: NSPoint(x: 703, y: 238))
    tick.line(to: NSPoint(x: 748, y: 192))
    tick.line(to: NSPoint(x: 830, y: 288))
    tick.lineWidth = 34
    tick.lineCapStyle = .round
    tick.lineJoinStyle = .round
    color(0xf2d84e).setStroke()
    tick.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(pixels: size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(pixels: size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
