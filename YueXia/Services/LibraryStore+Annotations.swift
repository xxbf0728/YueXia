import Foundation
import UIKit

extension LibraryStore {
    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    // MARK: - Bookmarks & Notes JSON Sync

    func syncBookmarksNotesJSON(for categories: [BookStorageCategory] = BookStorageCategory.allCases) {
        let bookById = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let uniqueCategories = Array(Set(categories))

        for category in uniqueCategories {
            let dir = category.bookmarksURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

            let entries: [CategoryBookmarksExport.Entry] = annotations
                .compactMap { ann in
                    guard let book = bookById[ann.bookId],
                          BookStorageCategory.category(for: book.format) == category else {
                        return nil
                    }
                    return CategoryBookmarksExport.Entry(
                        bookTitle: book.title,
                        bookRelativePath: book.relativePath,
                        annotation: ann
                    )
                }
                .sorted { $0.annotation.updatedAt > $1.annotation.updatedAt }

            let payload = CategoryBookmarksExport(
                category: category.rawValue,
                updatedAt: Date(),
                count: entries.count,
                items: entries
            )
            let outURL = category.bookmarksNotesURL(in: documentsDirectory)
            if let data = try? encoder.encode(payload) {
                try? data.write(to: outURL, options: .atomic)
            }
        }
    }

    // MARK: - Clipped Panel Helpers

    func clippedPanelURL(for fileName: String?) -> URL? {
        guard let fileName, !fileName.isEmpty else { return nil }
        if fileName.contains("/") {
            let url = urlInDocuments(relativePath: fileName)
            return fileManager.fileExists(atPath: url.path) ? url : nil
        }
        let url = clippedPanelsDirectory.appendingPathComponent(fileName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func clippedPanelImage(for fileName: String?) -> UIImage? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let key = fileName as NSString
        if let cached = clippedPanelImageCache.object(forKey: key) {
            return cached
        }
        guard let url = clippedPanelURL(for: fileName),
              let image = UIImage(contentsOfFile: url.path) else {
            return nil
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        clippedPanelImageCache.setObject(image, forKey: key, cost: max(1, cost))
        return image
    }

    @discardableResult
    func saveClippedPanelImage(
        _ image: UIImage,
        annotationId: UUID = UUID(),
        bookTitle: String? = nil,
        pageIndex: Int? = nil
    ) -> String? {
        let clipsDir = clippedPanelsDirectory
        try? fileManager.createDirectory(at: clipsDir, withIntermediateDirectories: true)

        let rawTitle = bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desiredFileName: String
        if !rawTitle.isEmpty, let pageIndex {
            desiredFileName = "\(rawTitle)_P\(pageIndex + 1).jpg"
        } else if !rawTitle.isEmpty {
            desiredFileName = "\(rawTitle)_\(annotationId.uuidString.prefix(8)).jpg"
        } else {
            desiredFileName = "\(annotationId.uuidString).jpg"
        }

        let destURL = SafeFileNamer.uniqueDestinationURL(in: clipsDir, originalFileName: desiredFileName)
        guard let data = image.jpegData(compressionQuality: 0.90) else { return nil }
        do {
            try data.write(to: destURL, options: .atomic)
            return relativePathInDocuments(category: .comic, subcomponents: ["Bookmarks", "ClippedPanels", destURL.lastPathComponent])
        } catch {
            return nil
        }
    }

    // MARK: - Tags & Annotations

    func registerTagIfNeeded(_ tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !tags.contains(clean) {
            tags.append(clean)
        }
    }

    private func deduplicatedTags(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(list.count)
        for tag in list where seen.insert(tag).inserted {
            result.append(tag)
        }
        return result
    }

    func renameTag(from oldName: String, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, oldName != clean else { return }
        if let idx = tags.firstIndex(of: oldName) {
            tags[idx] = clean
            tags = deduplicatedTags(tags)
        }
        for i in books.indices {
            if let tIdx = books[i].tags.firstIndex(of: oldName) {
                books[i].tags[tIdx] = clean
                books[i].tags = deduplicatedTags(books[i].tags)
            }
        }
        for i in series.indices {
            if let tIdx = series[i].tags.firstIndex(of: oldName) {
                series[i].tags[tIdx] = clean
                series[i].tags = deduplicatedTags(series[i].tags)
            }
        }
        for i in annotations.indices {
            if let tIdx = annotations[i].tags.firstIndex(of: oldName) {
                annotations[i].tags[tIdx] = clean
                annotations[i].tags = deduplicatedTags(annotations[i].tags)
            }
        }
        saveDatabase()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
    }

    func deleteTag(_ tagName: String) {
        tags.removeAll { $0 == tagName }
        for i in books.indices { books[i].tags.removeAll { $0 == tagName } }
        for i in series.indices { series[i].tags.removeAll { $0 == tagName } }
        for i in annotations.indices { annotations[i].tags.removeAll { $0 == tagName } }
        saveDatabase()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
    }

    func upsertAnnotation(_ item: AnnotationItem) {
        var copy = item
        copy.updatedAt = Date()
        copy.tags.forEach { registerTagIfNeeded($0) }
        if let idx = annotations.firstIndex(where: { $0.id == copy.id }) {
            annotations[idx] = copy
        } else {
            annotations.insert(copy, at: 0)
        }
        saveDatabase()
        if let book = books.first(where: { $0.id == copy.bookId }) {
            syncBookmarksNotesJSON(for: [BookStorageCategory.category(for: book.format)])
        } else {
            syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        }
    }

    func deleteAnnotation(_ id: UUID) {
        let existing = annotations.first(where: { $0.id == id })
        let affectedCategory = existing.flatMap { item in
            books.first(where: { $0.id == item.bookId }).map { BookStorageCategory.category(for: $0.format) }
        }
        if let fileName = existing?.clippedImageName {
            clippedPanelImageCache.removeObject(forKey: fileName as NSString)
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
        }
        annotations.removeAll { $0.id == id }
        saveDatabase()
        if let affectedCategory {
            syncBookmarksNotesJSON(for: [affectedCategory])
        } else {
            syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        }
    }

    func annotations(for bookId: UUID) -> [AnnotationItem] {
        annotations.filter { $0.bookId == bookId }
    }

    // MARK: - Notes Markdown Export

    func markdownForBook(_ bookId: UUID, items overrideItems: [AnnotationItem]? = nil) -> String {
        let book = books.first(where: { $0.id == bookId })
        let bookTitle = book?.title ?? "未知书目"
        let list = overrideItems ?? annotations(for: bookId)
        let formatter = Self.exportDateFormatter

        var md = "# 《\(bookTitle)》阅读笔记\n\n"
        var meta: [String] = []
        if let author = book?.author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.append("作者：\(author)")
        }
        meta.append("共 \(list.count) 条")
        meta.append("导出于 \(formatter.string(from: Date()))")
        md += "> \(meta.joined(separator: " · "))\n\n"

        let comicClips = list.filter { $0.kind.isComicClip }
        let nonComicItems = list.filter { !$0.kind.isComicClip }

        if !nonComicItems.isEmpty {
            let groupedByChapter = Dictionary(grouping: nonComicItems, by: { $0.chapterIndex ?? Int.max })
            for chapterIdx in groupedByChapter.keys.sorted() {
                let chapterItems = (groupedByChapter[chapterIdx] ?? []).sorted {
                    let locA = $0.rangeLocation ?? $0.pageIndex ?? 0
                    let locB = $1.rangeLocation ?? $1.pageIndex ?? 0
                    if locA != locB { return locA < locB }
                    return $0.createdAt < $1.createdAt
                }
                let heading = chapterItems.first(where: { !($0.chapterTitle ?? "").isEmpty })?.chapterTitle
                    ?? (chapterIdx == Int.max ? "未分章位置" : "第 \(chapterIdx + 1) 章")
                md += "## \(heading)\n\n"

                for item in chapterItems {
                    let cleanQuote = item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if item.kind == .bookmark {
                        if cleanQuote.isEmpty {
                            md += "- **书签**（\(item.locationSummary)）\n"
                        } else {
                            md += "- **书签**：\(cleanQuote)\n"
                        }
                        if !cleanNote.isEmpty {
                            md += "  - 短评：\(cleanNote)\n"
                        }
                        md += "\n"
                    } else {
                        if !cleanQuote.isEmpty {
                            md += "> \(cleanQuote.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
                        }
                        if !cleanNote.isEmpty {
                            md += "- **\(item.color.title)** · \(cleanNote)\n\n"
                        } else {
                            md += "- **\(item.color.title)**\n\n"
                        }
                    }
                }
            }
        }

        if !comicClips.isEmpty {
            if !nonComicItems.isEmpty {
                md += "## 漫画截格收藏\n\n"
            }
            let sortedClips = comicClips.sorted {
                let pA = $0.pageIndex ?? 0
                let pB = $1.pageIndex ?? 0
                if pA != pB { return pA < pB }
                return $0.createdAt < $1.createdAt
            }
            for item in sortedClips {
                let cleanNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                let pageLabel = item.locationSummary
                if cleanNote.isEmpty {
                    md += "- **\(item.kind.title)** · \(pageLabel)\n"
                } else {
                    md += "- **\(item.kind.title)** · \(pageLabel)：\(cleanNote)\n"
                }
            }
            md += "\n"
        }

        return md
    }

    func exportBookMarkdownFile(_ bookId: UUID, items overrideItems: [AnnotationItem]? = nil) -> URL? {
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let md = markdownForBook(bookId, items: overrideItems)
        let rawTitle = books.first(where: { $0.id == bookId })?.title ?? "YueXia-Notes"
        let safeTitle = rawTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = "\(safeTitle.isEmpty ? "YueXia-Notes" : safeTitle)-笔记.md"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
        do {
            try Data(md.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    func exportNotesMarkdown(filteredBy: [AnnotationItem]? = nil) -> URL? {
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let items = filteredBy ?? annotations
        let grouped = Dictionary(grouping: items, by: { $0.bookId })
        let formatter = Self.exportDateFormatter

        var md = "# 阅匣 (YueXia) 阅读笔记导出\n\n"
        md += "> 导出时间：\(formatter.string(from: Date())) · 共 \(items.count) 条笔记\n\n---\n\n"

        for (_, list) in grouped.sorted(by: { ($0.value.first?.updatedAt ?? .distantPast) > ($1.value.first?.updatedAt ?? .distantPast) }) {
            if let bookId = list.first?.bookId {
                md += markdownForBook(bookId, items: list)
                md += "---\n\n"
            }
        }

        let fileName = "YueXia-Notes-\(Int(Date().timeIntervalSince1970)).md"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
        try? Data(md.utf8).write(to: outURL, options: .atomic)
        return outURL
    }
}