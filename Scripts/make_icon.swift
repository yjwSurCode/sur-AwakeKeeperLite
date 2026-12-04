// Draws the app icon and writes every size the asset catalog needs.
// Usage: swift Scripts/make_icon.swift AwakeKeeperLite/Assets.xcassets/AppIcon.appiconset

import AppKit
import CoreGraphics
import Foundation

let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: colorSpace,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255,
            CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255,
            alpha,
        ]
    )!
}

func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Fills `path` with a top-to-bottom gradient.
func fill(_ path: CGPath, in context: CGContext, top: UInt32, bottom: UInt32) {
    let bounds = path.boundingBox
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(top), color(bottom)] as CFArray,
        locations: [0, 1]
    )!
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: bounds.midX, y: bounds.maxY),
        end: CGPoint(x: bounds.midX, y: bounds.minY),
        options: []
    )
    context.restoreGState()
}

func fill(_ path: CGPath, in context: CGContext, color fillColor: CGColor) {
    context.addPath(path)
    context.setFillColor(fillColor)
    context.fillPath()
}

func withShadow(in context: CGContext, offsetY: CGFloat, blur: CGFloat, alpha: CGFloat, _ draw: () -> Void) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: offsetY), blur: blur, color: color(0x1B2A4A, alpha: alpha))
    draw()
    context.restoreGState()
}

/// A monitor: bezel, screen gradient, neck and foot. `frame` is the bezel rectangle.
func drawDisplay(in context: CGContext, frame: CGRect, bezel: UInt32, screenTop: UInt32, screenBottom: UInt32, wave: UInt32?) {
    let neck = CGRect(x: frame.midX - 26, y: frame.minY - 46, width: 52, height: 50)
    let foot = CGRect(x: frame.midX - 84, y: frame.minY - 60, width: 168, height: 20)
    fill(roundedPath(neck, radius: 4), in: context, top: 0xC9D0DB, bottom: 0xA9B2C0)
    fill(roundedPath(foot, radius: 10), in: context, top: 0xD6DCE5, bottom: 0xB4BCC9)

    withShadow(in: context, offsetY: -8, blur: 18, alpha: 0.22) {
        fill(roundedPath(frame, radius: 26), in: context, color: color(bezel))
    }

    let screen = frame.insetBy(dx: 14, dy: 14)
    let screenPath = roundedPath(screen, radius: 14)
    fill(screenPath, in: context, top: screenTop, bottom: screenBottom)

    guard let wave else { return }
    context.saveGState()
    context.addPath(screenPath)
    context.clip()
    let crest = screen.minY + screen.height * 0.52
    let path = CGMutablePath()
    path.move(to: CGPoint(x: screen.minX, y: crest))
    path.addCurve(
        to: CGPoint(x: screen.maxX, y: crest - 26),
        control1: CGPoint(x: screen.minX + screen.width * 0.32, y: crest + 74),
        control2: CGPoint(x: screen.minX + screen.width * 0.62, y: crest - 86)
    )
    path.addLine(to: CGPoint(x: screen.maxX, y: screen.minY))
    path.addLine(to: CGPoint(x: screen.minX, y: screen.minY))
    path.closeSubpath()
    fill(path, in: context, color: color(wave, alpha: 0.55))
    context.restoreGState()
}

func drawIcon(size: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // All geometry below is laid out on a 1024-point canvas.
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    // Background tile, following the macOS icon grid (824 pt square, continuous-looking corners).
    let tile = roundedPath(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 186)
    withShadow(in: context, offsetY: -12, blur: 24, alpha: 0.28) {
        fill(tile, in: context, color: color(0xEEF3FB))
    }
    fill(tile, in: context, top: 0xF8FBFF, bottom: 0xDFE9F8)

    context.saveGState()
    context.addPath(tile)
    context.clip()

    // Secondary display, dimmed, behind and to the right.
    drawDisplay(
        in: context,
        frame: CGRect(x: 470, y: 520, width: 380, height: 262),
        bezel: 0x2A344D,
        screenTop: 0x55678A,
        screenBottom: 0x38465F,
        wave: 0x2C3850
    )
    // Primary display, lit.
    drawDisplay(
        in: context,
        frame: CGRect(x: 176, y: 440, width: 468, height: 300),
        bezel: 0x263049,
        screenTop: 0xC8E8FF,
        screenBottom: 0x5FA8F5,
        wave: 0x2F86EA
    )

    // Brightness control pill.
    let pill = CGRect(x: 180, y: 178, width: 664, height: 150)
    withShadow(in: context, offsetY: -10, blur: 26, alpha: 0.18) {
        fill(roundedPath(pill, radius: 75), in: context, color: color(0xFFFFFF))
    }

    // Sun glyph.
    let sunCenter = CGPoint(x: pill.minX + 96, y: pill.midY)
    context.setFillColor(color(0x3A6DB8))
    context.fillEllipse(in: CGRect(x: sunCenter.x - 27, y: sunCenter.y - 27, width: 54, height: 54))
    context.setStrokeColor(color(0x3A6DB8))
    context.setLineWidth(11)
    context.setLineCap(.round)
    for step in 0..<8 {
        let angle = CGFloat(step) * .pi / 4
        context.move(to: CGPoint(x: sunCenter.x + cos(angle) * 43, y: sunCenter.y + sin(angle) * 43))
        context.addLine(to: CGPoint(x: sunCenter.x + cos(angle) * 54, y: sunCenter.y + sin(angle) * 54))
    }
    context.strokePath()

    // Slider track, filled portion and knob.
    let track = CGRect(x: pill.minX + 196, y: pill.midY - 16, width: 410, height: 32)
    let knobX = track.minX + track.width * 0.5
    fill(roundedPath(track, radius: 16), in: context, color: color(0xD3D9E2))
    let filled = CGRect(x: track.minX, y: track.minY, width: knobX - track.minX + 16, height: track.height)
    fill(roundedPath(filled, radius: 16), in: context, top: 0x66B2FF, bottom: 0x2D7FEA)
    withShadow(in: context, offsetY: -4, blur: 10, alpha: 0.3) {
        context.setFillColor(color(0xFFFFFF))
        context.fillEllipse(in: CGRect(x: knobX - 36, y: track.midY - 36, width: 72, height: 72))
    }

    context.restoreGState()
    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let representation = NSBitmapImageRep(cgImage: image)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try data.write(to: url)
}

// (points, scale) pairs required for a macOS app icon.
let variants: [(points: Int, scale: Int)] = [
    (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
]

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

var imageEntries: [[String: String]] = []
for variant in variants {
    let suffix = variant.scale == 1 ? "" : "@\(variant.scale)x"
    let filename = "icon_\(variant.points)x\(variant.points)\(suffix).png"
    try writePNG(drawIcon(size: variant.points * variant.scale), to: outputDirectory.appendingPathComponent(filename))
    imageEntries.append([
        "filename": filename,
        "idiom": "mac",
        "scale": "\(variant.scale)x",
        "size": "\(variant.points)x\(variant.points)",
    ])
}

let contents: [String: Any] = [
    "images": imageEntries,
    "info": ["author": "xcode", "version": 1],
]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: outputDirectory.appendingPathComponent("Contents.json"))
print("Wrote \(variants.count) icon images to \(outputDirectory.path)")
