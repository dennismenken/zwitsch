import CoreGraphics
import Foundation
import ImageIO

// Generates the Zwitsch app icon and the menu bar (tray) icon from Zwitsch.svg.
// Self-contained: parses the SVG path data into CGPaths, no external renderer.
//
// usage:
//   icongen app          <svg> <out.png> [sizePx=1024]   coral squircle + white Z glyph
//   icongen tray         <svg> <out.png> <sizePx>        template: body + punched-out Z, rounded corners
//   icongen tray-preview <svg> <out.png> <sizePx>        white-on-dark visualisation of the tray icon

func errExit(_ m: String) -> Never {
    FileHandle.standardError.write(Data((m + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count >= 4 else { errExit("usage: icongen <app|tray|tray-preview> <svg> <out> [sizePx]") }
let mode = args[1]
let svgPath = args[2]
let outPath = args[3]
let sizePx = args.count >= 5 ? (Int(args[4]) ?? 1024) : 1024

guard let svg = try? String(contentsOfFile: svgPath, encoding: .utf8) else { errExit("cannot read svg: \(svgPath)") }

// MARK: - Extract the visible <path d="...">

func extractVisiblePathD(_ svg: String) -> String? {
    let re = try! NSRegularExpression(pattern: "<path\\b[^>]*>", options: [.dotMatchesLineSeparators])
    let ns = svg as NSString
    for m in re.matches(in: svg, range: NSRange(location: 0, length: ns.length)) {
        let tag = ns.substring(with: m.range)
        if tag.contains("class=\"st0\"") { continue }
        if let r = tag.range(of: "d=\"") {
            let after = tag[r.upperBound...]
            if let end = after.firstIndex(of: "\"") {
                return String(after[..<end])
            }
        }
    }
    return nil
}

guard let d = extractVisiblePathD(svg) else { errExit("no visible <path> found") }

// MARK: - SVG path data parser -> array of subpaths (one per M/m)

func parseSubpaths(_ d: String) -> [CGPath] {
    var subpaths: [CGPath] = []
    var current: CGMutablePath?
    let s = Array(d.unicodeScalars)
    let n = s.count
    var i = 0

    func isLetter(_ c: UnicodeScalar) -> Bool { (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") }
    func isDigit(_ c: UnicodeScalar) -> Bool { c >= "0" && c <= "9" }
    func skipSep() {
        while i < n, s[i] == " " || s[i] == "," || s[i] == "\n" || s[i] == "\t" || s[i] == "\r" { i += 1 }
    }

    func num() -> CGFloat? {
        skipSep()
        let start = i
        if i < n, s[i] == "+" || s[i] == "-" { i += 1 }
        var sawDigit = false
        while i < n, isDigit(s[i]) {
            i += 1
            sawDigit = true
        }
        if i < n, s[i] == "." {
            i += 1
            while i < n, isDigit(s[i]) {
                i += 1
                sawDigit = true
            }
        }
        if sawDigit, i < n, s[i] == "e" || s[i] == "E" {
            i += 1
            if i < n, s[i] == "+" || s[i] == "-" { i += 1 }
            while i < n, isDigit(s[i]) { i += 1 }
        }
        if !sawDigit {
            i = start
            return nil
        }
        return CGFloat(Double(String(String.UnicodeScalarView(s[start..<i]))) ?? 0)
    }

    var cx: CGFloat = 0
    var cy: CGFloat = 0
    var sx: CGFloat = 0
    var sy: CGFloat = 0
    var lastCmd: Character = " "
    var lastCtrlX: CGFloat = 0
    var lastCtrlY: CGFloat = 0
    var lastCmdWasCubic = false
    var lastQX: CGFloat = 0
    var lastQY: CGFloat = 0
    var lastCmdWasQuad = false

    func finishSubpath() { if let c = current { subpaths.append(c.copy()!) } }
    func startNew(_ x: CGFloat, _ y: CGFloat) {
        finishSubpath()
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x, y: y))
        current = p
    }

    while i < n {
        skipSep()
        if i >= n { break }
        var cmd: Character
        if isLetter(s[i]) {
            cmd = Character(s[i])
            i += 1
        } else {
            cmd = lastCmd
            if cmd == "M" { cmd = "L" } else if cmd == "m" { cmd = "l" }
            if cmd == " " { break }
        }

        switch cmd {
        case "M":
            guard let x = num(), let y = num() else { break }
            cx = x
            cy = y
            sx = x
            sy = y
            startNew(x, y)
        case "m":
            guard let dx = num(), let dy = num() else { break }
            cx += dx
            cy += dy
            sx = cx
            sy = cy
            startNew(cx, cy)
        case "L":
            guard let x = num(), let y = num() else { break }
            cx = x
            cy = y
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "l":
            guard let dx = num(), let dy = num() else { break }
            cx += dx
            cy += dy
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "H":
            guard let x = num() else { break }
            cx = x
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "h":
            guard let dx = num() else { break }
            cx += dx
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "V":
            guard let y = num() else { break }
            cy = y
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "v":
            guard let dy = num() else { break }
            cy += dy
            current?.addLine(to: CGPoint(x: cx, y: cy))
        case "C":
            guard let x1 = num(), let y1 = num(), let x2 = num(), let y2 = num(), let x = num(), let y = num() else {
                break
            }
            current?.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
            lastCtrlX = x2
            lastCtrlY = y2
            lastCmdWasCubic = true
            lastCmdWasQuad = false
            cx = x
            cy = y
        case "c":
            guard let x1 = num(), let y1 = num(), let x2 = num(), let y2 = num(), let x = num(), let y = num() else {
                break
            }
            let c1 = CGPoint(x: cx + x1, y: cy + y1)
            let c2 = CGPoint(x: cx + x2, y: cy + y2)
            let end = CGPoint(x: cx + x, y: cy + y)
            current?.addCurve(to: end, control1: c1, control2: c2)
            lastCtrlX = c2.x
            lastCtrlY = c2.y
            lastCmdWasCubic = true
            lastCmdWasQuad = false
            cx = end.x
            cy = end.y
        case "S", "s":
            guard let x2r = num(), let y2r = num(), let xr = num(), let yr = num() else { break }
            let rel = (cmd == "s")
            let x2 = rel ? cx + x2r : x2r
            let y2 = rel ? cy + y2r : y2r
            let x = rel ? cx + xr : xr
            let y = rel ? cy + yr : yr
            let c1 = lastCmdWasCubic ? CGPoint(x: 2 * cx - lastCtrlX, y: 2 * cy - lastCtrlY) : CGPoint(x: cx, y: cy)
            current?.addCurve(to: CGPoint(x: x, y: y), control1: c1, control2: CGPoint(x: x2, y: y2))
            lastCtrlX = x2
            lastCtrlY = y2
            lastCmdWasCubic = true
            lastCmdWasQuad = false
            cx = x
            cy = y
        case "Q", "q":
            guard let x1r = num(), let y1r = num(), let xr = num(), let yr = num() else { break }
            let rel = (cmd == "q")
            let x1 = rel ? cx + x1r : x1r
            let y1 = rel ? cy + y1r : y1r
            let x = rel ? cx + xr : xr
            let y = rel ? cy + yr : yr
            current?.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x1, y: y1))
            lastQX = x1
            lastQY = y1
            lastCmdWasQuad = true
            lastCmdWasCubic = false
            cx = x
            cy = y
        case "T", "t":
            guard let xr = num(), let yr = num() else { break }
            let rel = (cmd == "t")
            let x = rel ? cx + xr : xr
            let y = rel ? cy + yr : yr
            let c = lastCmdWasQuad ? CGPoint(x: 2 * cx - lastQX, y: 2 * cy - lastQY) : CGPoint(x: cx, y: cy)
            current?.addQuadCurve(to: CGPoint(x: x, y: y), control: c)
            lastQX = c.x
            lastQY = c.y
            lastCmdWasQuad = true
            lastCmdWasCubic = false
            cx = x
            cy = y
        case "Z", "z":
            current?.closeSubpath()
            cx = sx
            cy = sy
            lastCmdWasCubic = false
            lastCmdWasQuad = false
        default:
            break
        }
        lastCmd = cmd
        if cmd != "C" && cmd != "c" && cmd != "S" && cmd != "s" { lastCmdWasCubic = false }
        if cmd != "Q" && cmd != "q" && cmd != "T" && cmd != "t" { lastCmdWasQuad = false }
    }
    finishSubpath()
    return subpaths
}

let subpaths = parseSubpaths(d)
guard subpaths.count >= 2 else { errExit("expected >= 2 subpaths, got \(subpaths.count)") }
// subpaths[0] is the outer square; every following subpath is part of the Z glyph
// (the two opposing arrows). Combine them so both arrows are always included.
let squarePath = subpaths[0]
let zCombined: CGPath = {
    let p = CGMutablePath()
    for sp in subpaths.dropFirst() { p.addPath(sp) }
    return p
}()

// MARK: - Rendering helpers

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func makeContext(_ size: Int) -> CGContext {
    guard
        let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
        errExit("cannot create context")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return ctx
}
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
}
func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
// SVG (y-down, 0..2000) -> context rect [pad, size-pad] (y-up), full-bleed mapping for the square.
func svgToBox(size: CGFloat, pad: CGFloat) -> CGAffineTransform {
    let scale = (size - 2 * pad) / 2000
    return CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: pad, ty: pad + scale * 2000)
}
func writePNG(_ ctx: CGContext, _ path: String) {
    guard let img = ctx.makeImage() else { errExit("render failed") }
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        errExit("dest failed")
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { errExit("write failed") }
    print("wrote \(path)")
}

switch mode {
case "tray", "tray-preview":
    let size = sizePx
    let side = CGFloat(size)
    let ctx = makeContext(size)
    let pad = side * 0.055
    let inset = CGRect(x: pad, y: pad, width: side - 2 * pad, height: side - 2 * pad)
    let radius = inset.width * 0.225

    if mode == "tray-preview" {
        ctx.setFillColor(color(0.16, 0.16, 0.18))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    }

    let t = svgToBox(size: side, pad: pad)
    let zGlyph = CGMutablePath()
    zGlyph.addPath(zCombined, transform: t)

    ctx.saveGState()
    ctx.addPath(roundedRect(inset, radius))
    ctx.clip()
    if mode == "tray-preview" {
        // White body, then paint the arrows in the dark menu bar colour so the
        // real appearance (white with dark punch-outs) is visible.
        ctx.setFillColor(color(1, 1, 1))
        ctx.fill(inset)
        ctx.setFillColor(color(0.16, 0.16, 0.18))
        ctx.addPath(zGlyph)
        ctx.fillPath()
    } else {
        // Template asset: opaque body, arrows punched out with a clear blend so
        // overlapping arrow contours can never re-fill the cut-out.
        ctx.setFillColor(color(0, 0, 0))
        ctx.fill(inset)
        ctx.setBlendMode(.clear)
        ctx.addPath(zGlyph)
        ctx.fillPath()
        ctx.setBlendMode(.normal)
    }
    ctx.restoreGState()

    writePNG(ctx, outPath)

case "app":
    let size = sizePx
    let side = CGFloat(size)
    let ctx = makeContext(size)

    // Coral squircle background with diagonal gradient.
    let margin = side * 0.078
    let bg = CGRect(x: margin, y: margin, width: side - 2 * margin, height: side - 2 * margin)
    let bgRadius = bg.width * 0.2237
    let grad = CGGradient(
        colorsSpace: cs, colors: [color(0.957, 0.631, 0.420), color(0.760, 0.302, 0.165)] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.addPath(roundedRect(bg, bgRadius))
    ctx.clip()
    ctx.drawLinearGradient(
        grad, start: CGPoint(x: bg.minX, y: bg.maxY), end: CGPoint(x: bg.maxX, y: bg.minY), options: [])
    let sheen = CGGradient(
        colorsSpace: cs, colors: [color(1, 1, 1, 0.14), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        sheen, start: CGPoint(x: bg.midX, y: bg.maxY), end: CGPoint(x: bg.midX, y: bg.midY), options: [])
    ctx.restoreGState()

    // White Z glyph (both arrows), scaled to fit and centred.
    let bbox = zCombined.boundingBoxOfPath
    let target = side * 0.60
    let scale = target / max(bbox.width, bbox.height)
    // Flip y and centre: contextX = scale*(x - midX) + side/2 ; contextY = side/2 - scale*(y - midY)
    let gt = CGAffineTransform(
        a: scale, b: 0, c: 0, d: -scale,
        tx: side / 2 - scale * bbox.midX,
        ty: side / 2 + scale * bbox.midY)
    let glyph = CGMutablePath()
    glyph.addPath(zCombined, transform: gt)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -side * 0.012), blur: side * 0.03, color: color(0.30, 0.10, 0.04, 0.30))
    ctx.addPath(glyph)
    ctx.setFillColor(color(1, 1, 1))
    ctx.fillPath()
    ctx.restoreGState()

    writePNG(ctx, outPath)

default:
    errExit("unknown mode: \(mode)")
}
