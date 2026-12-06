import SwiftUI
import PhotosUI

struct BookMetadataEditorSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: BookItem
    @State private var newTagText = ""
    @State private var selectedPhotoItem: PhotosPickerItem?

    init(book: BookItem) {
        _draft = State(initialValue: book)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("封面与基本信息") {
                    HStack(spacing: 16) {
                        BookCoverCardView(book: draft, showProgress: false)
                            .frame(width: 72)

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Label("更换自定义封面", systemImage: "photo.on.rectangle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if draft.coverImageName != nil {
                                Button("清除封面", role: .destructive) {
                                    draft.coverImageName = nil
                                }
                                .font(.caption)
                            }
                        }
                    }

                    TextField("书名", text: $draft.title)
                    TextField("作者", text: $draft.author)
                }

                if draft.format == .pdf {
                    Section("PDF 默认打开方式") {
                        Picker("阅读模式", selection: $draft.pdfMode) {
                            ForEach(PDFRenderMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("所属系列合集") {
                    Picker("系列", selection: Binding(
                        get: { draft.seriesId },
                        set: { draft.seriesId = $0 }
                    )) {
                        Text("无（独立书目）").tag(UUID?.none)
                        ForEach(store.series) { item in
                            Text(item.title).tag(UUID?.some(item.id))
                        }
                    }
                }

                Section("书目标签") {
                    if !draft.tags.isEmpty {
                        FlowTagsRow(tags: draft.tags, activeTags: Set(draft.tags)) { tag in
                            draft.tags.removeAll { $0 == tag }
                        }
                    }

                    HStack {
                        TextField("添加新标签（点击添加）", text: $newTagText)
                        Button("添加") {
                            let clean = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty && !draft.tags.contains(clean) {
                                draft.tags.append(clean)
                                store.registerTagIfNeeded(clean)
                            }
                            newTagText = ""
                        }
                    }

                    let available = store.tags.filter { !draft.tags.contains($0) }
                    if !available.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(available, id: \.self) { tag in
                                    Button("+ \(tag)") {
                                        draft.tags.append(tag)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Section("书籍备注 / 简介") {
                    TextEditor(text: $draft.note)
                        .frame(minHeight: 90)
                }

                Section("文件信息") {
                    LabeledContent("格式", value: draft.formatDisplayBadge)
                    LabeledContent("大小", value: draft.formattedFileSize)
                    LabeledContent("进度", value: draft.formattedProgress)
                }
            }
            .navigationTitle("编辑书目信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.updateBook(draft)
                        store.assignBook(draft.id, toSeries: draft.seriesId)
                        dismiss()
                    }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newValue in
                guard let newValue else { return }
                Task {
                    if let data = try? await newValue.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let name = store.saveCoverImage(image, for: draft.id) {
                        draft.coverImageName = name
                    }
                }
            }
        }
    }
}

struct FlowTagsRow: View {
    let tags: [String]
    let activeTags: Set<String>
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    let active = activeTags.contains(tag)
                    Button {
                        onTap(tag)
                    } label: {
                        HStack(spacing: 4) {
                            Text("#\(tag)")
                            if active {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(active ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .foregroundStyle(active ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
