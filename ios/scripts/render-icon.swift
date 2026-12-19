// Renders the app icon: tailmux's 3×3 dot grid with the "T" lit, one
// tailnet color per dot. Run from ios/: swift scripts/render-icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = "Tailmux/Assets.xcassets/AppIcon.appiconset"

// The menu bar app's tailnet palette, in the order dots light.
let palette: [(CGFloat, CGFloat, CGFloat)] = [
    (0.25, 0.52, 0.96), (0.95, 0.55, 0.20), (0.30, 0.73, 0.47), (0.80, 0.35, 0.75), (0.93, 0.36, 0.40),
]
let fillOrder = [0, 1, 2, 4, 7] // top row, then down the middle: the "T"

enum Style { case light, dark, tinted }

func render(_ style: Style, _ name: String) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size)
    // CoreGraphics' origin is bottom-left; draw top-down.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    switch style {
    case .light:
        let g = CGGradient(colorsSpace: cs, colors: [
            CGColor(red: 0.16, green: 0.18, blue: 0.25, alpha: 1),
            CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: s, y: s), options: [])
    case .dark:
        break // iOS draws its own dark background behind a transparent icon
    case .tinted:
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
    }

    let d = s * 0.175, gap = s * 0.07
    let origin = (s - (3 * d + 2 * gap)) / 2
    for i in 0..<9 {
        let rect = CGRect(x: origin + CGFloat(i % 3) * (d + gap), y: origin + CGFloat(i / 3) * (d + gap), width: d, height: d)
        if let k = fillOrder.firstIndex(of: i) {
            let (r, gr, b) = palette[k]
            let base: CGColor, hi: CGColor
            if style == .tinted {
                base = CGColor(gray: 0.62 + 0.08 * CGFloat(k % 3), alpha: 1)
                hi = CGColor(gray: 0.92, alpha: 1)
            } else {
                base = CGColor(red: r, green: gr, blue: b, alpha: 1)
                hi = CGColor(red: min(1, r + 0.09), green: min(1, gr + 0.09), blue: min(1, b + 0.09), alpha: 1)
            }
            // A soft glow, then the dot with a light top-left highlight.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: d * 0.35, color: base.copy(alpha: style == .tinted ? 0.25 : 0.55))
            ctx.setFillColor(base)
            ctx.fillEllipse(in: rect)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addEllipse(in: rect)
            ctx.clip()
            let g = CGGradient(colorsSpace: cs, colors: [hi, base] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: rect.minX + d * 0.35, y: rect.minY + d * 0.3), startRadius: 0,
                                   endCenter: CGPoint(x: rect.midX, y: rect.midY), endRadius: d * 0.6, options: [.drawsAfterEndLocation])
            ctx.restoreGState()
        } else {
            ctx.setFillColor(CGColor(gray: 1, alpha: style == .tinted ? 0.22 : 0.13))
            ctx.fillEllipse(in: rect)
        }
    }

    let url = URL(fileURLWithPath: "\(out)/\(name)")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

render(.light, "icon.png")
render(.dark, "icon-dark.png")
render(.tinted, "icon-tinted.png")

let contents = """
{
  "images" : [
    { "filename" : "icon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "icon-dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "icon-tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""
try! contents.write(toFile: "\(out)/Contents.json", atomically: true, encoding: .utf8)
print("wrote \(out)")
