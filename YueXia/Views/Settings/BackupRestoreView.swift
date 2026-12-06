import SwiftUI
import UniformTypeIdentifiers

struct BackupRestoreView: View {
    @Environment(LibraryStore.self) private var store

    @State private var shareURL: URL?
    @State private var showingRestorePicker = false
    @State private var alertMessage: String?

    var body: some View {
        List {
            Section("导出阅读笔记") {
                Button {
                    shareURL = store.exportNotesMarkdown()
                } label: {
                    Label("导出全部笔记为 Markdown (.md)", systemImage: "doc.richtext")
                }
            }

            Section {
                Button {
                    shareURL = store.exportFullBackupJSON()
                } label: {
                    Label("导出完整备份 (.json)", systemImage: "square.and.arrow.up")
                }

                Button {
                    showingRestorePicker = true
                } label: {
                    Label("从备份文件 (.json) 合并恢复", systemImage: "arrow.counterclockwise")
                }
            } header: {
                Text("书库元数据与标注备份")
            } footer: {
                Text("JSON 备份包含所有标签、阅读进度、文本高亮/批注与漫画打点/框选坐标。")
            }
        }
        .navigationTitle("备份与导出")
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { if !$0 { shareURL = nil } }
        )) {
            if let url = shareURL {
                ShareSheet(items: [url])
            }
        }
        .fileImporter(
            isPresented: $showingRestorePicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                let ok = store.restoreBackupJSON(from: first)
                alertMessage = ok ? "备份已成功合并恢复。" : "备份文件格式无效，无法恢复。"
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }
}
