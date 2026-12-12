import Foundation
import CoreGraphics
import CoreText
import UIKit

/// Draws captions, the hook banner and the end prompt with Core Text into transparent images.
/// The same images are used for preview and export, so what you see is what you save.
enum OverlayArt {
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }

    static let white = rgb(1, 1, 1)
    static let black = rgb(0, 0, 0)
    static let yellow = rgb(1, 0.88, 0.1)
    static let green = rgb(0.2, 1, 0.45)
    static let accent = rgb(1, 0.18, 0.33)

    static func font(_ size: CGFloat, heavy: Bool = true) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let traits: [String: Any] = [kCTFontWeightTrait as String: heavy ? 0.56 : 0.3]
        let attrs: [String: Any] = [kCTFontTraitsAttribute as String: traits]
        let desc = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), attrs as CFDictionary)
        return CTFontCreateWithFontDescriptor(desc, size, nil)
    }

    static func paragraph() -> CTParagraphStyle {
        var alignment = CTTextAlignment.center
        return withUnsafePointer(to: &alignment) { ptr in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: ptr)
            return CTParagraphStyleCreate(&setting, 1)
        }
    }

    struct Run {
        var text: String
        var color: CGColor
        var font: CTFont
    }

    static func attributed(_ runs: [Run], stroke: (CGColor, CGFloat)? = nil) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let p = paragraph()
        for r in runs {
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): r.font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): stroke?.0 ?? r.color,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): p,
            ]
            if let st = stroke {
                attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: Double(st.1))
                attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = st.0
            }
            s.append(NSAttributedString(string: r.text, attributes: attrs))
        }
        return s
    }

    /// Lays out runs centered, wrapped to maxWidth, with an optional background box and outline.
    static func render(_ runs: [Run], maxWidth: CGFloat, pad: CGFloat, background: CGColor?, radius: CGFloat,
                       outline: CGFloat?, shadow: Bool) -> CGImage? {
        let fill = attributed(runs)
        let setter = CTFramesetterCreateWithAttributedString(fill)
        let limit = CGSize(width: max(10, maxWidth - pad * 2), height: .greatestFiniteMagnitude)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, limit, nil)
        let extra: CGFloat = (outline ?? 0) * 0.5 + (shadow ? 8 : 0)
        let tw = ceil(size.width) + 4 + extra * 2
        let th = ceil(size.height) + 4 + extra * 2
        let w = Int(tw + pad * 2), h = Int(th + pad * 2)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        if let bg = background {
            let r = min(radius, canvas.height / 2 - 0.5, canvas.width / 2 - 0.5)
            ctx.addPath(CGPath(roundedRect: canvas, cornerWidth: max(0, r), cornerHeight: max(0, r), transform: nil))
            ctx.setFillColor(bg)
            ctx.fillPath()
        }
        let rect = CGRect(x: pad + extra, y: pad + extra, width: tw - extra * 2, height: th - extra * 2)
        let path = CGPath(rect: rect, transform: nil)
        func draw(_ s: NSAttributedString) {
            let fs = CTFramesetterCreateWithAttributedString(s)
            CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), path, nil), ctx)
        }
        if let o = outline, o > 0 {
            draw(attributed(runs, stroke: (black, o)))
        }
        if shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: rgb(0, 0, 0, 0.85))
        }
        draw(fill)
        return ctx.makeImage()
    }

    /// One caption page with the spoken word highlighted.
    static func caption(_ page: CaptionPage, active: Int?, settings: CaptionSettings, base: CGFloat) -> CGImage? {
        let size = base * 0.075 * CGFloat(min(1.6, max(0.6, settings.size)))
        let words = page.words.map { settings.uppercase ? $0.text.uppercased() : $0.text }
        if words.isEmpty { return nil }
        var runs: [Run] = []
        for (i, w) in words.enumerated() {
            let isActive = i == active
            let spoken = active.map { i <= $0 } ?? false
            var color = white
            var f = font(size)
            switch settings.style {
            case .boldPop:
                if isActive { color = yellow; f = font(size * 1.12) }
            case .classicBox:
                if isActive { color = yellow }
            case .minimalClean:
                color = isActive ? white : rgb(1, 1, 1, 0.72)
                f = font(size * 0.9, heavy: false)
            case .karaoke:
                color = spoken ? green : white
            }
            runs.append(Run(text: w + (i < words.count - 1 ? " " : ""), color: color, font: f))
        }
        switch settings.style {
        case .boldPop:
            return render(runs, maxWidth: base * 0.88, pad: size * 0.2, background: nil, radius: 0, outline: 14, shadow: false)
        case .classicBox:
            return render(runs, maxWidth: base * 0.88, pad: size * 0.35, background: rgb(0, 0, 0, 0.72), radius: size * 0.3, outline: nil, shadow: false)
        case .minimalClean:
            return render(runs, maxWidth: base * 0.86, pad: size * 0.2, background: nil, radius: 0, outline: nil, shadow: true)
        case .karaoke:
            return render(runs, maxWidth: base * 0.88, pad: size * 0.2, background: nil, radius: 0, outline: 12, shadow: true)
        }
    }

    /// Opening hook banner: bold white text on the accent color.
    static func hook(_ text: String, base: CGFloat) -> CGImage? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let size = base * 0.068
        return render([Run(text: t, color: white, font: font(size))], maxWidth: base * 0.9, pad: size * 0.45,
                      background: accent, radius: size * 0.4, outline: nil, shadow: false)
    }

    /// End comment prompt: a white card with dark text and a speech bubble.
    static func prompt(_ text: String, base: CGFloat) -> CGImage? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        let size = base * 0.055
        return render([Run(text: "💬 " + t, color: rgb(0.08, 0.08, 0.1), font: font(size))], maxWidth: base * 0.86,
                      pad: size * 0.55, background: rgb(1, 1, 1, 0.94), radius: size * 0.5, outline: nil, shadow: false)
    }
}
