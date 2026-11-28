// Draws NoCap's app icon and writes AppIcon.icns next to this file.
// Run with: swift make-icon.swift
import AppKit

let S: CGFloat = 1024
func color(_ w: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(white: w, alpha: a) }
let orange = NSColor(srgbRed: 1.0, green: 0x7A / 255.0, blue: 0x45 / 255.0, alpha: 1)

func rr(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }

func draw() {
    // Plate: soft charcoal, the standard macOS icon shape.
    let plate = NSRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = rr(plate, 186)
    NSGradient(colors: [color(0.20), color(0.11)])!.draw(in: platePath, angle: -90)
    color(1, 0.10).setStroke(); platePath.lineWidth = 3; platePath.stroke()

    // Folder back with its tab: frosted glass.
    let body = NSRect(x: 232, y: 250, width: 560, height: 400)
    let tab = NSRect(x: 262, y: 590, width: 210, height: 120)
    let back = NSBezierPath()
    back.append(rr(tab, 44))
    back.append(rr(body, 64))
    back.windingRule = .nonZero
    color(1, 0.16).setFill(); back.fill()

    // Three shots standing in the folder; the newest is the one accent.
    let tiles: [(NSRect, NSColor)] = [
        (NSRect(x: 286, y: 430, width: 196, height: 150), color(1, 0.55)),
        (NSRect(x: 414, y: 452, width: 196, height: 150), color(1, 0.80)),
        (NSRect(x: 542, y: 474, width: 196, height: 150), orange),
    ]
    for (r, c) in tiles {
        let p = rr(r, 26)
        c.setFill(); p.fill()
        color(0, 0.18).setStroke(); p.lineWidth = 2; p.stroke()
    }

    // Folder front: a brighter pane of glass over the lower part.
    let front = NSRect(x: 232, y: 250, width: 560, height: 250)
    let frontPath = rr(front, 64)
    NSGradient(colors: [color(1, 0.46), color(1, 0.30)])!.draw(in: frontPath, angle: -90)
    color(1, 0.55).setStroke(); frontPath.lineWidth = 3; frontPath.stroke()
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
draw()
NSGraphicsContext.current = nil

let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("NoCap.iconset")
try? FileManager.default.removeItem(at: tmp)
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
let master = tmp.appendingPathComponent("icon_512x512@2x.png")
try! rep.representation(using: .png, properties: [:])!.write(to: master)
func run(_ args: [String]) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
    p.standardOutput = FileHandle.nullDevice; try! p.run(); p.waitUntilExit()
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512)] {
    run(["/usr/bin/sips", "-z", "\(px)", "\(px)", master.path, "--out", tmp.appendingPathComponent("icon_\(name).png").path])
}
run(["/usr/bin/iconutil", "-c", "icns", tmp.path, "-o", dir.appendingPathComponent("AppIcon.icns").path])
print("Wrote AppIcon.icns")
