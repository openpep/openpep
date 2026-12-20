// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
// Draws the background of the DMG window: the site's colours, an arrow from the app to Aplicativos and the
// OpenPEP bird in the footer. Writes background.png and background@2x.png (660 × 400 points) for tiffutil.
// The icon centres it assumes, (165, 190) and (495, 190) from the top left, are set by scripts/mac-dmg.mjs.
// Usage: mac-dmg-background <mark.png> <out-dir>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let mark = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write(Data("uso: mac-dmg-background <marca.png> <pasta>\n".utf8)); exit(1)
}
let out = URL(fileURLWithPath: arguments[2])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let width: CGFloat = 660, height: CGFloat = 400

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}
func text(_ string: String, size: CGFloat, weight: NSFont.Weight, _ hex: UInt32, centeredAt x: CGFloat, baseline y: CGFloat) {
    let attributed = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(hex),
                                                                     .kern: size * -0.01])
    attributed.draw(at: NSPoint(x: x - attributed.size().width / 2, y: y))
}

/// Drawn in points with the origin at the bottom left (AppKit); Finder places icons from the top left.
func draw(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high

    NSGradient(starting: color(0xf7f8f3), ending: color(0xe9eee6))!.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)
    text("Para instalar, arraste o Assinador até Aplicativos", size: 17, weight: .semibold, 0x102c25, centeredAt: width / 2, baseline: height - 52)

    // The arrow runs from the app (left) to Aplicativos (right), arching over the space between the icons.
    let start = NSPoint(x: 256, y: 222), end = NSPoint(x: 392, y: 226)
    let control1 = NSPoint(x: 294, y: 258), control2 = NSPoint(x: 356, y: 258)
    let path = NSBezierPath()
    path.move(to: start)
    path.curve(to: end, controlPoint1: control1, controlPoint2: control2)
    path.lineWidth = 5
    path.lineCapStyle = .round
    path.setLineDash([0.1, 12], count: 2, phase: 0)
    color(0x102c25, 0.55).setStroke()
    path.stroke()
    // The head follows the curve's last tangent, a little past its end so it doesn't touch the last dot.
    let along = atan2(end.y - control2.y, end.x - control2.x), spread = 0.6, length = 17.0
    let tip = NSPoint(x: end.x + 11 * cos(along), y: end.y + 11 * sin(along))
    let head = NSBezierPath()
    head.move(to: NSPoint(x: tip.x - length * cos(along - spread), y: tip.y - length * sin(along - spread)))
    head.line(to: tip)
    head.line(to: NSPoint(x: tip.x - length * cos(along + spread), y: tip.y - length * sin(along + spread)))
    head.lineWidth = 5
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    color(0x102c25, 0.55).setStroke()
    head.stroke()

    // Footer: the site's green with the bird and the yellow accent.
    color(0x102c25).setFill()
    NSRect(x: 0, y: 0, width: width, height: 64).fill()
    color(0xf2d84e).setFill()
    NSRect(x: 0, y: 64, width: width, height: 3).fill()
    // The bird's dark ring would vanish on the green, so it sits on a light disc, as in the app icon.
    color(0xf4f5ef).setFill()
    NSBezierPath(ovalIn: NSRect(x: 22, y: 7, width: 50, height: 50)).fill()
    mark.draw(in: NSRect(x: 26, y: 11, width: 42, height: 42), from: .zero, operation: .sourceOver, fraction: 1)
    let brand = NSMutableAttributedString(string: "OpenPEP", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .bold),
                                                                          .foregroundColor: color(0xf4f5ef), .kern: -0.6])
    brand.append(NSAttributedString(string: " Assinador", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .regular),
                                                                       .foregroundColor: color(0xf2d84e), .kern: -0.3]))
    brand.draw(at: NSPoint(x: 80, y: 22))
    let note = NSAttributedString(string: "Assinatura ICP-Brasil no seu Mac", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .regular),
                                                                                          .foregroundColor: color(0xbdcec5)])
    note.draw(at: NSPoint(x: width - 24 - note.size().width, y: 25))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try draw(scale: 1).write(to: out.appendingPathComponent("background.png"))
try draw(scale: 2).write(to: out.appendingPathComponent("background@2x.png"))
