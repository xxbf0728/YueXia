import SwiftUI
import PhotosUI

struct BookMetadataEditorSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: BookItem
    @State private var originalTitleText: String
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showingResetAlert = false
    private let initialTitle: String
    private let shouldShowOriginalTitle: Bool

    init(book: BookItem) {
        _draft = State(initialValue: book)
        self.initialTitle = book.title
        let existingOriginal = book.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _originalTitleText = State(initialValue: book.originalTitle ?? "")
        self.shouldShowOriginalTitle = book.isComicExperience || !existingOriginal.isEmpty
    }

    private var unitLabel: String {
        draft.isComicExperience ? "总页数" : "总章节"
    }

    private var formattedTotalUnits: String {
        guard draft.totalUnits > 0 else { return "未统计" }
        return draft.isComicExperience
            ? "\(draft.totalUnits) 页"
            : "\(draft.totalUnits) 章"
    }

    private var canResetProgress: Bool {
        draft.progress > 0
            || draft.currentChapterIndex > 0
            || draft.currentCharOffset > 0
            || draft.currentPageIndex > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("封面与书目") {
                    HStack(spacing: 16) {
                        BookCoverCardView(book: draft, showProgress: false)
                            .frame(width: 72)

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Label("更换封面", systemImage: "photo.on.rectangle")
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

                    LabeledContent("书名") {
                        TextField("输入书名", text: $draft.title)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("作者") {
                        TextField("输入作者", text: $draft.author)
                            .multilineTextAlignment(.trailing)
                    }
                    if shouldShowOriginalTitle {
                        LabeledContent("原名") {
                            TextField("输入原名", text: $originalTitleText)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }

                Section("基本信息") {
                    LabeledContent("格式", value: draft.formatDisplayBadge)
                    LabeledContent("文件大小", value: draft.formattedFileSize)
                    LabeledContent(unitLabel, value: formattedTotalUnits)
                    LabeledContent("阅读进度", value: draft.formattedProgress)
                    LabeledContent("导入时间", value: draft.addedAt.formatted(date: .abbreviated, time: .shortened))
                }

                Section("阅读操作") {
                    Button("重置阅读进度", role: .destructive) {
                        showingResetAlert = true
                    }
                    .disabled(!canResetProgress)
                }
            }
            .navigationTitle("书目信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    GlassCloseButton(inToolbar: true) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    GlassSaveButton(inToolbar: true) {
                        let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.title = trimmedTitle.isEmpty ? initialTitle : trimmedTitle
                        draft.author = draft.author.trimmingCharacters(in: .whitespacesAndNewlines)
                        if shouldShowOriginalTitle {
                            let trimmedOriginal = originalTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
                            draft.originalTitle = trimmedOriginal.isEmpty ? nil : trimmedOriginal
                        }
                        store.updateBook(draft)
                        dismiss()
                    }
                }
            }
            .alert("重置阅读进度", isPresented: $showingResetAlert) {
                Button("取消", role: .cancel) {}
                Button("重置", role: .destructive) {
                    draft.progress = 0
                    draft.currentChapterIndex = 0
                    draft.currentCharOffset = 0
                    draft.currentPageIndex = 0
                    draft.novelAnchor = nil
                    draft.comicAnchor = nil
                    store.updateProgress(
                        bookId: draft.id,
                        progress: 0,
                        chapterIndex: 0,
                        charOffset: 0,
                        pageIndex: 0
                    )
                }
            } message: {
                Text("将清空本书当前的阅读章节与页码进度，此操作不可撤销。")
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
