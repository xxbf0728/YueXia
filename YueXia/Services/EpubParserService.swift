import Foundation

enum EpubPageProgressionDirection: String, Equatable {
    case ltr
    case rtl
    case `default`
}

struct EpubBookData {
    let title: String?
    let author: String?
    let coverData: Data?
    let chapters: [ChapterItem]
    let extractedRootURL: URL
    var pageProgressionDirection: EpubPageProgressionDirection = .default
    var hasVerticalWritingCSS: Bool = false

    var isRTL: Bool {
        pageProgressionDirection == .rtl || (pageProgressionDirection == .default && hasVerticalWritingCSS)
    }
}

final class EpubParserService {
    static let shared = EpubParserService()

    private init() {}

    func ensureExtracted(bookId: UUID, epubURL: URL) throws -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let targetDir = caches.appendingPathComponent("EPUB/\(bookId.uuidString)", isDirectory: true)
        let marker = targetDir.appendingPathComponent(".extracted")
        if FileManager.default.fileExists(atPath: marker.path) {
            return targetDir
        }
        if FileManager.default.fileExists(atPath: targetDir.path) {
            try? FileManager.default.removeItem(at: targetDir)
        }
        let archive = try ZipArchive(url: epubURL)
        try archive.extractAll(to: targetDir)
        try Data("ok".utf8).write(to: marker)
        return targetDir
    }

    func parseBook(bookId: UUID, epubURL: URL) throws -> EpubBookData {
        let rootDir = try ensureExtracted(bookId: bookId, epubURL: epubURL)
        let containerURL = rootDir.appendingPathComponent("META-INF/container.xml")

        var opfRelativePath: String?
        if let containerData = try? Data(contentsOf: containerURL) {
            let containerParser = ContainerXMLParser()
            opfRelativePath = containerParser.parseRootfilePath(data: containerData)
        }

        if opfRelativePath == nil {
            opfRelativePath = findFirstOPF(in: rootDir)
        }

        guard let opfRel = opfRelativePath else {
            return fallbackParse(rootDir: rootDir)
        }

        let opfURL = rootDir.appendingPathComponent(opfRel)
        let opfDir = opfURL.deletingLastPathComponent()
        guard let opfData = try? Data(contentsOf: opfURL) else {
            return fallbackParse(rootDir: rootDir)
        }

        let opfParser = OPFXMLParser()
        let opfResult = opfParser.parse(data: opfData)

        // Parse TOC titles from nav.xhtml or toc.ncx
        var hrefTitleMap: [String: String] = [:]
        if let navItem = opfResult.manifest.values.first(where: { $0.properties?.contains("nav") == true }) {
            let navURL = opfDir.appendingPathComponent(navItem.href)
            if let navData = try? Data(contentsOf: navURL) {
                let navTitles = NavHTMLTitleParser().parse(data: navData, baseDir: navURL.deletingLastPathComponent(), opfDir: opfDir)
                hrefTitleMap.merge(navTitles) { current, _ in current }
            }
        }
        if hrefTitleMap.isEmpty,
           let ncxItem = opfResult.manifest.values.first(where: {
               $0.mediaType == "application/x-dtbncx+xml" || $0.href.lowercased().hasSuffix(".ncx")
           }) {
            let ncxURL = opfDir.appendingPathComponent(ncxItem.href)
            if let ncxData = try? Data(contentsOf: ncxURL) {
                let ncxTitles = NCXXMLTitleParser().parse(data: ncxData, baseDir: ncxURL.deletingLastPathComponent(), opfDir: opfDir)
                hrefTitleMap.merge(ncxTitles) { current, _ in current }
            }
        }

        // Cover extraction
        var coverData: Data?
        if let coverId = opfResult.coverMetaId,
           let coverManifest = opfResult.manifest[coverId] {
            coverData = try? Data(contentsOf: opfDir.appendingPathComponent(coverManifest.href))
        }
        if coverData == nil,
           let coverPropItem = opfResult.manifest.values.first(where: { $0.properties?.contains("cover-image") == true }) {
            coverData = try? Data(contentsOf: opfDir.appendingPathComponent(coverPropItem.href))
        }
        if coverData == nil,
           let coverNamed = opfResult.manifest.values.first(where: {
               $0.id.lowercased().contains("cover") && ($0.mediaType.hasPrefix("image/"))
           }) {
            coverData = try? Data(contentsOf: opfDir.appendingPathComponent(coverNamed.href))
        }

        // Build ordered chapters from spine
        var chapters: [ChapterItem] = []
        let opfSubpath = relativeSubpath(from: rootDir, to: opfDir)

        for idref in opfResult.spineIdRefs {
            guard let item = opfResult.manifest[idref] else { continue }
            let cleanHref = item.href.removingPercentEncoding ?? item.href
            let fullRel = opfSubpath.isEmpty ? cleanHref : "\(opfSubpath)/\(cleanHref)"
            let fileURL = rootDir.appendingPathComponent(fullRel)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }

            let html = try? String(contentsOf: fileURL, encoding: .utf8)
            let normalizedLookup = cleanHref.components(separatedBy: "#").first ?? cleanHref
            let fallbackTitle = html.flatMap { extractHTMLTitle(from: $0) } ?? "第 \(chapters.count + 1) 节"
            let title = hrefTitleMap[normalizedLookup] ?? hrefTitleMap[cleanHref] ?? fallbackTitle
            let wordCount: Int? = html.map { rawHTML in
                let plain = stripHTML(rawHTML)
                return plain.filter { !$0.isWhitespace }.count
            }

            chapters.append(
                ChapterItem(
                    index: chapters.count,
                    title: title,
                    startOffset: chapters.count,
                    endOffset: chapters.count + 1,
                    href: fullRel,
                    wordCount: wordCount
                )
            )
        }

        if chapters.isEmpty {
            return fallbackParse(
                rootDir: rootDir,
                title: opfResult.title,
                author: opfResult.author,
                coverData: coverData,
                pageProgressionDirection: opfResult.pageProgressionDirection
            )
        }

        let hasVerticalCSS = detectVerticalWritingCSS(
            opfDir: opfDir,
            manifest: opfResult.manifest,
            chapters: chapters,
            rootDir: rootDir
        )

        return EpubBookData(
            title: opfResult.title,
            author: opfResult.author,
            coverData: coverData,
            chapters: chapters,
            extractedRootURL: rootDir,
            pageProgressionDirection: opfResult.pageProgressionDirection,
            hasVerticalWritingCSS: hasVerticalCSS
        )
    }

    func plainText(for chapter: ChapterItem, extractedRoot: URL) -> String {
        guard let href = chapter.href else { return "" }
        let fileURL = extractedRoot.appendingPathComponent(href)
        guard let html = try? String(contentsOf: fileURL, encoding: .utf8) else { return "" }
        return stripHTML(html)
    }

    func search(query: String, chapters: [ChapterItem], extractedRoot: URL, maxResults: Int = 100) -> [ChapterSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var hits: [ChapterSearchHit] = []
        for chapter in chapters {
            if hits.count >= maxResults { break }
            let text = plainText(for: chapter, extractedRoot: extractedRoot) as NSString
            guard text.length > 0 else { continue }

            var searchPos = 0
            while searchPos < text.length && hits.count < maxResults {
                let range = text.range(
                    of: trimmed,
                    options: [.caseInsensitive],
                    range: NSRange(location: searchPos, length: text.length - searchPos)
                )
                if range.location == NSNotFound { break }

                let snippetStart = max(0, range.location - 24)
                let snippetEnd = min(text.length, range.location + range.length + 36)
                let snippet = text.substring(with: NSRange(location: snippetStart, length: snippetEnd - snippetStart))
                    .replacingOccurrences(of: "\n", with: " ")

                hits.append(
                    ChapterSearchHit(
                        chapterIndex: chapter.index,
                        chapterTitle: chapter.title,
                        offsetInChapter: range.location,
                        matchLength: range.length,
                        snippet: (snippetStart > 0 ? "..." : "") + snippet + (snippetEnd < text.length ? "..." : "")
                    )
                )
                searchPos = range.location + max(1, range.length)
            }
        }
        return hits
    }

    private func fallbackParse(
        rootDir: URL,
        title: String? = nil,
        author: String? = nil,
        coverData: Data? = nil,
        pageProgressionDirection: EpubPageProgressionDirection = .default
    ) -> EpubBookData {
        var htmlFiles: [String] = []
        if let enumerator = FileManager.default.enumerator(at: rootDir, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                if ext == "xhtml" || ext == "html" || ext == "htm" {
                    let rel = relativeSubpath(from: rootDir, to: fileURL)
                    htmlFiles.append(rel)
                }
            }
        }
        htmlFiles.sort { $0.localizedStandardCompare($1) == .orderedAscending }

        let chapters = htmlFiles.enumerated().map { idx, rel in
            let fileURL = rootDir.appendingPathComponent(rel)
            let html = try? String(contentsOf: fileURL, encoding: .utf8)
            let wordCount: Int? = html.map { rawHTML in
                let plain = stripHTML(rawHTML)
                return plain.filter { !$0.isWhitespace }.count
            }
            return ChapterItem(
                index: idx,
                title: html.flatMap { extractHTMLTitle(from: $0) } ?? "第 \(idx + 1) 节",
                startOffset: idx,
                endOffset: idx + 1,
                href: rel,
                wordCount: wordCount
            )
        }
        let hasVerticalCSS = detectVerticalWritingCSS(
            opfDir: rootDir,
            manifest: [:],
            chapters: chapters,
            rootDir: rootDir
        )
        return EpubBookData(
            title: title,
            author: author,
            coverData: coverData,
            chapters: chapters,
            extractedRootURL: rootDir,
            pageProgressionDirection: pageProgressionDirection,
            hasVerticalWritingCSS: hasVerticalCSS
        )
    }

    private func detectVerticalWritingCSS(
        opfDir: URL,
        manifest: [String: OPFManifestItem],
        chapters: [ChapterItem],
        rootDir: URL
    ) -> Bool {
        let pattern = "(?:-webkit-|-epub-)?writing-mode\\s*:\\s*vertical-rl"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        func containsVerticalRL(_ text: String) -> Bool {
            let range = NSRange(location: 0, length: (text as NSString).length)
            return regex.firstMatch(in: text, range: range) != nil
        }

        for item in manifest.values {
            let cleanHref = item.href.removingPercentEncoding ?? item.href
            if item.mediaType.lowercased() == "text/css" || cleanHref.lowercased().hasSuffix(".css") {
                let cssURL = opfDir.appendingPathComponent(cleanHref)
                if let css = try? String(contentsOf: cssURL, encoding: .utf8), containsVerticalRL(css) {
                    return true
                }
            }
        }

        for chapter in chapters.prefix(5) {
            guard let href = chapter.href else { continue }
            let chapterURL = rootDir.appendingPathComponent(href)
            if let html = try? String(contentsOf: chapterURL, encoding: .utf8), containsVerticalRL(html) {
                return true
            }
        }
        return false
    }

    private func findFirstOPF(in rootDir: URL) -> String? {
        guard let enumerator = FileManager.default.enumerator(at: rootDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension.lowercased() == "opf" {
                return relativeSubpath(from: rootDir, to: fileURL)
            }
        }
        return nil
    }

    private func relativeSubpath(from base: URL, to target: URL) -> String {
        let baseComponents = base.standardizedFileURL.pathComponents
        let targetComponents = target.standardizedFileURL.pathComponents
        guard targetComponents.starts(with: baseComponents) else { return "" }
        return targetComponents.dropFirst(baseComponents.count).joined(separator: "/")
    }

    private func extractHTMLTitle(from html: String) -> String? {
        for tag in ["h1", "h2", "title"] {
            if let regex = try? NSRegularExpression(pattern: "<\(tag)[^>]*>(.*?)</\(tag)>", options: [.caseInsensitive, .dotMatchesLineSeparators]),
               let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) {
                let raw = (html as NSString).substring(with: match.range(at: 1))
                let clean = stripHTML(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    return String(clean.prefix(60))
                }
            }
        }
        return nil
    }

    private func stripHTML(_ html: String) -> String {
        let withoutScripts = html.replacingOccurrences(
            of: "<(script|style)[^>]*>[\\s\\S]*?</\\1>",
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
        let withoutTags = withoutScripts.replacingOccurrences(
            of: "<[^>]+>",
            with: " ",
            options: .regularExpression
        )
        return withoutTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - XML Helpers

private final class ContainerXMLParser: NSObject, XMLParserDelegate {
    private var rootPath: String?

    func parseRootfilePath(data: Data) -> String? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return rootPath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName.lowercased().hasSuffix("rootfile"),
           let fullPath = attributeDict["full-path"],
           rootPath == nil {
            rootPath = fullPath
        }
    }
}

private struct OPFManifestItem {
    let id: String
    let href: String
    let mediaType: String
    let properties: String?
}

private struct OPFParseResult {
    var title: String?
    var author: String?
    var coverMetaId: String?
    var pageProgressionDirection: EpubPageProgressionDirection = .default
    var manifest: [String: OPFManifestItem] = [:]
    var spineIdRefs: [String] = []
}

private final class OPFXMLParser: NSObject, XMLParserDelegate {
    private var result = OPFParseResult()
    private var currentElement = ""
    private var buffer = ""

    func parse(data: Data) -> OPFParseResult {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        currentElement = local
        buffer = ""

        switch local {
        case "meta":
            if attributeDict["name"]?.lowercased() == "cover",
               let content = attributeDict["content"] {
                result.coverMetaId = content
            }
        case "item":
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                result.manifest[id] = OPFManifestItem(
                    id: id,
                    href: href,
                    mediaType: attributeDict["media-type"] ?? "",
                    properties: attributeDict["properties"]
                )
            }
        case "spine":
            if let dir = attributeDict["page-progression-direction"]?.lowercased() {
                if dir == "rtl" {
                    result.pageProgressionDirection = .rtl
                } else if dir == "ltr" {
                    result.pageProgressionDirection = .ltr
                }
            }
        case "itemref":
            if let idref = attributeDict["idref"] {
                result.spineIdRefs.append(idref)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if local == "title" && result.title == nil && !trimmed.isEmpty {
            result.title = trimmed
        } else if local == "creator" && result.author == nil && !trimmed.isEmpty {
            result.author = trimmed
        }
        currentElement = ""
        buffer = ""
    }
}

private final class NCXXMLTitleParser: NSObject, XMLParserDelegate {
    private var titles: [String: String] = [:]
    private var inNavLabel = false
    private var inText = false
    private var currentLabel = ""
    private var baseDir = URL(fileURLWithPath: "/")
    private var opfDir = URL(fileURLWithPath: "/")

    func parse(data: Data, baseDir: URL, opfDir: URL) -> [String: String] {
        self.baseDir = baseDir
        self.opfDir = opfDir
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return titles
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "navlabel" {
            inNavLabel = true
            currentLabel = ""
        } else if local == "text" && inNavLabel {
            inText = true
        } else if local == "content", let src = attributeDict["src"] {
            let cleanSrc = (src.components(separatedBy: "#").first ?? src).removingPercentEncoding ?? src
            let label = currentLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty && titles[cleanSrc] == nil {
                titles[cleanSrc] = label
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { currentLabel += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "text" { inText = false }
        if local == "navlabel" { inNavLabel = false }
    }
}

private final class NavHTMLTitleParser {
    func parse(data: Data, baseDir: URL, opfDir: URL) -> [String: String] {
        guard let html = String(data: data, encoding: .utf8) else { return [:] }
        var map: [String: String] = [:]
        guard let regex = try? NSRegularExpression(
            pattern: "<a[^>]+href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return [:]
        }
        let nsHTML = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let href = nsHTML.substring(with: match.range(at: 1))
            let rawLabel = nsHTML.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanHref = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
            if !cleanHref.isEmpty && !rawLabel.isEmpty && map[cleanHref] == nil {
                map[cleanHref] = rawLabel
            }
        }
        return map
    }
}
