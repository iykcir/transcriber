import Foundation

/// A failure while writing an export file.
public struct ExportError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

/// Escapes `& < > " '` and drops characters XML 1.0 forbids (controls other
/// than tab, LF and CR), which Word refuses to open.
private func xmlEscape(_ text: String) -> String {
    var out = ""
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x09, 0x0A, 0x0D, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.unicodeScalars.append(scalar)
            }
        default: break
        }
    }
    return out
}

private struct RunStyle {
    var size = 24
    var bold = false
    var italic = false
    var color: String?
}

private func run(_ text: String, _ style: RunStyle = RunStyle()) -> String {
    var props = "<w:rFonts w:ascii=\"Times New Roman\" w:hAnsi=\"Times New Roman\" w:cs=\"Times New Roman\"/>"
    if style.bold { props += "<w:b/>" }
    if style.italic { props += "<w:i/>" }
    if let color = style.color { props += "<w:color w:val=\"\(color)\"/>" }
    props += "<w:sz w:val=\"\(style.size)\"/>"
    return "<w:r><w:rPr>\(props)</w:rPr><w:t xml:space=\"preserve\">\(xmlEscape(text))</w:t></w:r>"
}

private func paragraph(_ runs: [String], after: Int, style: String? = nil, indentLeft: Int? = nil) -> String {
    var props = ""
    if let style { props += "<w:pStyle w:val=\"\(style)\"/>" }
    props += "<w:spacing w:after=\"\(after)\"/>"
    if let indentLeft { props += "<w:ind w:left=\"\(indentLeft)\"/>" }
    return "<w:p><w:pPr>\(props)</w:pPr>\(runs.joined())</w:p>"
}

private func documentXML(
    _ transcript: String, title: String, date: Date, timeZone: TimeZone, summary: Summary?
) -> String {
    var paragraphs = [
        paragraph([run(title, RunStyle(size: 48, bold: true))], after: 80, style: "Heading1"),
        paragraph([run(transcribedOnLine(date, timeZone: timeZone), RunStyle(size: 20, italic: true, color: "666666"))], after: 240),
    ]
    if let summary {
        paragraphs.append(paragraph([run(summaryHeading(summary), RunStyle(size: 28, bold: true))], after: 120, style: "Heading2"))
        paragraphs.append(paragraph([run(summary.overview)], after: 120))
        for topic in summary.topics {
            let time = formatTopicTime(topic.startSec)
            var runs = [run("•  ")]
            if !time.isEmpty { runs.append(run("\(time)  ", RunStyle(bold: true))) }
            runs.append(run(topic.title))
            paragraphs.append(paragraph(runs, after: 60))
            for point in topic.points ?? [] {
                paragraphs.append(paragraph([run("–  \(point)")], after: 40, indentLeft: 720))
            }
        }
        paragraphs.append(paragraph([], after: 240))
    }
    // A blank transcript line stays an empty paragraph, as in the Electron export.
    for line in transcript.split(separator: "\n", omittingEmptySubsequences: false) {
        paragraphs.append(paragraph([run(String(line))], after: 120))
    }
    return """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(paragraphs.joined())<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
    """
}

private let contentTypesXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>
"""

private let packageRelsXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
"""

private let documentRelsXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
"""

private let stylesXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman" w:cs="Times New Roman"/><w:sz w:val="24"/></w:rPr></w:rPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="48"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style></w:styles>
"""

/// Writes a Word document: the four package parts by hand, zipped with
/// `/usr/bin/zip`. An existing file at `url` is replaced.
public func exportDOCX(
    _ transcript: String, title: String, date: Date, timeZone: TimeZone = .current, summary: Summary?, to url: URL
) throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appending(path: "transcriber-docx-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    do {
        try fm.createDirectory(at: dir.appending(path: "_rels"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appending(path: "word/_rels"), withIntermediateDirectories: true)
        let parts: [(String, String)] = [
            ("[Content_Types].xml", contentTypesXML),
            ("_rels/.rels", packageRelsXML),
            ("word/document.xml", documentXML(transcript, title: title, date: date, timeZone: timeZone, summary: summary)),
            ("word/_rels/document.xml.rels", documentRelsXML),
            ("word/styles.xml", stylesXML),
        ]
        for (path, content) in parts {
            try Data(content.utf8).write(to: dir.appending(path: path))
        }
    } catch {
        throw ExportError(message: "Could not prepare the Word document: \(error.localizedDescription)")
    }

    // zip appends to an existing archive, so build into the temp dir and then replace the target.
    let built = dir.appending(path: "out.docx")
    let zip = Process()
    zip.executableURL = URL(filePath: "/usr/bin/zip")
    zip.currentDirectoryURL = dir
    zip.arguments = ["-q", "-X", "-r", "out.docx", "[Content_Types].xml", "_rels", "word"]
    let errPipe = Pipe()
    zip.standardError = errPipe
    zip.standardOutput = FileHandle.nullDevice
    do { try zip.run() } catch {
        throw ExportError(message: "Could not run zip: \(error.localizedDescription)")
    }
    let stderr = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    zip.waitUntilExit()
    guard zip.terminationStatus == 0 else {
        throw ExportError(message: "zip failed (exit \(zip.terminationStatus)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    do {
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: built)
        } else {
            try fm.moveItem(at: built, to: url)
        }
    } catch {
        throw ExportError(message: "Could not save the Word document: \(error.localizedDescription)")
    }
}
