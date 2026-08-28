#!/usr/bin/env swift
import AppKit
import CoreGraphics

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    // Background: deep blue rounded rect
    let radius = size * 0.22
    let bgRect = CGRect(x: 0, y: 0, width: size, height: size)
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Gradient background
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let gradientColors = [
        CGColor(red: 0.10, green: 0.45, blue: 0.95, alpha: 1.0),
        CGColor(red: 0.05, green: 0.28, blue: 0.75, alpha: 1.0)
    ] as CFArray
    let locations: [CGFloat] = [0.0, 1.0]
    let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations)!

    ctx.addPath(bgPath)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: size * 0.5, y: size),
        end: CGPoint(x: size * 0.5, y: 0),
        options: []
    )
    ctx.resetClip()

    // Main speech bubble
    let bubbleInset = size * 0.14
    let bubbleW = size - bubbleInset * 2
    let bubbleH = bubbleW * 0.72
    let bubbleX = bubbleInset
    let bubbleY = size * 0.30
    let bubbleR = size * 0.12

    let bubble = CGMutablePath()
    bubble.addRoundedRect(
        in: CGRect(x: bubbleX, y: bubbleY, width: bubbleW, height: bubbleH),
        cornerWidth: bubbleR,
        cornerHeight: bubbleR
    )
    // Tail pointing down-left
    let tailTipX = bubbleX + bubbleW * 0.22
    let tailTipY = bubbleY - size * 0.10
    let tailBaseLeft = bubbleX + size * 0.08
    let tailBaseRight = bubbleX + size * 0.22
    bubble.move(to: CGPoint(x: tailBaseLeft, y: bubbleY + size * 0.01))
    bubble.addLine(to: CGPoint(x: tailTipX, y: tailTipY))
    bubble.addLine(to: CGPoint(x: tailBaseRight, y: bubbleY))

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.addPath(bubble)
    ctx.fillPath()

    // Three message lines inside bubble
    let lineH = size * 0.055
    let lineR = lineH / 2
    let lineX = bubbleX + bubbleW * 0.14
    let lineColor = CGColor(red: 0.10, green: 0.45, blue: 0.95, alpha: 0.85)

    let lineWidths: [CGFloat] = [0.62, 0.48, 0.56]
    let lineStartY = bubbleY + bubbleH * 0.62

    for (i, widthFraction) in lineWidths.enumerated() {
        let lw = bubbleW * widthFraction
        let ly = lineStartY - CGFloat(i) * lineH * 1.9
        let linePath = CGPath(
            roundedRect: CGRect(x: lineX, y: ly, width: lw, height: lineH),
            cornerWidth: lineR, cornerHeight: lineR,
            transform: nil
        )
        ctx.setFillColor(lineColor)
        ctx.addPath(linePath)
        ctx.fillPath()
    }

    // Small arrow (export/extract indicator) bottom-right
    let arrowCX = size * 0.72
    let arrowCY = size * 0.20
    let arrowR = size * 0.12
    let circleRect = CGRect(
        x: arrowCX - arrowR, y: arrowCY - arrowR,
        width: arrowR * 2, height: arrowR * 2
    )
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.25))
    ctx.fillEllipse(in: circleRect)

    // Arrow up symbol
    let aw = arrowR * 0.55
    let ah = arrowR * 0.75
    let ax = arrowCX - aw / 2
    let ay = arrowCY - ah * 0.45
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
    ctx.setLineWidth(size * 0.025)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: arrowCX, y: ay + ah))
    ctx.addLine(to: CGPoint(x: arrowCX, y: ay))
    ctx.move(to: CGPoint(x: arrowCX, y: ay))
    ctx.addLine(to: CGPoint(x: ax, y: ay + aw * 0.8))
    ctx.move(to: CGPoint(x: arrowCX, y: ay))
    ctx.addLine(to: CGPoint(x: ax + aw, y: ay + aw * 0.8))
    ctx.strokePath()

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, to path: String, size: Int) {
    let resized = NSImage(size: NSSize(width: size, height: size))
    resized.lockFocus()
    image.draw(
        in: NSRect(x: 0, y: 0, width: size, height: size),
        from: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height),
        operation: .copy,
        fraction: 1.0
    )
    resized.unlockFocus()

    guard let tiff = resized.tiffRepresentation,
          let bitmapRep = NSBitmapImageRep(data: tiff),
          let png = bitmapRep.representation(using: .png, properties: [:]) else {
        print("Failed to generate PNG for size \(size)")
        return
    }
    do {
        try png.write(to: URL(fileURLWithPath: path))
        print("Wrote \(size)x\(size) → \(path)")
    } catch {
        print("Error writing \(path): \(error)")
    }
}

let outputDir = "Sources/MessageExtract/Assets.xcassets/AppIcon.appiconset"
let sizes = [16, 32, 64, 128, 256, 512, 1024]

let master = drawIcon(size: 1024)

for size in sizes {
    let filename = "icon_\(size)x\(size).png"
    savePNG(master, to: "\(outputDir)/\(filename)", size: size)
}

print("Done.")
