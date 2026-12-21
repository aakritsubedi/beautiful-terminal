#!/usr/bin/env swift
// Draws the DMG window background. The terminal is a texture, not a picture: a soft shell
// scrollback in monospace across a paper canvas, tinted with the Slate theme's prompt colours,
// then the two icons with a thin arrow and a "drag to install" prompt ending in Slate's pink block
// cursor, and below them the first-launch steps (macOS asks once for an app that isn't notarized).
//
//   swift scripts/dmg/make-background.swift <output-dir> [version]
//
// Writes background.png (1x) and background@2x.png, which make-dmg.sh merges into one HiDPI TIFF.
//
// Finder always draws icon labels in black over a background picture, so the canvas stays light.
// The layout constants below must stay in step with the icon positions in make-dmg.sh.
import AppKit

let W: CGFloat = 680, H: CGFloat = 420
let appIcon = CGPoint(x: 170, y: 190)      // icon centres, as Finder positions them
let appsIcon = CGPoint(x: 510, y: 190)

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make-background.swift <output-dir> [version]\n".data(using: .utf8)!)
    exit(2)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
let version = args.count >= 3 ? args[2] : nil

// MARK: Palette: TerminalTheme.paper and TerminalTheme.slate (BeautifulTerm/App/Theme.swift)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let paper = rgb(0xEDEDE9), paperLow = rgb(0xE4E4DF), ink = rgb(0x24292F)
let pink = rgb(0xE06AB8)       // Slate cursor, deepened a touch to hold up on paper
let blue = rgb(0x2F7FD8)       // Slate blue, deepened
let green = rgb(0x4E9A2A)      // Slate green, deepened

func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    NSFont.monospacedSystemFont(ofSize: size, weight: weight)
}

func span(_ s: String, _ color: NSColor, _ size: CGFloat = 11, _ weight: NSFont.Weight = .regular, kern: CGFloat = 0) -> NSAttributedString {
    NSAttributedString(string: s, attributes: [.font: mono(size, weight), .foregroundColor: color, .kern: kern])
}

func line(_ parts: [NSAttributedString]) -> NSAttributedString {
    let s = NSMutableAttributedString()
    parts.forEach(s.append)
    return s
}

// MARK: Scrollback texture

enum Row {
    case prompt(String, String)       // path, command
    case out(String)
    case ok(String)
}

let dmgName = version.map { "BeautifulTerm-\($0).dmg" } ?? "BeautifulTerm.dmg"
/// A full-canvas session, drawn small and soft: it is atmosphere, not something to read.
let scrollback: [Row] = [
    .out("Last login: Mon Dec 21 09:41:07 on ttys002"),
    .prompt("~", "ssh deploy@web-01"),
    .out("Welcome to Ubuntu 24.04 LTS (GNU/Linux 6.8.0-49-generic x86_64)    System load: 0.08    Processes: 142    Users logged in: 1"),
    .prompt("deploy@web-01", "uptime"),
    .out(" 09:41:12 up 42 days,  3:17,  1 user,  load average: 0.08, 0.12, 0.09"),
    .prompt("deploy@web-01", "df -h /"),
    .out("Filesystem      Size  Used Avail Use% Mounted on"),
    .out("/dev/sda1        80G   31G   46G  41% /"),
    .prompt("deploy@web-01", "systemctl status nginx --no-pager"),
    .ok("nginx.service - A high performance web server and a reverse proxy server"),
    .out("     Active: active (running) since Sat 2026-11-07 06:24:51 UTC; 6 weeks ago"),
    .out("   Main PID: 1123 (nginx)    Tasks: 3 (limit: 4557)    Memory: 6.1M    CPU: 2min 13.402s"),
    .prompt("deploy@web-01", "tail -n 3 /var/log/nginx/access.log"),
    .out("10.0.4.12 - - [21/Dec/2026:09:41:20 +0000] \"GET /health HTTP/1.1\" 200 2 \"-\" \"kube-probe/1.31\""),
    .out("10.0.4.12 - - [21/Dec/2026:09:41:25 +0000] \"GET /health HTTP/1.1\" 200 2 \"-\" \"kube-probe/1.31\""),
    .out("10.0.4.19 - - [21/Dec/2026:09:41:27 +0000] \"GET /api/v1/status HTTP/1.1\" 200 418 \"-\" \"curl/8.5.0\""),
    .prompt("deploy@web-01", "git -C /srv/app log --oneline -3"),
    .out("a41c9e2 Tune keepalive timeouts for the status endpoint"),
    .out("7be0d13 Rotate access logs daily and keep fourteen days"),
    .out("2f5a8c4 Serve health checks without touching the database"),
    .prompt("deploy@web-01", "exit"),
    .out("Connection to web-01 closed."),
    .prompt("~", "cd ~/Downloads"),
    .prompt("~/Downloads", "open \(dmgName)"),
    .ok("mounted  Beautiful Term\(version.map { " \($0)" } ?? "")"),
    .prompt("~/Downloads", ""),
]

let textureSize: CGFloat = 9.5

func attributed(_ row: Row) -> NSAttributedString {
    let s = textureSize
    switch row {
    case let .prompt(path, cmd):
        return line([span(path + " ", blue.withAlphaComponent(0.22), s), span("❯ ", pink.withAlphaComponent(0.36), s, .bold),
                     span(cmd, ink.withAlphaComponent(0.15), s)])
    case let .out(t):
        return span(t, ink.withAlphaComponent(0.1), s)
    case let .ok(t):
        return line([span("✓ ", green.withAlphaComponent(0.3), s, .bold), span(t, ink.withAlphaComponent(0.13), s)])
    }
}

func gradient(_ colors: [NSColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map(\.cgColor) as CFArray, locations: locations)!
}

/// Erases inside an ellipse: fully within `solid` of its radius, fading out to the edge.
func clearEllipse(_ cg: CGContext, center c: CGPoint, rx: CGFloat, ry: CGFloat, solid: CGFloat, strength: CGFloat = 1) {
    cg.saveGState()
    cg.translateBy(x: c.x, y: c.y)
    cg.scaleBy(x: rx / ry, y: 1)
    cg.drawRadialGradient(gradient([NSColor.black.withAlphaComponent(strength), NSColor.black.withAlphaComponent(strength),
                                    NSColor.black.withAlphaComponent(0)], [0, solid, 1]),
                          startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: ry, options: [])
    cg.restoreGState()
}

// MARK: Scene

func draw(_ cg: CGContext) {
    // Paper with depth: a lighter pool where the icons sit, settling darker toward the edges.
    cg.drawLinearGradient(gradient([paper, paperLow], [0, 1]), start: .zero, end: CGPoint(x: 0, y: H), options: [])
    cg.saveGState()
    cg.translateBy(x: W / 2, y: appIcon.y + 20)
    cg.scaleBy(x: 1.7, y: 1)
    cg.drawRadialGradient(gradient([NSColor.white.withAlphaComponent(0.55), NSColor.white.withAlphaComponent(0)], [0, 1]),
                          startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 230, options: [])
    cg.restoreGState()
    cg.saveGState()
    cg.translateBy(x: W / 2, y: H / 2)
    cg.scaleBy(x: 1.5, y: 1)
    cg.drawRadialGradient(gradient([NSColor.black.withAlphaComponent(0), NSColor.black.withAlphaComponent(0.06)], [0.55, 1]),
                          startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 300, options: [.drawsAfterEndLocation])
    cg.restoreGState()

    // The scrollback texture over the whole canvas, dissolving at the edges and clearing around
    // the icons and the guide, so nothing reads as a block placed on top.
    let lineHeight: CGFloat = 16
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    let top: CGFloat = 12
    for (i, row) in scrollback.enumerated() {
        attributed(row).draw(at: CGPoint(x: 26, y: top + CGFloat(i) * lineHeight))
    }

    cg.setBlendMode(.destinationOut)
    clearEllipse(cg, center: CGPoint(x: W / 2, y: appIcon.y + 12), rx: 330, ry: 118, solid: 0.6)
    let clear = NSColor.black, keep = NSColor.black.withAlphaComponent(0)
    // A feathered band behind the guide.
    cg.drawLinearGradient(gradient([keep, clear], [0, 1]),
                          start: CGPoint(x: 0, y: 262), end: CGPoint(x: 0, y: 296), options: [.drawsAfterEndLocation])
    cg.drawLinearGradient(gradient([clear, keep], [0, 1]), start: .zero, end: CGPoint(x: 0, y: 22), options: [])
    cg.drawLinearGradient(gradient([clear, keep], [0, 1]), start: .zero, end: CGPoint(x: 30, y: 0), options: [])
    cg.drawLinearGradient(gradient([keep, clear], [0, 1]), start: CGPoint(x: W - 150, y: 0), end: CGPoint(x: W - 10, y: 0),
                          options: [.drawsAfterEndLocation])
    cg.endTransparencyLayer()
    cg.setBlendMode(.normal)

    // Arrow between the icons, and the prompt-style caption under it.
    let arrowY = appIcon.y - 8
    let x0 = appIcon.x + 86, x1 = appsIcon.x - 86
    cg.setStrokeColor(ink.withAlphaComponent(0.7).cgColor)
    cg.setLineWidth(1.5); cg.setLineCap(.round); cg.setLineJoin(.round)
    cg.move(to: CGPoint(x: x0, y: arrowY)); cg.addLine(to: CGPoint(x: x1, y: arrowY)); cg.strokePath()
    cg.move(to: CGPoint(x: x1 - 10, y: arrowY - 9)); cg.addLine(to: CGPoint(x: x1, y: arrowY)); cg.addLine(to: CGPoint(x: x1 - 10, y: arrowY + 9))
    cg.strokePath()

    let caption = line([span("❯ ", pink, 10.5, .bold), span("drag to install", ink.withAlphaComponent(0.62), 10.5, .medium, kern: 0.6)])
    let cs = caption.size()
    let cx = W / 2 - (cs.width + 9) / 2, cy = arrowY + 15
    caption.draw(at: CGPoint(x: cx, y: cy))
    cg.setFillColor(pink.withAlphaComponent(0.85).cgColor)
    cg.fill(CGRect(x: cx + cs.width + 2, y: cy + 2, width: 6.5, height: cs.height - 4))

    // First-launch guide, centred under the icons: a soft heading, four numbered steps in a
    // two-column block, and the Terminal fix for a "damaged" warning.
    func centred(_ s: NSAttributedString, y: CGFloat) { s.draw(at: CGPoint(x: (W - s.size().width) / 2, y: y)) }

    centred(line([span("first launch  ·  macOS asks once, then remembers", ink.withAlphaComponent(0.42), 9.5, .medium, kern: 0.3)]), y: 300)

    let body = ink.withAlphaComponent(0.66), strong = ink.withAlphaComponent(0.86)
    let steps: [NSAttributedString] = [
        line([span("Drag ", body, 10), span("Beautiful Term", strong, 10, .semibold), span(" to ", body, 10), span("Applications", strong, 10, .semibold)]),
        line([span("Open it from ", body, 10), span("Applications", strong, 10, .semibold)]),
        line([span("Can't verify it? Click ", body, 10), span("Done", strong, 10, .semibold)]),
        line([span("Settings › Privacy & Security › ", body, 10), span("Open Anyway", strong, 10, .semibold)]),
    ].enumerated().map { i, s in line([span(String(format: "%02d  ", i + 1), pink, 10, .bold), s]) }
    let gap: CGFloat = 36
    let col1 = max(steps[0].size().width, steps[1].size().width)
    let col2 = max(steps[2].size().width, steps[3].size().width)
    let left = (W - col1 - gap - col2) / 2
    for (i, s) in steps.enumerated() {
        s.draw(at: CGPoint(x: i < 2 ? left : left + col1 + gap, y: 324 + CGFloat(i % 2) * 20))
    }

    centred(line([span("\"damaged\"?  ", ink.withAlphaComponent(0.36), 9),
                  span("xattr -dr com.apple.quarantine \"/Applications/Beautiful Term.app\"", ink.withAlphaComponent(0.48), 9)]), y: 378)
}

// MARK: Render

/// Draws with a top-left origin in points; `rep.size` already maps points to the bitmap's pixels.
func render(scale: Int, to name: String) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W) * scale, pixelsHigh: Int(H) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)   // 72 dpi at 1x, 144 dpi at 2x
    let cg = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    cg.translateBy(x: 0, y: H)
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw(cg)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: outDir.appendingPathComponent(name))
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try render(scale: 1, to: "background.png")
try render(scale: 2, to: "background@2x.png")
