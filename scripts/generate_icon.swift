#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconsetDir = URL(fileURLWithPath: "/tmp").appendingPathComponent("YapLite-\(UUID().uuidString).iconset", isDirectory: true)
let outputICNS = root.appendingPathComponent("Resources/AppIcon.icns")

try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconsetDir) }

func drawIcon(pixelSize: Int, pointSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Apple macOS Big Sur+ standard icon inset (~9.76% margin, continuous corner radius ~22.4% of body)
    let margin = s * 0.095
    let bodyRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let cornerRadius = bodyRect.width * 0.225

    // Subtle outer drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.035,
        color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42)
    )
    let outerPath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(outerPath)
    ctx.setFillColor(CGColor(srgbRed: 0.086, green: 0.082, blue: 0.075, alpha: 1.0)) // #161513 Warm Graphite
    ctx.fillPath()
    ctx.restoreGState()

    // Clip interior to squircle
    ctx.saveGState()
    ctx.addPath(outerPath)
    ctx.clip()

    // Subtle anodized top-to-bottom surface step (#211F1C -> #121110)
    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(srgbRed: 0.137, green: 0.129, blue: 0.118, alpha: 1.0),
            CGColor(srgbRed: 0.071, green: 0.067, blue: 0.063, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: s * 0.5, y: bodyRect.maxY),
        end: CGPoint(x: s * 0.5, y: bodyRect.minY),
        options: []
    )

    // Recessed inner studio dial well
    let wellInset = bodyRect.width * 0.13
    let wellRect = bodyRect.insetBy(dx: wellInset, dy: wellInset)
    let wellRadius = wellRect.width * 0.19
    let wellPath = CGPath(roundedRect: wellRect, cornerWidth: wellRadius, cornerHeight: wellRadius, transform: nil)
    ctx.addPath(wellPath)
    ctx.setFillColor(CGColor(srgbRed: 0.059, green: 0.055, blue: 0.051, alpha: 0.85))
    ctx.fillPath()

    ctx.addPath(wellPath)
    ctx.setStrokeColor(CGColor(srgbRed: 0.937, green: 0.925, blue: 0.902, alpha: 0.09))
    ctx.setLineWidth(max(1.0, s * 0.004))
    ctx.strokePath()

    // Subtle OnlyOffline "OO" double-ring mark in top-left of studio well
    let ringR = s * 0.028
    let ringStroke = max(1.2, s * 0.008)
    let ooY = wellRect.maxY - wellRect.height * 0.15
    let ooLeftX = wellRect.minX + wellRect.width * 0.16
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(srgbRed: 0.937, green: 0.925, blue: 0.902, alpha: 0.55))
    ctx.setLineWidth(ringStroke)
    ctx.strokeEllipse(in: CGRect(x: ooLeftX - ringR, y: ooY - ringR, width: ringR * 2, height: ringR * 2))
    ctx.strokeEllipse(in: CGRect(x: ooLeftX + ringR * 1.45, y: ooY - ringR, width: ringR * 2, height: ringR * 2))
    ctx.restoreGState()

    // Recorder Ember tally indicator in top-right corner of the inner well (#E06336)
    let tallyRadius = s * 0.036
    let tallyCenter = CGPoint(
        x: wellRect.maxX - wellRect.width * 0.15,
        y: wellRect.maxY - wellRect.height * 0.15
    )
    ctx.fillEllipse(in: CGRect(
        x: tallyCenter.x - tallyRadius,
        y: tallyCenter.y - tallyRadius,
        width: tallyRadius * 2,
        height: tallyRadius * 2
    ))
    ctx.saveGState()
    ctx.setFillColor(CGColor(srgbRed: 0.878, green: 0.388, blue: 0.212, alpha: 1.0)) // #E06336 Ember
    ctx.fillEllipse(in: CGRect(
        x: tallyCenter.x - tallyRadius,
        y: tallyCenter.y - tallyRadius,
        width: tallyRadius * 2,
        height: tallyRadius * 2
    ))
    ctx.restoreGState()

    // 5 crisp tactile studio waveform bars (representing 2-speaker diarized dialogue: Ember + Warm Off-White)
    let heights: [CGFloat] = [0.22, 0.44, 0.62, 0.36, 0.50]
    let isEmberBar: [Bool] = [false, true, false, true, false]
    let barWidth = s * 0.056
    let barGap = s * 0.042
    let totalBarsWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * barGap
    let startX = (s - totalBarsWidth) * 0.5
    let centerY = s * 0.485

    for i in 0..<heights.count {
        let barH = wellRect.height * heights[i]
        let x = startX + CGFloat(i) * (barWidth + barGap)
        let y = centerY - barH * 0.5
        let barRect = CGRect(x: x, y: y, width: barWidth, height: barH)
        let barPath = CGPath(roundedRect: barRect, cornerWidth: barWidth * 0.5, cornerHeight: barWidth * 0.5, transform: nil)
        ctx.addPath(barPath)
        if isEmberBar[i] {
            ctx.setFillColor(CGColor(srgbRed: 0.878, green: 0.388, blue: 0.212, alpha: 1.0)) // #E06336
        } else {
            ctx.setFillColor(CGColor(srgbRed: 0.937, green: 0.925, blue: 0.902, alpha: 1.0)) // #EFECE6
        }
        ctx.fillPath()
    }

    ctx.restoreGState()

    // Outer 1px machined bevel rim
    ctx.saveGState()
    let strokeRect = bodyRect.insetBy(dx: max(0.5, s * 0.003), dy: max(0.5, s * 0.003))
    let strokePath = CGPath(roundedRect: strokeRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(strokePath)
    ctx.setStrokeColor(CGColor(srgbRed: 0.937, green: 0.925, blue: 0.902, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.006))
    ctx.strokePath()
    ctx.restoreGState()

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: pointSize, height: pointSize)
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int, Int)] = [
    ("icon_16x16.png", 16, 16),
    ("icon_16x16@2x.png", 32, 16),
    ("icon_32x32.png", 32, 32),
    ("icon_32x32@2x.png", 64, 32),
    ("icon_128x128.png", 128, 128),
    ("icon_128x128@2x.png", 256, 128),
    ("icon_256x256.png", 256, 256),
    ("icon_256x256@2x.png", 512, 256),
    ("icon_512x512.png", 512, 512),
    ("icon_512x512@2x.png", 1024, 512)
]

for (filename, px, pt) in specs {
    let png = drawIcon(pixelSize: px, pointSize: pt)
    try png.write(to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()

guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with code \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(outputICNS.path)")
