import SwiftUI

struct AnnotationEditorSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AnnotationItem
    let onSaved: ((AnnotationItem) -> Void)?
    let onDeleted: ((UUID) -> Void)?

    init(
        annotation: AnnotationItem,
        onSaved: ((AnnotationItem) -> Void)? = nil,
        onDeleted: ((UUID) -> Void)? = nil
    ) {
        _draft = State(initialValue: annotation)
        self.onSaved = onSaved
        self.onDeleted = onDeleted
    }

    private var isExisting: Bool {
        store.annotations.contains(where: { $0.id == draft.id })
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.kind.isComicClip,
                   let img = store.clippedPanelImage(for: draft.clippedImageName) {
                    Section(draft.locationSummary) {
                        HStack {
                            Spacer()
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                }

                if !draft.quoteText.isEmpty {
                    Section("摘录内容") {
                        Text(draft.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(draft.color.swiftUIColor)
                                    .frame(width: 3)
                            }
                    }
                }

                if draft.kind.isNovelExcerpt {
                    Section("颜色分类") {
                        HStack(spacing: 12) {
                            ForEach(HighlightColor.allCases) { color in
                                let selected = draft.color == color
                                Button {
                                    draft.color = color
                                } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            Circle()
                                                .fill(color.swiftUIColor)
                                                .frame(width: 28, height: 28)
                                            if selected {
                                                Circle()
                                                    .stroke(.primary, lineWidth: 2.5)
                                                    .frame(width: 34, height: 34)
                                            }
                                        }
                                        Text(color.title)
                                            .font(.caption.weight(selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? .primary : .secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("短评 / 想法") {
                    TextEditor(text: $draft.note)
                        .frame(minHeight: 110)
                }

                if isExisting {
                    Section {
                        Button("删除这条笔记", role: .destructive) {
                            store.deleteAnnotation(draft.id)
                            onDeleted?(draft.id)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(draft.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.upsertAnnotation(draft)
                        onSaved?(draft)
                        dismiss()
                    }
                }
            }
        }
    }
}
