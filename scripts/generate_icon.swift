import AppKit
import Foundation

let rootDir = URL(fileURLWithPath: CommandLine.arguments[0])
    .standardizedFileURL
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path
let assetDir = "\(rootDir)/Unring/Resources/Assets.xcassets"
let iconsetDir = "\(assetDir)/AppIcon.appiconset"

let fm = FileManager.default
try fm.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)

// Root Assets.xcassets Contents.json
let rootContents = """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try rootContents.write(toFile: "\(assetDir)/Contents.json", atomically: true, encoding: .utf8)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS Big Sur / Sonoma / Sequoia squircle inset (~82% canvas)
    let pad = s * 0.09
    let rect = CGRect(x: pad, y: pad, width: s - 2 * pad, height: s - 2 * pad)
    let corner = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.035, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.11, blue: 0.14, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for gradient background
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.05, green: 0.10, blue: 0.14, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.09, green: 0.21, blue: 0.25, alpha: 1.0).cgColor,
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.maxY),
        options: []
    )

    // Soft radial teal glow in upper center
    let glowColors = [
        NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.74, alpha: 0.24).cgColor,
        NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.74, alpha: 0.0).cgColor,
    ] as CFArray
    let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.08),
        startRadius: 0,
        endCenter: CGPoint(x: rect.midX, y: rect.midY),
        endRadius: rect.width * 0.55,
        options: []
    )

    // Draw 11 crisp audio spectrum bars with a carved "notch" in the center (bars 5 & 6)
    let barCount = 11
    let heights: [CGFloat] = [0.16, 0.28, 0.44, 0.56, 0.48, 0.07, 0.48, 0.56, 0.44, 0.28, 0.16]
    let totalWidth = rect.width * 0.68
    let step = totalWidth / CGFloat(barCount - 1)
    let barWidth = rect.width * 0.044
    let startX = rect.midX - totalWidth * 0.5

    // Subtle vertical notch band highlight behind the carved center bar
    let notchBandW = rect.width * 0.13
    let notchBandRect = CGRect(
        x: rect.midX - notchBandW * 0.5,
        y: rect.minY,
        width: notchBandW,
        height: rect.height
    )
    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.24, alpha: 0.12).cgColor)
    ctx.fill(notchBandRect)

    for i in 0..<barCount {
        let x = startX + CGFloat(i) * step
        let h = rect.height * heights[i]
        let barRect = CGRect(x: x - barWidth * 0.5, y: rect.midY - h * 0.5, width: barWidth, height: h)
        let barPath = CGPath(roundedRect: barRect, cornerWidth: barWidth * 0.5, cornerHeight: barWidth * 0.5, transform: nil)

        if i == 5 {
            // Carved/notched center dot in warm amber
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.60, blue: 0.28, alpha: 0.95).cgColor)
            ctx.addPath(barPath)
            ctx.fillPath()
        } else {
            ctx.saveGState()
            ctx.addPath(barPath)
            ctx.clip()
            let barColors = [
                NSColor(calibratedRed: 0.20, green: 0.88, blue: 0.80, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.42, green: 0.95, blue: 0.90, alpha: 1.0).cgColor,
            ] as CFArray
            let barGrad = CGGradient(colorsSpace: colorSpace, colors: barColors, locations: [0.0, 1.0])!
            ctx.drawLinearGradient(
                barGrad,
                start: CGPoint(x: barRect.midX, y: barRect.minY),
                end: CGPoint(x: barRect.midX, y: barRect.maxY),
                options: []
            )
            ctx.restoreGState()
        }
    }

    // Crisp inner glass rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])!
}

let specs: [(size: Int, scale: Int, filename: String)] = [
    (16, 1, "icon_16x16.png"),
    (16, 2, "icon_16x16@2x.png"),
    (32, 1, "icon_32x32.png"),
    (32, 2, "icon_32x32@2x.png"),
    (128, 1, "icon_128x128.png"),
    (128, 2, "icon_128x128@2x.png"),
    (256, 1, "icon_256x256.png"),
    (256, 2, "icon_256x256@2x.png"),
    (512, 1, "icon_512x512.png"),
    (512, 2, "icon_512x512@2x.png"),
]

var imagesJSON: [[String: String]] = []
for spec in specs {
    let px = spec.size * spec.scale
    let data = renderIcon(size: px)
    try data.write(to: URL(fileURLWithPath: "\(iconsetDir)/\(spec.filename)"))
    imagesJSON.append([
        "filename": spec.filename,
        "idiom": "mac",
        "scale": "\(spec.scale)x",
        "size": "\(spec.size)x\(spec.size)",
    ])
}

let iconContents: [String: Any] = [
    "images": imagesJSON,
    "info": ["author": "xcode", "version": 1],
]
let jsonData = try JSONSerialization.data(withJSONObject: iconContents, options: [.prettyPrinted, .sortedKeys])
try jsonData.write(to: URL(fileURLWithPath: "\(iconsetDir)/Contents.json"))
print("Generated AppIcon.appiconset cleanly!")
