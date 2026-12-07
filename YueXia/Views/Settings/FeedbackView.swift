import SwiftUI
import UIKit

struct FeedbackView: View {
    @Environment(LibraryStore.self) private var store

    @State private var selectedCategory: FeedbackCategory = .novel
    @State private var draftText = ""
    @State private var copiedBanner = false

    var body: some View {
        List {
            Section {
                Picker("分类", selection: $selectedCategory) {
                    ForEach(FeedbackCategory.allCases) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))

                HStack(spacing: 10) {
                    TextField("记录使用中发现的问题或改进想法...", text: $draftText, axis: .vertical)
                        .lineLimit(1...4)

                    Button("记录") {
                        store.addFeedback(category: selectedCategory, content: draftText)
                        draftText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("新增意见")
            } footer: {
                Text("所有记录保存在本地，收集好后点右上角「复制全部」即可直接发送给 AI 调整。")
            }

            Section {
                if store.feedbackItems.isEmpty {
                    Text("暂无记录，遇到任何顺手或不顺手的地方随时记一条。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.feedbackItems) { item in
                        Button {
                            store.toggleFeedbackResolved(item.id)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.isResolved ? "checkmark.circle" : "circle")
                                    .foregroundStyle(item.isResolved ? Color.accentColor : .secondary)
                                    .font(.system(size: 18))
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(item.category.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                        Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(item.content)
                                        .font(.subheadline)
                                        .foregroundStyle(item.isResolved ? .secondary : .primary)
                                        .strikethrough(item.isResolved)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteFeedback(item.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text("已记录 (\(store.feedbackItems.count))")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("意见反馈")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.feedbackItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = store.exportPendingFeedbackText()
                        withAnimation { copiedBanner = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            withAnimation { copiedBanner = false }
                        }
                    } label: {
                        Text(copiedBanner ? "已复制" : "复制全部")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
    }
}
