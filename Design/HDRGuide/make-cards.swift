// Draws the pictures on the four HDR cards (HDRGuideView.swift) into the asset catalog's HDRGuide1…4 (RAW-350).
//
//   swiftc -O Design/HDRGuide/make-cards.swift -o /tmp/make-cards && /tmp/make-cards PixelLoupe/Resources/Assets.xcassets
//
// All four use one landscape, made up here in linear light with a sun many times brighter than SDR white, so the histogram,
// the stops' colors and the SDR rendition are worked out from its values the way the app does it.

import AppKit
import CoreImage

typealias RGB = SIMD3<Float>
let side = 1400   // twice the pictures' 700 pixels, then reduced
let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAf])

func clamp(_ x: Float, _ low: Float = 0, _ high: Float = 1) -> Float { min(max(x, low), high) }
func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t) }
func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB { a + (b - a) * t }
func peak(_ c: RGB) -> Float { max(c.x, c.y, c.z) }

// MARK: Noise

func hash(_ x: Int, _ y: Int, _ seed: Int) -> Float {
    var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263 &+ seed &* 1_442_695_041)
    h = (h ^ (h >> 13)) &* 1_274_126_177
    return Float((h ^ (h >> 16)) & 0xFFFF) / 65535
}
func noise(_ x: Float, _ y: Float, _ seed: Int) -> Float {
    let i = Int(x.rounded(.down)), j = Int(y.rounded(.down))
    let f = x - Float(i), g = y - Float(j), u = f * f * (3 - 2 * f), v = g * g * (3 - 2 * g)
    let a = hash(i, j, seed), b = hash(i + 1, j, seed), c = hash(i, j + 1, seed), d = hash(i + 1, j + 1, seed)
    return (a + (b - a) * u) * (1 - v) + (c + (d - c) * u) * v
}
func fbm(_ x: Float, _ y: Float, _ seed: Int, octaves: Int = 5, ridged: Bool = false) -> Float {
    var sum: Float = 0, amplitude: Float = 0.5, scale: Float = 1
    for o in 0..<octaves {
        let n = noise(x * scale, y * scale, seed + o * 17)
        sum += amplitude * (ridged ? 1 - abs(2 * n - 1) : n)
        amplitude *= 0.5; scale *= 2.03
    }
    return sum
}

// MARK: The landscape

let sun = SIMD2<Float>(0.60, 0.455), shore: Float = 0.66

/// The sky, the sun and the mountains at (x, y), y down, both 0…1.
func land(_ x: Float, _ y: Float) -> RGB {
    let d = ((x - sun.x) * (x - sun.x) + (y - sun.y) * (y - sun.y)).squareRoot()
    let height = clamp(y / shore)
    var c = mix(RGB(0.035, 0.075, 0.23), RGB(0.30, 0.20, 0.34), smooth(0.05, 0.6, height))
    c = mix(c, RGB(0.95, 0.40, 0.17), smooth(0.45, 0.95, height))
    c += RGB(1.0, 0.50, 0.18) * 0.85 * exp(-d / 0.22)
    // Clouds in long bands, lit from below near the sun.
    let warp = fbm(x * 3, y * 6, 5) * 0.5
    let cloud = smooth(0.47, 0.72, fbm(x * 2.6 + warp, y * 10 + warp * 1.6, 11, octaves: 6)) * smooth(0.0, 0.10, y) * (1 - smooth(0.50, 0.62, y))
    let lit = exp(-d / 0.24), edge = clamp((fbm(x * 2.6 + warp, (y + 0.014) * 10 + warp * 1.6, 11, octaves: 6) - 0.47) * 4)
    let cloudColor = mix(RGB(0.20, 0.14, 0.27), RGB(2.7, 0.95, 0.30), clamp(lit * (1.25 - 0.7 * edge)))
    c = mix(c, cloudColor, cloud * 0.85)
    c += RGB(1.0, 0.66, 0.34) * 5.5 * exp(-d / 0.042)
    if d < 0.034 { c = mix(c, RGB(15, 12.5, 8.5), 1 - smooth(0.029, 0.034, d)) }

    // Ridges, far to near: base, height, roughness, haze.
    let ridges: [(base: Float, tall: Float, scale: Float, seed: Int, haze: Float)] = [
        (0.585, 0.33, 2.7, 31, 0.50), (0.622, 0.24, 3.9, 47, 0.26), (0.657, 0.13, 5.4, 63, 0.10),
    ]
    for (n, ridge) in ridges.enumerated() {
        func top(_ x: Float) -> Float {
            let valley = 0.34 + 0.66 * smooth(0.03, 0.34, abs(x - sun.x - 0.015))
            return ridge.base - ridge.tall * valley * (fbm(x * ridge.scale, Float(n) * 7.3, ridge.seed, octaves: 8, ridged: true) - 0.22)
        }
        let t = top(x)
        guard y > t else { continue }
        let depth = y - t
        // The rock's relief, lit from the sun's side; snow on the high, gentle parts of the two far ridges.
        let reach: Float = n == 0 ? 15 : 19, seed = ridge.seed + 5
        func relief(_ x: Float, _ y: Float) -> Float { fbm(x * reach + 0.35 * fbm(x * 9, y * 9, seed + 2), y * reach * 1.25, seed, octaves: 7, ridged: true) }
        let side: Float = x < sun.x ? 1 : -1, here = relief(x, y)
        let facing = clamp(0.42 + (here - relief(x + 0.0045 * side, y - 0.0022)) * 3.6)
        let rock = mix(RGB(0.020, 0.024, 0.055), RGB(0.075, 0.050, 0.070), here)
        let warmth = 0.30 + 0.70 * exp(-abs(x - sun.x) / 0.32)
        var face = rock + RGB(0.50, 0.19, 0.085) * facing * facing * warmth * (1 - 0.30 * Float(n))
        if n < 2 {
            let snow = smooth(0.50, 0.62, here + 0.16 - depth * 3.6 + 0.10 * noise(x * 60, y * 60, seed + 9))
            face = mix(face, RGB(0.15, 0.13, 0.25) + RGB(0.80, 0.36, 0.20) * facing * warmth, snow * 0.85)
        }
        let air = mix(RGB(0.34, 0.20, 0.31), RGB(1.05, 0.48, 0.22), exp(-d / 0.20))
        c = mix(face, air, ridge.haze * (0.45 + 0.75 * smooth(0, 0.15, depth)))
        if d < 0.16 { c += RGB(1.0, 0.5, 0.2) * 0.55 * exp(-d / 0.05) }
    }
    return c
}

/// How far down a pine on the near shore reaches into the picture at x: its edge, or 1.1 for none.
let pines: [(x: Float, top: Float, width: Float)] = [
    (0.045, 0.50, 0.085), (0.125, 0.585, 0.070), (0.200, 0.665, 0.055), (0.262, 0.735, 0.045), (0.935, 0.56, 0.080), (0.865, 0.675, 0.056), (0.995, 0.63, 0.07),
    (0.800, 0.765, 0.040),
]
func isForeground(_ x: Float, _ y: Float) -> Bool {
    let bank = 0.905 - 0.055 * smooth(0.45, 0.0, x) - 0.045 * smooth(0.62, 1.0, x) + 0.018 * fbm(x * 18, 2, 91)
    if y > bank { return true }
    for (n, pine) in pines.enumerated() where y > pine.top && y < 0.95 {
        let down = y - pine.top, whorl = (down * 34).truncatingRemainder(dividingBy: 1)
        let reach = pine.width * pow(down / (0.95 - pine.top), 0.8) * (0.42 + 0.58 * whorl) * (0.75 + 0.5 * noise(y * 130, Float(n), 71))
        if abs(x - pine.x) < reach * 0.8 + 0.0016 { return true }
    }
    return false
}

func scene() -> [RGB] {
    var pixels = [RGB](repeating: .zero, count: side * side)
    pixels.withUnsafeMutableBufferPointer { buffer in
        nonisolated(unsafe) let out = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: side) { row in
            let y = (Float(row) + 0.5) / Float(side)
            for column in 0..<side {
                let x = (Float(column) + 0.5) / Float(side)
                var c: RGB
                if isForeground(x, y) {
                    c = RGB(0.006, 0.008, 0.014) * (1 + 0.6 * smooth(0.9, 1, y))
                } else if y > shore {
                    // The lake mirrors what's above it, stretched and broken up by ripples that grow toward us.
                    let near = (y - shore) / (1 - shore)
                    let ripple = (fbm(x * 9, y * 130 / (0.35 + near), 83, octaves: 4) - 0.48) * (0.02 + 0.10 * near)
                    c = land(x + ripple * 0.35, max(shore - (y - shore) * 1.12 + ripple, 0.001)) * RGB(0.62, 0.64, 0.74) * (1 - 0.35 * near)
                    let glint = smooth(0.60, 0.80, fbm(x * 26, y * 190, 97, octaves: 3)) * exp(-abs(x - sun.x) / (0.022 + 0.075 * near))
                    c += RGB(1.0, 0.60, 0.28) * glint * 7 * (1 - 0.5 * near)
                    c = mix(c, RGB(0.9, 0.45, 0.22), 0.35 * exp(-near / 0.02))
                } else {
                    c = land(x, y)
                }
                out[row * side + column] = c
            }
        }
    }
    return pixels
}

// MARK: From light to pictures

func ciImage(_ pixels: [RGB]) -> CIImage {
    let data = pixels.map { SIMD4<Float>($0, 1) }.withUnsafeBytes { Data($0) }
    return CIImage(bitmapData: data, bytesPerRow: side * 16, size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: linear)
}
func pixels(_ image: CIImage) -> [RGB] {
    var out = [SIMD4<Float>](repeating: .zero, count: side * side)
    context.render(image, toBitmap: &out, rowBytes: side * 16, bounds: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBAf, colorSpace: linear)
    return out.map { RGB($0.x, $0.y, $0.z) }
}
func blurred(_ image: CIImage, _ radius: CGFloat) -> CIImage {
    image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent)
}
func cgImage(_ pixels: [RGB]) -> CGImage { context.createCGImage(ciImage(pixels), from: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBA8, colorSpace: sRGB)! }

/// Highlights as bright as a picture can make them look: they bloom, and only the sun itself reaches white.
func vivid(_ scene: [RGB]) -> [RGB] {
    let image = ciImage(scene.map { c in let p = peak(c); return p > 1 ? c * ((p - 1) / p) : .zero })
    let near = pixels(blurred(image, 14)), far = pixels(blurred(image, 70))
    return scene.indices.map { i in
        let c = scene[i] * 1.06 + near[i] * 0.16 + far[i] * 0.20
        let p = peak(c), knee: Float = 0.62
        guard p > knee else { return c }
        let rolled = knee + (1 - knee) * (1 - exp(-(p - knee) / 0.75))
        return mix(c * (rolled / p), RGB(repeating: 1), smooth(1.6, 9, p) * 0.85)
    }
}

/// An SDR rendition: everything fits, with the highlights flattened under white.
func standard(_ scene: [RGB]) -> [RGB] {
    scene.map { c in
        let p = peak(c), knee: Float = 0.28
        guard p > knee else { return c }
        let rolled = knee + 0.50 * (1 - exp(-(p - knee) / 1.1))
        return mix(c * (rolled / p), RGB(repeating: rolled), 0.10 + 0.5 * smooth(2, 9, p))
    }
}

// MARK: Drawing

/// Draws `body` over `background` in a flipped-free context `side` points square, and returns it at 700 pixels.
func picture(_ background: CGImage?, _ body: (CGContext) -> Void) -> CGImage {
    func canvas(_ size: Int) -> CGContext {
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        return c
    }
    let large = canvas(side), all = CGRect(x: 0, y: 0, width: side, height: side)
    if let background { large.draw(background, in: all) }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: large, flipped: false)
    body(large)
    let small = canvas(700)
    small.draw(large.makeImage()!, in: CGRect(x: 0, y: 0, width: 700, height: 700))
    return small.makeImage()!
}
func fill(_ c: CGContext, _ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
    c.setFillColor(color.cgColor); c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.fillPath()
}
func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .semibold, color: NSColor = .white, center: CGPoint) {
    let s = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    s.draw(at: CGPoint(x: center.x - s.size().width / 2, y: center.y - s.size().height / 2))
}
func pill(_ c: CGContext, _ label: String, center: CGPoint) {
    fill(c, CGRect(x: center.x - 88, y: center.y - 44, width: 176, height: 88), 44, NSColor(white: 0.06, alpha: 0.72))
    text(label, size: 46, center: center)
}

/// A place across a plot that gives SDR one half and four stops the other, as the app's histogram does.
func fraction(_ v: Float) -> Float {
    v <= 1 ? (v <= 0.0031308 ? 12.92 * max(v, 0) : 1.055 * pow(v, 1 / 2.4) - 0.055) / 2 : min(0.5 + log2(v) / 8, 1)
}
/// Visualize HDR's colors (HDRToneKernels.ci.metal), in linear light.
let stopColors: [RGB] = [RGB(0.10, 0.45, 0.42), RGB(0.07, 0.30, 0.95), RGB(0.30, 0.08, 0.72), RGB(0.72, 0.08, 0.45)]

let light = scene()
let bright = vivid(light), flat = standard(light)
let brightImage = cgImage(bright), flatImage = cgImage(flat)

// 1: the sun too bright for the screen it's on.
let card1 = picture(nil) { c in
    let screen = CGRect(x: 120, y: 400, width: 1160, height: 725)
    let colors = [NSColor(red: 0.115, green: 0.105, blue: 0.135, alpha: 1).cgColor, NSColor(red: 0.035, green: 0.035, blue: 0.05, alpha: 1).cgColor]
    c.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: [0, 1])!, start: CGPoint(x: 700, y: 1400), end: CGPoint(x: 700, y: 0), options: [])
    func glow(_ center: CGPoint, _ radius: CGFloat, _ alpha: CGFloat) {
        let warm = [NSColor(red: 1, green: 0.66, blue: 0.34, alpha: alpha).cgColor, NSColor(red: 1, green: 0.50, blue: 0.22, alpha: alpha * 0.28).cgColor, NSColor(red: 1, green: 0.4, blue: 0.2, alpha: 0).cgColor]
        c.drawRadialGradient(CGGradient(colorsSpace: sRGB, colors: warm as CFArray, locations: [0, 0.4, 1])!, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    c.setBlendMode(.plusLighter); glow(CGPoint(x: 800, y: 800), 900, 0.36); c.setBlendMode(.normal)
    // The stand, the screen's edge, and the picture.
    fill(c, CGRect(x: 600, y: 215, width: 200, height: 200), 8, NSColor(white: 0.20, alpha: 1))
    fill(c, CGRect(x: 600, y: 330, width: 200, height: 70), 0, NSColor(white: 0.11, alpha: 1))
    fill(c, CGRect(x: 470, y: 196, width: 460, height: 30), 15, NSColor(white: 0.27, alpha: 1))
    fill(c, screen.insetBy(dx: -26, dy: -26), 42, NSColor(white: 0.30, alpha: 1))
    fill(c, screen.insetBy(dx: -22, dy: -22), 38, NSColor(white: 0.035, alpha: 1))
    c.saveGState()
    c.addPath(CGPath(roundedRect: screen, cornerWidth: 18, cornerHeight: 18, transform: nil)); c.clip()
    // The scene as wide as the screen, from below its top.
    c.draw(brightImage, in: CGRect(x: screen.minX, y: screen.maxY - 1160 + 190, width: 1160, height: 1160))
    c.restoreGState()
    let spot = CGPoint(x: screen.minX + CGFloat(sun.x) * 1160, y: screen.maxY + 190 - CGFloat(sun.y) * 1160)
    c.setBlendMode(.plusLighter); glow(spot, 620, 0.34); c.setBlendMode(.normal)
}

// 2: the scene's own histogram, over it.
let card2 = picture(cgImage(pixels(blurred(ciImage(bright), 16)).map { $0 * 0.34 })) { c in
    let frame = CGRect(x: 90, y: 385, width: 1220, height: 640), plot = CGRect(x: 130, y: 475, width: 1140, height: 510)
    c.setShadow(offset: CGSize(width: 0, height: -18), blur: 60, color: NSColor(white: 0, alpha: 0.6).cgColor)
    fill(c, frame, 34, NSColor(white: 0.15, alpha: 1)); c.setShadow(offset: .zero, blur: 0, color: nil)
    let bins = 190
    var counts = [[Float]](repeating: [Float](repeating: 0, count: bins), count: 3)
    for p in light { for channel in 0..<3 { counts[channel][min(Int(fraction(p[channel]) * Float(bins)), bins - 1)] += 1 } }
    // Smoothed, and evened out so the highlights' small areas show.
    for channel in 0..<3 {
        for _ in 0..<5 { let old = counts[channel]; for i in 1..<(bins - 1) { counts[channel][i] = (old[i - 1] + 2 * old[i] + old[i + 1]) / 4 } }
        counts[channel] = counts[channel].map { pow($0, 0.46) }
    }
    let tallest = counts.flatMap { $0[6..<(bins - 2)] }.max()!
    c.saveGState(); c.addPath(CGPath(roundedRect: plot, cornerWidth: 16, cornerHeight: 16, transform: nil)); c.clip()
    c.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor); c.fill(plot)
    c.setFillColor(NSColor(white: 0.13, alpha: 1).cgColor); c.fill(CGRect(x: plot.midX, y: plot.minY, width: plot.width / 2, height: plot.height))
    let mixes: [NSColor] = [.clear, NSColor(red: 0.90, green: 0.27, blue: 0.25, alpha: 1), NSColor(red: 0.24, green: 0.74, blue: 0.34, alpha: 1), NSColor(red: 0.90, green: 0.78, blue: 0.25, alpha: 1),
                            NSColor(red: 0.27, green: 0.45, blue: 0.95, alpha: 1), NSColor(red: 0.74, green: 0.34, blue: 0.82, alpha: 1), NSColor(red: 0.25, green: 0.72, blue: 0.80, alpha: 1), NSColor(white: 0.80, alpha: 1)]
    for column in 0..<Int(plot.width) {
        let at = Float(column) / Float(plot.width) * Float(bins - 1), i = min(Int(at), bins - 2), t = at - Float(i)
        let heights = (0..<3).map { CGFloat(min((counts[$0][i] * (1 - t) + counts[$0][i + 1] * t) / tallest, 1)) * plot.height * 0.90 }
        var covered = 7, bottom: CGFloat = 0
        for (channel, height) in heights.enumerated().sorted(by: { $0.element < $1.element }) {
            if height > bottom { c.setFillColor(mixes[covered].cgColor); c.fill(CGRect(x: plot.minX + CGFloat(column), y: plot.minY + bottom, width: 1.5, height: height - bottom)); bottom = height }
            covered &= ~(1 << channel)
        }
    }
    // Past what the display shows.
    let limit = plot.midX + plot.width / 2 * 0.80
    c.setFillColor(NSColor(white: 0, alpha: 0.48).cgColor); c.fill(CGRect(x: limit, y: plot.minY, width: plot.maxX - limit, height: plot.height))
    c.setLineWidth(5); c.setStrokeColor(NSColor(white: 1, alpha: 0.85).cgColor); c.strokeLineSegments(between: [CGPoint(x: plot.midX, y: plot.minY), CGPoint(x: plot.midX, y: plot.maxY)])
    c.setLineWidth(4); c.setLineDash(phase: 0, lengths: [16, 13]); c.setStrokeColor(NSColor(white: 1, alpha: 0.5).cgColor)
    for stop in 1..<4 { let x = plot.midX + plot.width / 8 * CGFloat(stop); c.strokeLineSegments(between: [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)]) }
    c.restoreGState()
    text("SDR", size: 44, color: NSColor(white: 0.92, alpha: 1), center: CGPoint(x: plot.minX + plot.width / 4, y: 430))
    text("HDR", size: 44, color: NSColor(white: 0.92, alpha: 1), center: CGPoint(x: plot.minX + plot.width * 3 / 4, y: 430))
}

// 3: the stops above SDR white in the app's colors, over the scene in gray.
let card3 = picture(cgImage(light.indices.map { i in
    let p = peak(light[i])
    guard p > 1.001 else { let g = bright[i]; return mix(g, RGB(repeating: 0.2126 * g.x + 0.7152 * g.y + 0.0722 * g.z), 0.55) * 0.9 }
    return stopColors[min(Int(log2(p)), 3)]
})) { c in
    let width: CGFloat = 250, gap: CGFloat = 22, start = (CGFloat(side) - 4 * width - 3 * gap) / 2
    fill(c, CGRect(x: start - 34, y: 62, width: 4 * width + 3 * gap + 68, height: 142), 40, NSColor(white: 0.05, alpha: 0.74))
    for (n, color) in stopColors.enumerated() {
        let x = start + CGFloat(n) * (width + gap)
        let shown = CGColor(colorSpace: linear, components: [CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), 1])!
        fill(c, CGRect(x: x, y: 88, width: width, height: 26), 13, NSColor(cgColor: shown)!.usingColorSpace(.sRGB)!)
        text("+\(n + 1)", size: 42, center: CGPoint(x: x + width / 2, y: 156))
    }
}

// 4: the same scene with HDR and without.
let card4 = picture(brightImage) { c in
    let divider: CGFloat = 840   // through the sun
    c.saveGState(); c.clip(to: CGRect(x: divider, y: 0, width: CGFloat(side) - divider, height: CGFloat(side)))
    c.draw(flatImage, in: CGRect(x: 0, y: 0, width: side, height: side)); c.restoreGState()
    c.setFillColor(NSColor.white.cgColor); c.fill(CGRect(x: divider - 3, y: 0, width: 6, height: CGFloat(side)))
    pill(c, "HDR", center: CGPoint(x: 150, y: 110)); pill(c, "SDR", center: CGPoint(x: 1250, y: 110))
}

let catalog = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "PixelLoupe/Resources/Assets.xcassets")
for (n, card) in [card1, card2, card3, card4].enumerated() {
    let name = "HDRGuide\(n + 1)", folder = catalog.appending(path: "\(name).imageset")
    try NSBitmapImageRep(cgImage: card).representation(using: .png, properties: [:])!.write(to: folder.appending(path: "\(name).png"))
    let contents = """
    {
      "images" : [
        {
          "filename" : "\(name).png",
          "idiom" : "universal",
          "scale" : "2x"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
    try contents.write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
}
