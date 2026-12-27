import Foundation
import UIKit

extension LibraryStore {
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

    // MARK: - Annotations

    func upsertAnnotation(_ item: AnnotationItem) {
        var copy = item
        copy.updatedAt = Date()
        if let idx = annotations.firstIndex(where: { $0.id == copy.id }) {
            annotations[idx] = copy
        } else {
            annotations.insert(copy, at: 0)
        }
        saveDatabase()
    }

    func deleteAnnotation(_ id: UUID) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        let existing = annotations.remove(at: index)
        guard commitDatabase() else {
            annotations.insert(existing, at: index)
            return
        }
        if let fileName = existing.clippedImageName {
            clippedPanelImageCache.removeObject(forKey: fileName as NSString)
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
        }
    }

    func annotations(for bookId: UUID) -> [AnnotationItem] {
        annotations.filter { $0.bookId == bookId }
    }
}