//
//  LogsView.swift
//  lara
//
//  日志持久化在 Documents/lara.log：注销桌面、重启 App 后仍可查看。
//  本页默认显示最近一段（最后一次启动至今，至少最近 800 行）并自动
//  滚到底，底部大按钮一键复制最近日志，分享发完整文件。
//

import SwiftUI

struct LogsView: View {
    @ObservedObject var logger: Logger
    @State private var text = ""
    @State private var lineCount = 0
    @State private var showClearConfirm = false
    @State private var copiedMessage: String?

    private var logsURL: URL {
        logger.persistedLogURL
            ?? FileManager.default.urls(for: .documentDirectory,
                                        in: .userDomainMask)[0]
                .appendingPathComponent("lara.log")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(text.isEmpty ? "暂无日志" : text)
                            .font(.system(size: 12, design: .monospaced))
                            .lineSpacing(1)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .id("logBottom")
                    }
                    .onAppear {
                        reload()
                        proxy.scrollTo("logBottom", anchor: .bottom)
                    }
                    .onChange(of: text) { _ in
                        proxy.scrollTo("logBottom", anchor: .bottom)
                    }
                }
                Divider()
                HStack(spacing: 12) {
                    Button {
                        let recent = logger.recentLogText()
                        UIPasteboard.general.string = recent.text
                        copiedMessage = "已复制最近 \(recent.lines) 行日志，去粘贴发回就行。"
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } label: {
                        Label("复制最近日志", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    ShareLink(item: logsURL) {
                        Label("分享完整日志", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(12)
            }
            .navigationTitle("日志（最近 \(lineCount) 行）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    Button {
                        showClearConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .foregroundColor(.red)
                }
            }
            .alert("复制好了", isPresented: Binding(
                get: { copiedMessage != nil },
                set: { if !$0 { copiedMessage = nil } }
            )) {
                Button("好", role: .cancel) { copiedMessage = nil }
            } message: {
                Text(copiedMessage ?? "")
            }
            .confirmationDialog("清空全部日志？",
                                isPresented: $showClearConfirm,
                                titleVisibility: .visible) {
                Button("清空日志", role: .destructive) {
                    globallogger.clear()
                    text = ""
                    lineCount = 0
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("注销桌面后保留的历史日志也会一起删掉。")
            }
        }
    }

    private func reload() {
        let recent = logger.recentLogText()
        text = recent.text
        lineCount = recent.lines
    }
}
