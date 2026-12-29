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

    func cachedClippedPanelImage(for fileName: String?, maxDimension: CGFloat = 480) -> UIImage? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let thumbKey = "\(fileName)#\(Int(maxDimension.rounded()))" as NSString
        if let cached = clippedPanelImageCache.object(forKey: thumbKey) {
            return cached
        }
        return clippedPanelImageCache.object(forKey: fileName as NSString)
    }

    func loadClippedPanelImage(for fileName: String?, maxDimension: CGFloat = 480) async -> UIImage? {
        guard let fileName, !fileName.isEmpty else { return nil }
        if let cached = cachedClippedPanelImage(for: fileName, maxDimension: maxDimension) {
            return cached
        }
        let docsDir = documentsDirectory
        let clipsDir = clippedPanelsDirectory
        let decodeTask = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            let fm = FileManager()
            let resolvedURL: URL?
            if fileName.contains("/") {
                let components = fileName.split(separator: "/").map(String.init)
                let url = components.reduce(docsDir) { partial, component in
                    partial.appendingPathComponent(component)
                }
                resolvedURL = fm.fileExists(atPath: url.path) ? url : nil
            } else {
                let url = clipsDir.appendingPathComponent(fileName)
                resolvedURL = fm.fileExists(atPath: url.path) ? url : nil
            }
            guard !Task.isCancelled, let url = resolvedURL else { return nil }
            return ComicImageEngine.downsample(url: url, maxDimension: maxDimension)
        }
        let decoded = await withTaskCancellationHandler {
            await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
        guard let decoded else { return nil }
        let cost: Int
        if let cg = decoded.cgImage {
            cost = cg.bytesPerRow * cg.height
        } else {
            cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        }
        let thumbKey = "\(fileName)#\(Int(maxDimension.rounded()))" as NSString
        clippedPanelImageCache.setObject(decoded, forKey: thumbKey, cost: max(1, cost))
        return Task.isCancelled ? nil : decoded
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

    func saveClippedPanelImageAsync(
        _ image: UIImage,
        annotationId: UUID = UUID(),
        bookTitle: String? = nil,
        pageIndex: Int? = nil
    ) async -> String? {
        let clipsDir = clippedPanelsDirectory
        let rawTitle = bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desiredFileName: String
        if !rawTitle.isEmpty, let pageIndex {
            desiredFileName = "\(rawTitle)_P\(pageIndex + 1).jpg"
        } else if !rawTitle.isEmpty {
            desiredFileName = "\(rawTitle)_\(annotationId.uuidString.prefix(8)).jpg"
        } else {
            desiredFileName = "\(annotationId.uuidString).jpg"
        }

        let encodedData = await Task.detached(priority: .utility) { () -> Data? in
            guard !Task.isCancelled else { return nil }
            return image.jpegData(compressionQuality: 0.90)
        }.value
        guard !Task.isCancelled, let encodedData else { return nil }

        try? fileManager.createDirectory(at: clipsDir, withIntermediateDirectories: true)
        let destURL = SafeFileNamer.uniqueDestinationURL(in: clipsDir, originalFileName: desiredFileName)
        let wrote = await Task.detached(priority: .utility) { () -> Bool in
            guard !Task.isCancelled else { return false }
            do {
                try encodedData.write(to: destURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }.value
        guard wrote else { return nil }
        return relativePathInDocuments(category: .comic, subcomponents: ["Bookmarks", "ClippedPanels", destURL.lastPathComponent])
    }

    @discardableResult
    func attachClippedImageIfStillExists(annotationId: UUID, fileName: String) -> Bool {
        guard !fileName.isEmpty else { return false }
        guard let idx = annotations.firstIndex(where: { $0.id == annotationId }) else {
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
            return false
        }
        if let existing = annotations[idx].clippedImageName,
           !existing.isEmpty,
           clippedPanelURL(for: existing) != nil {
            if existing != fileName, let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
            return false
        }
        annotations[idx].clippedImageName = fileName
        saveDatabase()
        return true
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