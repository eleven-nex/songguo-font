//
//  LogsView.swift
//  lara
//
//  日志持久化在 Documents/lara.log：注销桌面、重启 App 后仍可查看。
//  本页读文件不读内存，复制/分享整份文件，清空需确认。
//

import SwiftUI

struct LogsView: View {
    @ObservedObject var logger: Logger
    @State private var text = ""
    @State private var showClearConfirm = false
    @State private var copied = false

    private var logsURL: URL {
        logger.persistedLogURL
            ?? FileManager.default.urls(for: .documentDirectory,
                                        in: .userDomainMask)[0]
                .appendingPathComponent("lara.log")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "暂无日志" : text)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .navigationTitle("日志")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    ShareLink(item: logsURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = logger.persistedLogText()
                        copied = true
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    Button {
                        showClearConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .foregroundColor(.red)
                }
            }
            .confirmationDialog("清空全部日志？",
                                isPresented: $showClearConfirm,
                                titleVisibility: .visible) {
                Button("清空日志", role: .destructive) {
                    globallogger.clear()
                    text = ""
                    copied = false
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("注销桌面后保留的历史日志也会一起删掉。")
            }
            .onAppear { reload() }
        }
    }

    private func reload() {
        text = logger.persistedLogText()
        copied = false
    }
}
