import SwiftUI
import UIKit

struct WiFiTransferView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var server = WiFiTransferServer()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(server.isRunning ? Color.green.opacity(0.16) : Color.secondary.opacity(0.15))
                                .frame(width: 72, height: 72)
                            Image(systemName: server.isRunning ? "wifi" : "wifi.slash")
                                .font(.system(size: 30))
                                .foregroundStyle(server.isRunning ? .green : .secondary)
                        }

                        Text(server.isRunning ? "传书服务已开启" : "传书服务已停止")
                            .font(.headline)

                        if server.isRunning {
                            VStack(spacing: 6) {
                                Text("在电脑浏览器打开以下地址：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Text(server.serverURLString)
                                    .font(.system(.title3, design: .monospaced).weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                                    .textSelection(.enabled)

                                Button {
                                    UIPasteboard.general.string = server.serverURLString
                                    copied = true
                                } label: {
                                    Label(copied ? "已复制地址" : "复制地址", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if let err = server.errorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Button {
                            if server.isRunning {
                                server.stop()
                            } else {
                                server.start(store: store)
                            }
                        } label: {
                            Text(server.isRunning ? "停止服务" : "启动 Wi-Fi 传书")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(server.isRunning ? .red : .accentColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Section("使用说明") {
                    Label("确保手机和电脑连接同一个 Wi-Fi 局域网", systemImage: "1.circle")
                    Label("保持本页面打开，手机会自动防息屏", systemImage: "2.circle")
                    Label("在电脑网页直接拖拽 TXT / CBZ / ZIP 即可自动入库", systemImage: "3.circle")
                }
                .font(.subheadline)

                if !server.receivedLogs.isEmpty {
                    let importedCount = server.receivedLogs.filter { $0.status == .imported || $0.status == .keptBoth }.count
                    let skippedCount = server.receivedLogs.filter { $0.status == .skipped }.count
                    let failedCount = server.receivedLogs.filter { $0.status == .failed }.count
                    Section("传输记录（新增 \(importedCount) · 跳过 \(skippedCount) · 失败 \(failedCount)）") {
                        ForEach(server.receivedLogs) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.fileName)
                                        .font(.subheadline.weight(.medium))
                                    if let series = item.seriesTitle {
                                        Text("归入系列：\(series)")
                                            .font(.caption2)
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(item.status.label)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(statusColor(for: item.status))
                                    Text(item.sizeText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Wi-Fi 传书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    GlassSaveButton(accessibilityLabel: "完成", inToolbar: true) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                server.start(store: store)
            }
            .onChange(of: server.isRunning) { _, running in
                UIApplication.shared.isIdleTimerDisabled = running
            }
            .onDisappear {
                server.stop()
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    private func statusColor(for status: WiFiTransferItemStatus) -> Color {
        switch status {
        case .imported: return .green
        case .keptBoth: return .blue
        case .skipped: return .orange
        case .failed: return .red
        }
    }
}
