import SwiftUI

struct StorageManagementView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var breakdown = StorageUsageBreakdown()
    @State private var isLoadingStats = true
    @State private var batchMode: ComicCompressionMode = .heic
    @State private var didInitializeMode = false

    @State private var alertTitle = ""
    @State private var alertMessage: String?

    private var comicBooks: [BookItem] {
        store.books.filter { $0.format.isComicArchive }
    }

    private var overallProgress: Double {
        guard store.compressionTotalCount > 0 else { return 0 }
        return min(1.0, Double(store.compressionCompletedCount) / Double(store.compressionTotalCount))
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
                        title: "小说",
                        color: .blue,
                        bytes: breakdown.novelBytes
                    )
                    categoryRow(
                        title: "漫画",
                        color: .orange,
                        bytes: breakdown.comicBytes
                    )
                    categoryRow(
                        title: "PDF",
                        color: .purple,
                        bytes: breakdown.pdfBytes
                    )
                    categoryRow(
                        title: "缓存",
                        color: .gray,
                        bytes: breakdown.cacheBytes
                    )
                } header: {
                    Text("空间分布")
                }

                // 2. 漫画压缩
                Section {
                    Picker("压缩格式", selection: $batchMode) {
                        Text("HEIC").tag(ComicCompressionMode.heic)
                        Text("JPG").tag(ComicCompressionMode.jpeg)
                    }
                    .disabled(store.isCompressingComics)

                    if store.isCompressingComics {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(store.currentCompressingBookTitle.map { "正在压缩：\($0)" } ?? "正在后台压缩")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(store.compressionCompletedCount) / \(store.compressionTotalCount) 本")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            ProgressView(value: overallProgress)
                                .tint(.accentColor)

                            HStack {
                                Text("后台运行，可随时关闭页面")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("已释放 \(ComicCompressionService.formatMB(store.compressionSavedBytes))")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.green)
                            }

                            Button(role: .destructive) {
                                store.cancelBackgroundCompression()
                            } label: {
                                Label("取消压缩", systemImage: "xmark.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .liquidGlassButton(prominent: false)
                            .tint(.red)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            store.enqueueComicCompression(bookIDs: comicBooks.map(\.id), mode: batchMode)
                        } label: {
                            HStack {
                                Label("批量压缩", systemImage: "rectangle.compress.vertical")
                                Spacer()
                                Text("\(comicBooks.count) 本")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(comicBooks.isEmpty)
                    }
                } header: {
                    Text("漫画压缩")
                } footer: {
                    Text("后台运行，可随时关闭页面")
                }

                // 3. 缓存
                Section {
                    Button(role: .destructive) {
                        store.clearCache()
                        Task {
                            await refreshBreakdown()
                            alertTitle = "缓存已清理"
                            alertMessage = "不影响书籍与笔记。"
                        }
                    } label: {
                        let destructiveColor: Color = store.isCompressingComics ? .red.opacity(0.4) : .red
                        HStack {
                            Label {
                                Text("清理缓存")
                                    .foregroundStyle(destructiveColor)
                            } icon: {
                                Image(systemName: "trash")
                                    .foregroundStyle(destructiveColor)
                            }
                            Spacer()
                            Text(formattedBytes(breakdown.cacheBytes))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(store.isCompressingComics)
                } header: {
                    Text("缓存")
                } footer: {
                    Text("不影响书籍与笔记")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("存储空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    GlassCloseButton(size: 44, inToolbar: true) {
                        dismiss()
                    }
                }
            }
            .task {
                if !didInitializeMode {
                    didInitializeMode = true
                    batchMode = (store.preferences.comicCompressionMode == .jpeg) ? .jpeg : .heic
                }
                await refreshBreakdown()
            }
            .onChange(of: store.isCompressingComics) { oldVal, newVal in
                if oldVal && !newVal {
                    Task { await refreshBreakdown() }
                }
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
            let activeSegments = segments.filter { $0.bytes > 0 }
            let spacing: CGFloat = 1.5
            let widths = normalizedSegmentWidths(
                bytes: activeSegments.map(\.bytes),
                totalBytes: total,
                containerWidth: geo.size.width,
                spacing: spacing
            )

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.16))

                if breakdown.totalBytes > 0 && !activeSegments.isEmpty {
                    HStack(spacing: spacing) {
                        ForEach(Array(activeSegments.enumerated()), id: \.offset) { index, seg in
                            Rectangle()
                                .fill(seg.color)
                                .frame(width: widths[index])
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 12)
    }

    private func normalizedSegmentWidths(
        bytes: [Int64],
        totalBytes: Int64,
        containerWidth: CGFloat,
        spacing: CGFloat
    ) -> [CGFloat] {
        guard !bytes.isEmpty, containerWidth > 0, totalBytes > 0 else { return [] }
        let totalSpacing = spacing * CGFloat(max(0, bytes.count - 1))
        let usableWidth = max(0, containerWidth - totalSpacing)
        let effectiveMin = min(4.0, usableWidth / CGFloat(bytes.count))

        var widths = bytes.map { itemBytes in
            max(effectiveMin, usableWidth * CGFloat(itemBytes) / CGFloat(totalBytes))
        }
        let excess = widths.reduce(0, +) - usableWidth
        if excess > 0.01 {
            let flexibleSurplus = widths.reduce(0) { $0 + max(0, $1 - effectiveMin) }
            if flexibleSurplus > 0 {
                let scale = max(0, (flexibleSurplus - excess) / flexibleSurplus)
                widths = widths.map { width in
                    width > effectiveMin ? effectiveMin + (width - effectiveMin) * scale : width
                }
            }
        }
        return widths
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
}
