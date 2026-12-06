import SwiftUI

struct AnnotationEditorSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AnnotationItem
    @State private var newTagInput = ""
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
                if !draft.quoteText.isEmpty {
                    Section("摘录内容") {
                        Text(draft.quoteText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("样式与标注颜色") {
                    if draft.kind == .textHighlight || draft.kind == .textUnderline {
                        Picker("样式", selection: $draft.kind) {
                            Text("背景高亮").tag(AnnotationKind.textHighlight)
                            Text("下划线").tag(AnnotationKind.textUnderline)
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 14) {
                        ForEach(HighlightColor.allCases) { color in
                            Button {
                                draft.color = color
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(color.swiftUIColor)
                                        .frame(width: 30, height: 30)
                                    if draft.color == color {
                                        Circle()
                                            .stroke(.primary, lineWidth: 2.5)
                                            .frame(width: 36, height: 36)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("注释 / 想法") {
                    TextEditor(text: $draft.note)
                        .frame(minHeight: 110)
                }

                Section("标签") {
                    if !draft.tags.isEmpty {
                        FlowTagsRow(tags: draft.tags, activeTags: Set(draft.tags)) { tag in
                            draft.tags.removeAll { $0 == tag }
                        }
                    }

                    HStack {
                        TextField("新标签名", text: $newTagInput)
                        Button("添加") {
                            let clean = newTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty && !draft.tags.contains(clean) {
                                draft.tags.append(clean)
                                store.registerTagIfNeeded(clean)
                            }
                            newTagInput = ""
                        }
                    }

                    let suggestions = store.tags.filter { !draft.tags.contains($0) }
                    if !suggestions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(suggestions, id: \.self) { tag in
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

                if isExisting {
                    Section {
                        Button("删除这条标注", role: .destructive) {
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
