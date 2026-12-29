import SwiftUI
import PhotosUI

struct BookMetadataEditorSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: BookItem
    @State private var originalTitleText: String
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingCoverImage: UIImage?
    @State private var didClearCover = false
    @State private var coverLoadTask: Task<Void, Never>?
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
                        Group {
                            if let pendingCoverImage {
                                Color.clear
                                    .aspectRatio(0.71, contentMode: .fit)
                                    .overlay {
                                        Image(uiImage: pendingCoverImage)
                                            .resizable()
                                            .scaledToFill()
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    )
                                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 4)
                            } else {
                                BookCoverCardView(book: draft, showProgress: false)
                            }
                        }
                        .frame(width: 72)

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Label("更换封面", systemImage: "photo.on.rectangle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if pendingCoverImage != nil || draft.coverImageName != nil {
                                Button("清除封面", role: .destructive) {
                                    coverLoadTask?.cancel()
                                    pendingCoverImage = nil
                                    selectedPhotoItem = nil
                                    draft.coverImageName = nil
                                    didClearCover = true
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
                        guard var liveBook = store.books.first(where: { $0.id == draft.id }) else {
                            dismiss()
                            return
                        }
                        let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        liveBook.title = trimmedTitle.isEmpty ? initialTitle : trimmedTitle
                        liveBook.author = draft.author.trimmingCharacters(in: .whitespacesAndNewlines)
                        if shouldShowOriginalTitle {
                            let trimmedOriginal = originalTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
                            liveBook.originalTitle = trimmedOriginal.isEmpty ? nil : trimmedOriginal
                        }
                        if let pendingCoverImage {
                            if let savedName = store.saveCoverImage(pendingCoverImage, for: liveBook.id) {
                                liveBook.coverImageName = savedName
                            }
                        } else if didClearCover {
                            liveBook.coverImageName = nil
                        }
                        store.updateBook(liveBook)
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
                        pageIndex: 0,
                        updateLastReadDate: false
                    )
                }
            } message: {
                Text("将清空本书当前的阅读章节与页码进度，此操作不可撤销。")
            }
            .onChange(of: selectedPhotoItem) { _, newValue in
                coverLoadTask?.cancel()
                guard let newValue else { return }
                coverLoadTask = Task {
                    guard let data = try? await newValue.loadTransferable(type: Data.self),
                          !Task.isCancelled else {
                        return
                    }
                    let downsampled = await Task.detached(priority: .userInitiated) {
                        ComicImageEngine.downsample(data: data, maxDimension: 700)
                    }.value
                    guard !Task.isCancelled, let downsampled else { return }
                    pendingCoverImage = downsampled
                    didClearCover = false
                }
            }
            .onDisappear {
                coverLoadTask?.cancel()
            }
        }
    }
}
