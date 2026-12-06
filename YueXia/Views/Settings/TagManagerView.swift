import SwiftUI

struct TagManagerView: View {
    @Environment(LibraryStore.self) private var store

    @State private var newTag = ""
    @State private var renamingTag: String?
    @State private var renameInput = ""

    var body: some View {
        List {
            Section("新建标签") {
                HStack {
                    TextField("输入新标签名称", text: $newTag)
                    Button("添加") {
                        store.registerTagIfNeeded(newTag)
                        store.saveDatabase()
                        newTag = ""
                    }
                    .disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("全部标签（同时用于书目与标注）") {
                ForEach(store.tags, id: \.self) { tag in
                    let bookCount = store.books.filter { $0.tags.contains(tag) }.count
                    let noteCount = store.annotations.filter { $0.tags.contains(tag) }.count
                    HStack {
                        Text("#\(tag)")
                            .font(.body.weight(.medium))
                        Spacer()
                        Text("\(bookCount) 书 · \(noteCount) 标注")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.deleteTag(tag)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            renamingTag = tag
                            renameInput = tag
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .navigationTitle("标签管理")
        .alert("重命名标签", isPresented: Binding(
            get: { renamingTag != nil },
            set: { if !$0 { renamingTag = nil } }
        )) {
            TextField("新标签名", text: $renameInput)
            Button("确定") {
                if let old = renamingTag {
                    store.renameTag(from: old, to: renameInput)
                }
                renamingTag = nil
            }
            Button("取消", role: .cancel) { renamingTag = nil }
        }
    }
}
