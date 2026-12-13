import SwiftUI

struct StorageManagementView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var breakdown = StorageUsageBreakdown()
    @State private var isLoadingStats = true
    @State private var batchMode: ComicCompressionMode = .heic
    @State private var didInitializeMode = false

    @State private var isBatchOptimizing = false
    @State private var batchTask: Task<Void, Never>?
    @State private var completedBooks = 0
    @State private var totalBooks = 0
    @State private var currentBookTitle = ""
    @State private var currentBookProcessedPages = 0
    @State private var currentBookTotalPages = 0
    @State private var batchSavedBytes: Int64 = 0

    @State private var alertTitle = ""
    @State private var alertMessage: String?

    private var comicBooks: [BookItem] {
        store.books.filter { $0.format.isComicArchive }
    }

    private var overallProgress: Double {
        guard totalBooks > 0 else { return 0 }
        let pageFraction: Double
        if currentBookTotalPages > 0 {
            pageFraction = Double(currentBookProcessedPages) / Double(currentBookTotalPages)
        } else {
            pageFraction = 0
        }
        return min(1.0, (Double(completedBooks) + pageFraction) / Double(totalBooks))
    }

    var body: some View {
        NavigationStack {
            List {
                // 1. 存储空间分布
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("总占用")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(formattedBytes(breakdown.totalBytes))
                                .font(.title3.weight(.semibold).monospacedDigit())
                        }

                        storageBar
                    }
                    .padding(.vertical, 4)

                    categoryRow(
                        title: "小说（Documents/小说）",
                        color: .blue,
                        bytes: breakdown.novelBytes
                    )
                    categoryRow(
                        title: "漫画（Documents/漫画）",
                        color: .orange,
                        bytes: breakdown.comicBytes
                    )
                    categoryRow(
                        title: "PDF（Documents/PDF）",
                        color: .purple,
                        bytes: breakdown.pdfBytes
                    )
                    categoryRow(
                        title: "缓存",
                        color: .gray,
                        bytes: breakdown.cacheBytes
                    )
                } header: {
                    Text("存储空间分布")
                }

                // 2. 批量优化已有漫画
                Section {
                    Picker("压缩目标格式", selection: $batchMode) {
                        ForEach([ComicCompressionMode.heic, .jpeg]) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(isBatchOptimizing)

                    if isBatchOptimizing {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("正在优化：\(currentBookTitle)")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(completedBooks) / \(totalBooks) 本")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            ProgressView(value: overallProgress)
                                .tint(.accentColor)

                            HStack {
                                if currentBookTotalPages > 0 {
                                    Text("当前第 \(currentBookProcessedPages) / \(currentBookTotalPages) 页")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("已释放 \(ComicCompressionService.formatMB(batchSavedBytes))")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.green)
                            }

                            Button(role: .destructive) {
                                batchTask?.cancel()
                            } label: {
                                Label("取消优化", systemImage: "xmark.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .liquidGlassButton(prominent: false)
                            .tint(.red)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            startBatchOptimization()
                        } label: {
                            HStack {
                                Label("批量优化已有漫画", systemImage: "rectangle.compress.vertical")
                                Spacer()
                                Text("共 \(comicBooks.count) 本")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(comicBooks.isEmpty)
                    }
                } header: {
                    Text("漫画智能压缩")
                } footer: {
                    Text("自动跳过 GIF 与已压缩小图，长边超过 2400px 等比缩放；若重编码后体积反而变大将自动放弃并保留原图，且通过临时文件校验后原子替换。")
                }

                // 3. 清理缓存
                Section {
                    Button(role: .destructive) {
                        store.clearCache()
                        Task {
                            await refreshBreakdown()
                            alertTitle = "缓存已清理"
                            alertMessage = "已清理临时缓存，原书、书签笔记与 database.json 均未受影响。"
                        }
                    } label: {
                        HStack {
                            Label("清理缓存", systemImage: "trash")
                            Spacer()
                            Text(formattedBytes(breakdown.cacheBytes))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(isBatchOptimizing)
                } header: {
                    Text("缓存管理")
                } footer: {
                    Text("仅清理临时缓存文件，绝不动原书、封面、书签与 database.json。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("存储空间管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    GlassCloseButton(size: 44, inToolbar: true) {
                        batchTask?.cancel()
                        dismiss()
                    }
                }
            }
            .interactiveDismissDisabled(isBatchOptimizing)
            .task {
                if !didInitializeMode {
                    didInitializeMode = true
                    batchMode = (store.preferences.comicCompressionMode == .jpeg) ? .jpeg : .heic
                }
                await refreshBreakdown()
            }
            .onDisappear {
                batchTask?.cancel()
            }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var storageBar: some View {
        GeometryReader { geo in
            let total = max(1, breakdown.totalBytes)
            let segments: [(bytes: Int64, color: Color)] = [
                (breakdown.novelBytes, .blue),
                (breakdown.comicBytes, .orange),
                (breakdown.pdfBytes, .purple),
                (breakdown.cacheBytes, .gray.opacity(0.65))
            ]

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.16))

                if breakdown.totalBytes > 0 {
                    HStack(spacing: 1.5) {
                        ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                            if seg.bytes > 0 {
                                let width = max(4, geo.size.width * CGFloat(seg.bytes) / CGFloat(total))
                                Rectangle()
                                    .fill(seg.color)
                                    .frame(width: width)
                            }
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 12)
    }

    private func categoryRow(title: String, color: Color, bytes: Int64) -> some View {
        LabeledContent {
            if isLoadingStats && bytes == 0 {
                Text("计算中...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(formattedBytes(bytes))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(color)
                    .frame(width: 9, height: 9)
                Text(title)
            }
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func refreshBreakdown() async {
        let stats = await store.calculateStorageBreakdown()
        breakdown = stats
        isLoadingStats = false
    }

    private func startBatchOptimization() {
        let targets = comicBooks
        guard !targets.isEmpty, !isBatchOptimizing else { return }

        isBatchOptimizing = true
        completedBooks = 0
        totalBooks = targets.count
        currentBookTitle = targets.first?.title ?? ""
        currentBookProcessedPages = 0
        currentBookTotalPages = 0
        batchSavedBytes = 0

        let chosenMode = batchMode
        batchTask = Task {
            var wasCancelled = false

            for book in targets {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }

                currentBookTitle = book.title
                currentBookProcessedPages = 0
                currentBookTotalPages = book.totalUnits

                do {
                    let result = try await store.compressComicBook(book, mode: chosenMode) { done, total in
                        Task { @MainActor in
                            currentBookProcessedPages = done
                            currentBookTotalPages = total
                        }
                    }
                    batchSavedBytes += result.savedBytes
                    completedBooks += 1
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    completedBooks += 1
                }
            }

            isBatchOptimizing = false
            batchTask = nil
            await refreshBreakdown()

            if wasCancelled {
                alertTitle = "已取消优化"
                if batchSavedBytes > 0 {
                    alertMessage = "已完成部分漫画优化，已释放 \(ComicCompressionService.formatMB(batchSavedBytes))。"
                } else {
                    alertMessage = "已停止批量优化，未完成的文件已保留原样。"
                }
            } else {
                alertTitle = "批量优化完成"
                if batchSavedBytes > 0 {
                    alertMessage = "已释放 \(ComicCompressionService.formatMB(batchSavedBytes))。"
                } else {
                    alertMessage = "全部漫画已是较优体积，无需压缩。"
                }
            }
        }
    }
}
