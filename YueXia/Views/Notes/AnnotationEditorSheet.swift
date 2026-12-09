import SwiftUI
import UIKit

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

                if !draft.quoteText.isEmpty || draft.kind.isNovelExcerpt {
                    Section {
                        if !draft.quoteText.isEmpty {
                            Text(draft.quoteText)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(4)
                                .padding(.leading, 8)
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(draft.color.swiftUIColor)
                                        .frame(width: 3)
                                }
                        }

                        if draft.kind.isNovelExcerpt {
                            HStack(spacing: 12) {
                                Text("颜色")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)

                                Spacer()

                                HStack(spacing: 14) {
                                    ForEach(HighlightColor.allCases) { color in
                                        let selected = draft.color == color
                                        Button {
                                            draft.color = color
                                            if store.preferences.enableHapticFeedback {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            }
                                        } label: {
                                            ZStack {
                                                Circle()
                                                    .fill(color.swiftUIColor)
                                                    .frame(width: 21, height: 21)
                                                if selected {
                                                    Circle()
                                                        .stroke(Color.primary, lineWidth: 2)
                                                        .frame(width: 27, height: 27)
                                                }
                                            }
                                            .frame(width: 28, height: 28)
                                            .contentShape(Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(color.title)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("笔记") {
                    TextEditor(text: $draft.note)
                        .frame(minHeight: 150)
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
                        draft.note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.upsertAnnotation(draft)
                        onSaved?(draft)
                        dismiss()
                    }
                }
            }
        }
    }
}
