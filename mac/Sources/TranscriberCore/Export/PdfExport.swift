import CoreGraphics
import CoreText
import Foundation

private let pageWidth: CGFloat = 612
private let pageHeight: CGFloat = 792
private let margin: CGFloat = 72

private struct TextStyle {
    var fontName: String
    var size: CGFloat
    var color: CGColor
    var lineGap: CGFloat = 0
    var indent: CGFloat = 0

    var font: CTFont { CTFontCreateWithName(fontName as CFString, size, nil) }
    var lineHeight: CGFloat {
        let f = font
        return CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)
    }
}

private func hex(_ value: UInt32) -> CGColor {
    CGColor(
        srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255, alpha: 1)
}

private enum Item {
    case text(String, TextStyle)
    /// Vertical space, in multiples of the line height of `TextStyle` (pdfkit's moveDown).
    case gap(Double, TextStyle)
    case divider
}

private enum Placed {
    case line(CTLine, x: CGFloat, baseline: CGFloat)
    case rule(y: CGFloat)
}

private func attributed(_ text: String, _ style: TextStyle) -> CFAttributedString {
    let attrs: [CFString: Any] = [kCTFontAttributeName: style.font, kCTForegroundColorAttributeName: style.color]
    return CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)
}

/// Flows the items onto letter pages inside the margins and returns what to draw on each.
private func layout(_ items: [Item]) -> [[Placed]] {
    var pages: [[Placed]] = [[]]
    var top = margin // distance from the top edge of the page
    let bottomLimit = pageHeight - margin

    func ensureRoom(_ height: CGFloat) {
        if top + height > bottomLimit && top > margin {
            pages.append([])
            top = margin
        }
    }

    for item in items {
        switch item {
        case let .gap(lines, style):
            top += CGFloat(lines) * style.lineHeight
        case .divider:
            ensureRoom(1)
            pages[pages.count - 1].append(.rule(y: pageHeight - top))
        case let .text(text, style):
            let font = style.font
            let ascent = CTFontGetAscent(font)
            let height = style.lineHeight + style.lineGap
            let width = pageWidth - 2 * margin - style.indent
            let x = margin + style.indent
            for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = String(paragraph).replacingOccurrences(of: "\r", with: "")
                if line.isEmpty {
                    ensureRoom(height)
                    top += height
                    continue
                }
                let string = attributed(line, style)
                let typesetter = CTTypesetterCreateWithAttributedString(string)
                let length = CFAttributedStringGetLength(string)
                var start = 0
                while start < length {
                    let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
                    let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                    ensureRoom(height)
                    pages[pages.count - 1].append(.line(ctLine, x: x, baseline: pageHeight - top - ascent))
                    top += height
                    start += count
                }
            }
        }
    }
    return pages
}

private func drawCentered(_ text: String, style: TextStyle, in context: CGContext, baseline: CGFloat) {
    let line = CTLineCreateWithAttributedString(attributed(text, style))
    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    context.textPosition = CGPoint(x: margin + (pageWidth - 2 * margin - width) / 2, y: baseline)
    CTLineDraw(line, context)
}

public func exportPDF(
    _ transcript: String, title: String, date: Date, timeZone: TimeZone = .current, summary: Summary?, to url: URL
) throws {
    let ink = hex(0x1A1A1A)
    let body = TextStyle(fontName: "Times-Roman", size: 12, color: ink, lineGap: 4)
    let dateStyle = TextStyle(fontName: "Times-Roman", size: 11, color: hex(0x666666))
    let titleStyle = TextStyle(fontName: "Times-Bold", size: 20, color: ink)

    var items: [Item] = [
        .text(title, TextStyle(fontName: "Times-Bold", size: 20, color: hex(0x000000))),
        .gap(0.4, titleStyle),
        .text(transcribedOnLine(date, timeZone: timeZone), dateStyle),
        .gap(0.8, dateStyle),
        .divider,
        .gap(0.8, dateStyle),
    ]
    if let summary {
        let heading = TextStyle(fontName: "Times-Bold", size: 14, color: ink)
        var plain = body
        plain.lineGap = 2
        var point = plain
        point.indent = 18
        items += [
            .text(summaryHeading(summary), heading),
            .gap(0.3, heading),
            .text(summary.overview, body),
            .gap(0.4, body),
        ]
        for topic in summary.topics {
            let time = formatTopicTime(topic.startSec)
            items.append(.text("•  \(time.isEmpty ? "" : "\(time)  ")\(topic.title)", plain))
            for p in topic.points ?? [] { items.append(.text("–  \(p)", point)) }
        }
        items += [.gap(0.8, body), .divider, .gap(0.8, body)]
    }
    items.append(.text(transcript, body))

    let pages = layout(items)
    var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
    guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
        throw ExportError(message: "Could not create the PDF at \(url.path).")
    }
    let footer = TextStyle(fontName: "Times-Roman", size: 10, color: hex(0x999999))
    for (index, page) in pages.enumerated() {
        context.beginPDFPage(nil)
        for placed in page {
            switch placed {
            case let .line(line, x, baseline):
                context.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(line, context)
            case let .rule(y):
                context.setStrokeColor(hex(0xCCCCCC))
                context.setLineWidth(0.5)
                context.move(to: CGPoint(x: margin, y: y))
                context.addLine(to: CGPoint(x: pageWidth - margin, y: y))
                context.strokePath()
            }
        }
        // Like pdfkit, the footer text's top edge sits 50 pt above the bottom of the page.
        drawCentered("Page \(index + 1) of \(pages.count)", style: footer, in: context, baseline: 50 - CTFontGetAscent(footer.font))
        context.endPDFPage()
    }
    context.closePDF()
}
