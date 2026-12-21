#!/usr/bin/env swift
// Draws the HDRPlayer app icon (a dark squircle with an HDR-bright play
// button) and writes HDRPlayer.iconset/ + a 1024 px preview PNG.
//
// Usage: swift scripts/make-hdrplayer-icon.swift <output-directory>
// scripts/make-hdrplayer-app.sh turns the iconset into assets/HDRPlayer.icns.
import AppKit
import CoreGraphics

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
}

/// Apple-style squircle (superellipse) centred in the canvas.
func squircle(in rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2, c = rect.midX, d = rect.midY
    let steps = 360
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = d + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func drawIcon(_ ctx: CGContext) {
    // Design space is 1024 x 1024; the plate is 824 wide (Apple's grid).
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(in: plate)

    // Soft drop shadow under the plate.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.45))
    ctx.addPath(shape); ctx.setFillColor(rgb(0x0A0B14)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // 1. Deep night-blue base, lighter at the top.
    ctx.drawLinearGradient(gradient([(0, rgb(0x060712)), (0.5, rgb(0x0E1230)), (1, rgb(0x1B2257))]),
                           start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // 2. Spectral glow: violet lower-left, teal lower-right (wide gamut hint).
    ctx.drawRadialGradient(gradient([(0, rgb(0x7B3FF2, 0.55)), (1, rgb(0x7B3FF2, 0))]),
                           startCenter: CGPoint(x: 260, y: 210), startRadius: 0,
                           endCenter: CGPoint(x: 260, y: 210), endRadius: 470, options: [])
    ctx.drawRadialGradient(gradient([(0, rgb(0x16D6C8, 0.42)), (1, rgb(0x16D6C8, 0))]),
                           startCenter: CGPoint(x: 800, y: 230), startRadius: 0,
                           endCenter: CGPoint(x: 800, y: 230), endRadius: 430, options: [])

    // 3. HDR bloom: a hot warm-white core behind the play button.
    let bloom = CGPoint(x: 540, y: 520)
    ctx.drawRadialGradient(gradient([(0, rgb(0xFFE9C2, 0.55)), (0.25, rgb(0xFFB35E, 0.28)),
                                     (0.6, rgb(0xFF7A3D, 0.07)), (1, rgb(0xFF5A2A, 0))]),
                           startCenter: bloom, startRadius: 0, endCenter: bloom, endRadius: 340, options: [])

    // 4. The play button: a triangle with generously rounded corners.
    let radius: CGFloat = 58
    let p1 = CGPoint(x: 392, y: 742), p2 = CGPoint(x: 392, y: 298), p3 = CGPoint(x: 800, y: 520)
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2))
    tri.addArc(tangent1End: p2, tangent2End: p3, radius: radius)
    tri.addArc(tangent1End: p3, tangent2End: p1, radius: radius)
    tri.addArc(tangent1End: p1, tangent2End: p2, radius: radius)
    tri.closeSubpath()

    // glow around the button
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 80, color: rgb(0xFFB45A, 0.9))
    ctx.addPath(tri); ctx.setFillColor(rgb(0xFFF4E0)); ctx.fillPath()
    ctx.restoreGState()

    // button body: white -> warm cream
    ctx.saveGState()
    ctx.addPath(tri); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF)), (0.55, rgb(0xFFF3DE)), (1, rgb(0xFFD49A))]),
                           start: CGPoint(x: 392, y: 742), end: CGPoint(x: 800, y: 298), options: [])
    ctx.restoreGState()

    // 5. Luminance ladder under the button: dim to blazing, the SDR -> HDR idea.
    let barY: CGFloat = 215, barH: CGFloat = 26, gap: CGFloat = 14
    let segs: [(CGFloat, CGColor)] = [(0.28, rgb(0x6C7096)), (0.42, rgb(0x8E93BA)), (0.58, rgb(0xB9BEDD)),
                                      (0.76, rgb(0xE6E8F7)), (1.0, rgb(0xFFFFFF))]
    let barW: CGFloat = 72
    let total = CGFloat(segs.count) * barW + CGFloat(segs.count - 1) * gap
    var x = 512 - total / 2
    for (i, s) in segs.enumerated() {
        let r = CGRect(x: x, y: barY, width: barW, height: barH)
        ctx.saveGState()
        if i == segs.count - 1 { ctx.setShadow(offset: .zero, blur: 26, color: rgb(0xFFE3B0, 0.95)) }
        ctx.setFillColor(s.1)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        x += barW + gap
    }

    // 6. Glass sheen on the top edge.
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0.16)), (1, rgb(0xFFFFFF, 0))]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    // 7. Hairline rim light.
    ctx.saveGState()
    ctx.addPath(shape); ctx.setLineWidth(3)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.14)); ctx.strokePath()
    ctx.restoreGState()
}

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    drawIcon(ctx)
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = out.appendingPathComponent("HDRPlayer.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(size: 1024).write(to: out.appendingPathComponent("HDRPlayer-icon-1024.png"))
print("wrote \(iconset.path)")
