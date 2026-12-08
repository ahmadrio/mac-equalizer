// Menggambar icon MacEqualizer dengan CoreGraphics (tanpa aset eksternal).
// Dipanggil oleh scripts/make-icon.sh:  make-icon <folder.iconset> <preview.png>
//
// Desain: squircle gelap navy→indigo, 5 slider EQ vertikal dengan isi gradient
// cyan→magenta, knob putih, dan kurva respons cyan bercahaya yang melewati knob.
// Semua koordinat ditulis untuk kanvas 1024×1024 (origin kiri atas) lalu diskalakan,
// jadi tiap ukuran dirender ulang secara vektor, bukan hasil resize.

import CoreGraphics
import Foundation
import ImageIO

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

/// Squircle (superellipse n=5) ala bentuk icon macOS, di area 824×824 dengan margin 100.
func squirclePath() -> CGPath {
    let path = CGMutablePath()
    let c = CGPoint(x: 512, y: 512), r: CGFloat = 412, n: CGFloat = 5
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + r * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = c.y + r * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

/// Kurva Catmull-Rom (dikonversi ke bezier kubik) melewati semua titik.
func smoothPath(through p: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.move(to: p[0])
    for i in 0..<(p.count - 1) {
        let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        path.addCurve(to: p2, control1: c1, control2: c2)
    }
    return path
}

func render(size: Int) -> CGImage {
    let s = CGFloat(size) / 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    // Koordinat kiri-atas, satuan kanvas 1024.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: s, y: -s)

    let shape = squirclePath()

    // 1. Bayangan di bawah squircle (offset shadow ada di device space: y negatif = ke bawah).
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 28 * s, color: rgb(0x000000, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0x0B0D1F))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Latar: gradient vertikal + highlight lembut di atas.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x2B3178), rgb(0x161A45), rgb(0x0A0C1E)], [0, 0.5, 1]),
                           start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    ctx.drawRadialGradient(gradient([rgb(0x8C7BFF, 0.30), rgb(0x8C7BFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 512, y: 150), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 150), endRadius: 560, options: [])

    // 3. Slider: posisi knob membentuk kurva EQ "smile" (bass & treble naik).
    let xs: [CGFloat] = [242, 377, 512, 647, 782]
    let values: [CGFloat] = [0.80, 0.52, 0.34, 0.56, 0.86]
    let top: CGFloat = 250, bottom: CGFloat = 780, trackW: CGFloat = 38
    let knobs = zip(xs, values).map { CGPoint(x: $0, y: bottom - $1 * (bottom - top)) }

    for k in knobs {
        let track = CGRect(x: k.x - trackW / 2, y: top, width: trackW, height: bottom - top)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
        ctx.setFillColor(rgb(0xFFFFFF, 0.12))
        ctx.fillPath()

        ctx.saveGState()
        let fill = CGRect(x: track.minX, y: k.y, width: trackW, height: bottom - k.y)
        ctx.addPath(CGPath(roundedRect: fill, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0x3FE3FF), rgb(0x7A6BFF), rgb(0xD14BFF)], [0, 0.5, 1]),
                               start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
        ctx.restoreGState()
    }

    // 4. Kurva respons: diperpanjang ke tepi agar terasa seperti grafik frekuensi.
    let curvePoints = [CGPoint(x: 90, y: knobs[0].y - 40)] + knobs + [CGPoint(x: 934, y: knobs[4].y - 50)]
    let curve = smoothPath(through: curvePoints)
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setShadow(offset: .zero, blur: 36 * s, color: rgb(0x3FE3FF, 0.9))
    ctx.addPath(curve)
    ctx.setStrokeColor(rgb(0x5BE8FF))
    ctx.setLineWidth(16)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.addPath(curve)
    ctx.setStrokeColor(rgb(0xD9FAFF, 0.9))
    ctx.setLineWidth(5)
    ctx.strokePath()
    ctx.restoreGState() // lepas clip squircle

    // 5. Knob putih dengan bayangan, di atas kurva.
    for k in knobs {
        let r: CGFloat = 50
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6 * s), blur: 16 * s, color: rgb(0x000000, 0.5))
        ctx.addEllipse(in: CGRect(x: k.x - r, y: k.y - r, width: 2 * r, height: 2 * r))
        ctx.setFillColor(rgb(0xFFFFFF))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: k.x - r, y: k.y - r, width: 2 * r, height: 2 * r))
        ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xD5D9F2)], [0, 1]),
                               start: CGPoint(x: 0, y: k.y - r), end: CGPoint(x: 0, y: k.y + r), options: [])
        ctx.restoreGState()

        let dot: CGFloat = 13
        ctx.addEllipse(in: CGRect(x: k.x - dot, y: k.y - dot, width: 2 * dot, height: 2 * dot))
        ctx.setFillColor(rgb(0x6C63FF))
        ctx.fillPath()
    }

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        FileHandle.standardError.write("Gagal menulis \(url.path)\n".data(using: .utf8)!)
        exit(1)
    }
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("Pemakaian: make-icon <folder.iconset> <preview.png>\n".data(using: .utf8)!)
    exit(2)
}
let iconset = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
writePNG(render(size: 1024), to: URL(fileURLWithPath: args[2]))
print("Iconset: \(iconset.path)")
