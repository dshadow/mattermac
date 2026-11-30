// Renders the Mattermac "B · Ligature" app icon: a monoline white "Mm" whose M and m share
// one stroke, on a blue gradient macOS rounded square.
//
// Usage: swift tools/AppIconGenerator.swift <output-directory>

import AppKit
import CoreGraphics
import Foundation

let canvas: CGFloat = 1024
let tileInset: CGFloat = 100
let tileSize = canvas - tileInset * 2
let tileCornerRadius: CGFloat = 185

func renderIcon(pixels: Int) -> Data {
  let scale = CGFloat(pixels) / canvas
  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  let context = CGContext(
    data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
    space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.scaleBy(x: scale, y: scale)
  // Flip to top-left origin so glyph coordinates read like the design.
  context.translateBy(x: 0, y: canvas)
  context.scaleBy(x: 1, y: -1)

  let tileRect = CGRect(x: tileInset, y: tileInset, width: tileSize, height: tileSize)
  let tilePath = CGPath(
    roundedRect: tileRect, cornerWidth: tileCornerRadius, cornerHeight: tileCornerRadius,
    transform: nil)

  // Drop shadow under the tile.
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: 10), blur: 20,
    color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
  context.addPath(tilePath)
  context.setFillColor(CGColor(srgbRed: 0.14, green: 0.38, blue: 0.88, alpha: 1))
  context.fillPath()
  context.restoreGState()

  // Vertical blue gradient fill.
  context.saveGState()
  context.addPath(tilePath)
  context.clip()
  let gradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
      CGColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1),
      CGColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1),
    ] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    gradient, start: CGPoint(x: 0, y: tileRect.minY), end: CGPoint(x: 0, y: tileRect.maxY),
    options: [])
  context.restoreGState()

  // Monoline "Mm": M's right stem doubles as the m's first stem.
  let unit = tileSize / 250
  func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: tileRect.minX + x * unit, y: tileRect.minY + y * unit)
  }
  let baseline: CGFloat = 196
  let capTop: CGFloat = 72
  let xTop: CGFloat = 112
  let leftStem: CGFloat = 38
  let sharedStem: CGFloat = 118
  let middleStem: CGFloat = 164
  let rightStem: CGFloat = 210
  let archRadius = (middleStem - sharedStem) / 2

  let glyph = CGMutablePath()
  // M: up the left stem, down to the vertex, up and down the shared stem.
  glyph.move(to: point(leftStem, baseline))
  glyph.addLine(to: point(leftStem, capTop))
  glyph.addLine(to: point((leftStem + sharedStem) / 2, 150))
  glyph.addLine(to: point(sharedStem, capTop))
  glyph.addLine(to: point(sharedStem, baseline))
  // m: first arch springs from the shared stem.
  glyph.move(to: point(sharedStem, xTop + archRadius))
  glyph.addArc(
    center: point(sharedStem + archRadius, xTop + archRadius), radius: archRadius * unit,
    startAngle: .pi, endAngle: 0, clockwise: false)
  glyph.addLine(to: point(middleStem, baseline))
  glyph.move(to: point(middleStem, xTop + archRadius))
  glyph.addArc(
    center: point(middleStem + archRadius, xTop + archRadius), radius: archRadius * unit,
    startAngle: .pi, endAngle: 0, clockwise: false)
  glyph.addLine(to: point(rightStem, baseline))

  context.addPath(glyph)
  context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
  context.setLineWidth(22 * unit)
  context.setLineCap(.round)
  context.setLineJoin(.round)
  context.strokePath()

  let image = context.makeImage()!
  let bitmap = NSBitmapImageRep(cgImage: image)
  return bitmap.representation(using: .png, properties: [:])!
}

let outputDirectory = URL(
  fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let suffix = scale == 1 ? "" : "@2x"
    let url = outputDirectory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
    try renderIcon(pixels: points * scale).write(to: url)
  }
}
