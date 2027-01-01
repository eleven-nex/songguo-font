//
//  AboutView.swift
//  松果字体（基于 lara-f2，AGPL-3.0）
//  第三页：关于
//

import SwiftUI

struct AboutView: View {
    @EnvironmentObject private var mgr: laramgr
    @State private var showLogs = false
    @State private var offsetStatus = RemoteProfileUpdater.shared.offsetCacheStatus()
    @State private var showDeleteOffsetCache = false
    @State private var offsetMessage: String?
    @ObservedObject private var config = AppConfigStore.shared

    private var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack { aboutBodyStage4 }
    }

    private var aboutBodyStage1: AnyView {
        AnyView(
            List {
                Section {
                    HStack(spacing: 14) {
                        Image("AppIconPreview")
                            .resizable()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppConfig.appName).font(.title3.bold())
                            Text(AppConfig.maker).foregroundColor(.primary.opacity(0.72))
                            Text("版本 \(versionText)").font(.footnote).foregroundColor(.primary.opacity(0.72))
                        }
                    }
                    .padding(.vertical, 4)
                    Label("公众号：松果应用坞", systemImage: "bubble.left.and.bubble.right")
                    Link(destination: URL(string: AppConfig.repoURL)!) {
                        Label("github.com/eleven-nex/songguo-font", systemImage: "link")
                    }
                }

                Section("使用说明") {
                    Label("先在「初始化」页一键初始化", systemImage: "1.circle")
                    Label("再到「字体库」选字体，点应用自动注销生效", systemImage: "2.circle")
                    Label("想换回原字体，点「恢复原字体」", systemImage: "3.circle")
                    Label("重启手机后字体自动恢复，不伤机", systemImage: "arrow.counterclockwise")
                }

                Section("注意事项") {
                    Text("支持 \(config.supportedIOS)，且需有对应机型的偏移配置；不支持的设备不会强行运行。")
                    Text("初始化是实验性功能，极少数情况可能崩溃重启，重启后恢复原样。")
                    Text("推荐用字体包（云端下载或本地导入 .zip），中文英文可自由搭配；原始字体文件是兼容模式。生僻字可能回退系统字体。")
                    Text("键盘跟英文一起换；表情符号及个别指定系统字体的界面可能换不到，属正常现象。")
                }
                .font(.subheadline)

                Section {
                    ForEach(config.supportedDevices, id: \.self) { device in
                        Label(device, systemImage: device.contains("iPad") ? "ipad" : "iphone")
                    }
                } header: {
                    Text("支持的机型")
                } footer: {
                    Text("实际以偏移配置覆盖为准：初始化页显示「支持」即可用；没有配置的机型/构建不会运行。")
                        .foregroundColor(.primary.opacity(0.72))
                }

                Section("开源致谢") {
                    Text("本 App 基于开源项目 lara 与 lara-f2 修改，仅保留字体更换功能。iOS 27 以下用 lara 的 DarkSword 链（漏洞作者 opa334），iOS 27 用 lara-f2 的链。")
                    Link(destination: URL(string: AppConfig.repoURL)!) {
                        Label("松果字体仓库", systemImage: "link")
                    }
                    Link(destination: URL(string: AppConfig.upstreamRepoURL)!) {
                        Label("lara-f2 原仓库", systemImage: "link")
                    }
                    Link(destination: URL(string: AppConfig.laraRepoURL)!) {
                        Label("lara 原仓库", systemImage: "link")
                    }
                    Text("遵循 GNU AGPL-3.0 协议，源码公开，LICENSE 见仓库根目录。偏移配置由上游签名，本 App 仅镜像托管并校验签名。")
                        .font(.subheadline)
                        .foregroundColor(.primary.opacity(0.72))
                }

                Section {
                    HStack {
                        Label("偏移缓存", systemImage: "externaldrive")
                        Spacer()
                        Text(offsetStatus.exists
                             ? (offsetStatus.valid ? "本地已有" : "有问题")
                             : "本地没有")
                            .foregroundColor(offsetStatus.exists && !offsetStatus.valid
                                             ? .orange
                                             : .primary.opacity(0.72))
                    }
                    Text(offsetStatus.detail)
                        .font(.footnote)
                        .foregroundColor(.primary.opacity(0.72))
                    Button(role: .destructive) {
                        showDeleteOffsetCache = true
                    } label: {
                        Label("删除偏移缓存", systemImage: "trash")
                    }
                    .disabled(!offsetStatus.exists)
                } header: {
                    Text("偏移缓存")
                } footer: {
                    Text("只删除偏移缓存，不影响已应用字体和已下载字体。删除后下次一键初始化重新拉云端偏移。")
                }

                Section {
                    Button {
                        showLogs = true
                    } label: {
                        Label("查看日志", systemImage: "terminal")
                    }
                }
                Section {
                    Color.clear.frame(height: 80)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        )
    }

    private var aboutBodyStage2: AnyView {
        AnyView(
            aboutBodyStage1
            .task { await config.fetch() }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
            .navigationTitle("关于")
            .onAppear {
                offsetStatus = RemoteProfileUpdater.shared.offsetCacheStatus()
            }
        )
    }

    private var aboutBodyStage3: AnyView {
        AnyView(
            aboutBodyStage2
            .confirmationDialog(
                "删除偏移缓存？",
                isPresented: $showDeleteOffsetCache,
                titleVisibility: .visible
            ) {
                Button("删除偏移缓存", role: .destructive) {
                    let ok = RemoteProfileUpdater.shared.deleteOffsetCache()
                    mgr.profileReady = false
                    offsetStatus = RemoteProfileUpdater.shared.offsetCacheStatus()
                    offsetMessage = ok
                        ? "偏移缓存已删除。下次一键初始化会重新拉云端偏移；已应用和已下载字体不受影响。"
                        : "偏移缓存删除失败，重启 App 后再试。"
                    mgr.logmsg("[offset] delete cache from About ok=\(ok)")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除偏移缓存，不影响已应用字体和已下载字体。删除后下次一键初始化重新拉云端偏移。")
            }
        )
    }

    private var aboutBodyStage4: AnyView {
        AnyView(
            aboutBodyStage3
            .alert("提示", isPresented: Binding(
                get: { offsetMessage != nil },
                set: { if !$0 { offsetMessage = nil } }
            )) {
                Button("好", role: .cancel) { offsetMessage = nil }
            } message: {
                Text(offsetMessage ?? "")
            }
            .sheet(isPresented: $showLogs) {
                LogsView(logger: globallogger)
            }
        )
    }

}
