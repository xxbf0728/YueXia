import SwiftUI
import UniformTypeIdentifiers

struct FontManagerView: View {
    @Environment(LibraryStore.self) private var store
    @State private var showingFontPicker = false

    var body: some View {
        List {
            Section {
                Button {
                    showingFontPicker = true
                } label: {
                    Label("导入 .ttf / .otf 字体文件", systemImage: "plus.circle.fill")
                }
            } footer: {
                Text("导入后可在小说阅读器的「字体」设置中直接选用。")
            }

            Section("已导入的自定义字体") {
                if store.customFonts.isEmpty {
                    Text("尚未导入自定义字体")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.customFonts) { font in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(font.displayName)
                                    .font(.custom(font.postScriptName, size: 17))
                                Text(font.fileName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.preferences.novelFontFamily == .custom &&
                                store.preferences.customFontFileName == font.fileName {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.preferences.novelFontFamily = .custom
                            store.preferences.customFontFileName = font.fileName
                            store.saveDatabase()
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                store.deleteCustomFont(font)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("自定义字体")
        .fileImporter(
            isPresented: $showingFontPicker,
            allowedContentTypes: [
                UTType(filenameExtension: "ttf") ?? .font,
                UTType(filenameExtension: "otf") ?? .font
            ],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    store.importCustomFont(from: url)
                }
            }
        }
    }
}
