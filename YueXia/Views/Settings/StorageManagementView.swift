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
                    .disabled(store.isCompressingComics)

                    if store.isCompressingComics {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(store.currentCompressingBookTitle.map { "正在优化：\($0)" } ?? "正在后台优化漫画")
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
                                Text("关闭本页后将在后台继续优化")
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
                                Label("取消优化", systemImage: "xmark.circle")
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
                    .disabled(store.isCompressingComics)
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
}
