//
//  InitView.swift
//  松果字体（基于 lara-f2，AGPL-3.0）
//  第一页：初始化
//

import SwiftUI
import UIKit

struct InitView: View {
    @EnvironmentObject private var mgr: laramgr
    @ObservedObject private var config = AppConfigStore.shared
    @State private var fetchingProfile = false
    @State private var starting = false
    @State private var humanError: String?
    @State private var offsetDetail: String?
    @State private var showBadCacheDialog = false
    @State private var badCacheDetail = ""
    @State private var usedLocalCache = false

    private var machine: String { String(cString: lara_profile_current_machine()) }
    private var build: String { String(cString: lara_profile_current_build()) }
    private var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    private var allReady: Bool { mgr.dsready && mgr.vfsready && mgr.sbxready }
    private var busy: Bool { starting || fetchingProfile || mgr.dsrunning || mgr.vfsrunning || mgr.sbxrunning }

    var body: some View {
        NavigationStack { initBodyStage3 }
    }

    private var initBodyStage1: AnyView {
        AnyView(
            List {
                Section {
                    LabeledContent { Text(machine) } label: { Label("机型", systemImage: "iphone") }
                    LabeledContent { Text(systemVersion) } label: { Label("系统", systemImage: "gearshape") }
                    LabeledContent { Text(build) } label: { Label("构建", systemImage: "hammer") }
                    HStack {
                        Text("是否支持")
                        Spacer()
                        if useOldChain() ? isSupportedSystem() : mgr.profileReady {
                            Label("支持", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        } else if fetchingProfile {
                            HStack(spacing: 6) { Text("检测中"); ProgressView() }
                                .foregroundColor(.primary.opacity(0.72))
                        } else {
                            Label("暂不支持", systemImage: "xmark.circle.fill")
                                .foregroundColor(.red)
                        }
                    }
                } header: {
                    Text("设备状态")
                } footer: {
                    Text("支持范围 \(config.supportedIOS)，且需有对应机型的偏移配置。")
                        .foregroundColor(.primary.opacity(0.72))
                }

                Section {
                    stepRow(index: 1, title: "获取偏移",
                            state: stepState(done: mgr.dsready, running: mgr.dsrunning || fetchingProfile,
                                             failed: mgr.dsattempted && mgr.dsfailed),
                            detail: mgr.dsrunning ? "\(Int(mgr.dsprogress * 100))%" : offsetDetail)
                    stepRow(index: 2, title: "初始化系统",
                            state: stepState(done: mgr.vfsready && mgr.sbxready, running: mgr.vfsrunning || mgr.sbxrunning,
                                             failed: (mgr.vfsattempted && mgr.vfsfailed) || (mgr.sbxattempted && mgr.sbxfailed)),
                            detail: nil)
                    stepRow(index: 3, title: "完成，去选字体",
                            state: allReady ? .done : .todo, detail: nil)
                } header: {
                    Text("初始化进度")
                }

                Section {
                    Button {
                        start()
                    } label: {
                        HStack {
                            Spacer()
                            if busy {
                                ProgressView().padding(.trailing, 6)
                                Text("初始化中，请勿锁屏…")
                            } else if allReady {
                                Image(systemName: "checkmark.circle.fill")
                                Text("已初始化完成")
                            } else {
                                Image(systemName: "bolt.fill")
                                Text((mgr.dsattempted && mgr.dsfailed)
                                     || (mgr.vfsattempted && mgr.vfsfailed)
                                     || (mgr.sbxattempted && mgr.sbxfailed)
                                     || humanError != nil
                                     ? "重试一键初始化" : "一键初始化")
                            }
                            Spacer()
                        }
                        .font(.headline)
                    }
                    .disabled(busy || allReady || isdebugged())

                    if !useOldChain() && !mgr.profileReady && !fetchingProfile {
                        Button {
                            let status = RemoteProfileUpdater.shared.offsetCacheStatus()
                            if status.exists, !status.valid {
                                badCacheDetail = status.detail
                                showBadCacheDialog = true
                            } else {
                                fetchProfile(deleteInvalidCacheFirst: false, thenStart: false)
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Label("重新检测支持情况", systemImage: "arrow.clockwise")
                                Spacer()
                            }
                        }
                    }
                    if mgr.dsrunning {
                        Button(role: .destructive) { mgr.cancelRun(); starting = false } label: {
                            HStack {
                                Spacer()
                                Label("取消", systemImage: "xmark.circle")
                                Spacer()
                            }
                        }
                    }
                } footer: {
                    if isdebugged() {
                        Text("检测到调试器连接，初始化不可用。")
                            .foregroundColor(.primary.opacity(0.72))
                    } else if let humanError {
                        Text(humanError).foregroundColor(.red)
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

    private var initBodyStage2: AnyView {
        AnyView(
            initBodyStage1
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
            .navigationTitle("初始化")
            .onAppear {
                refreshOffsetDetail()
            }
        )
    }

    private var initBodyStage3: AnyView {
        AnyView(
            initBodyStage2
            .alert("本地偏移缓存有问题", isPresented: $showBadCacheDialog) {
                Button("重新拉取云端偏移") {
                    fetchProfile(deleteInvalidCacheFirst: true, thenStart: true)
                }
                Button("取消", role: .cancel) {
                    starting = false
                    humanError = "已保留本地偏移缓存，没有删除。需要时可点重新检测，或到关于页删除偏移缓存。"
                }
            } message: {
                Text("\(badCacheDetail)\n重新拉取会先删除这份坏缓存，再从云端下载并继续初始化。")
            }
        )
    }


    private enum StepState { case todo, running, done, failed }

    private func stepState(done: Bool, running: Bool, failed: Bool) -> StepState {
        if done { return .done }
        if running { return .running }
        if failed { return .failed }
        return .todo
    }

    @ViewBuilder
    private func stepRow(index: Int, title: String, state: StepState, detail: String?) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(state == .done ? Color.green : (state == .failed ? Color.red : Color.secondary.opacity(0.25)))
                    .frame(width: 28, height: 28)
                if state == .running {
                    ProgressView().scaleEffect(0.7)
                } else if state == .done {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundColor(.white)
                } else if state == .failed {
                    Image(systemName: "xmark").font(.caption.bold()).foregroundColor(.white)
                } else {
                    Text("\(index)").font(.caption.bold()).foregroundColor(.primary.opacity(0.72))
                }
            }
            Text(title)
            Spacer()
            if let detail {
                Text(detail).foregroundColor(.primary.opacity(0.72)).monospacedDigit()
            }
        }
    }

    private func refreshOffsetDetail() {
        let status = RemoteProfileUpdater.shared.offsetCacheStatus()
        if useOldChain() {
            offsetDetail = status.exists ? "本地缓存" : "本机提取"
        } else if status.valid {
            offsetDetail = "本地缓存"
        } else if status.exists {
            offsetDetail = "缓存有问题"
        } else {
            offsetDetail = "云端拉取"
        }
        mgr.logmsg("[offset] status machine=\(machine) system=\(systemVersion) build=\(build) exists=\(status.exists) valid=\(status.valid) detail=\(status.detail) source=\(status.source ?? "none")")
    }

    private func fetchProfile(deleteInvalidCacheFirst: Bool, thenStart: Bool) {
        guard !fetchingProfile else { return }
        fetchingProfile = true
        offsetDetail = "云端拉取"
        mgr.logmsg("[offset] fetch cloud machine=\(machine) system=\(systemVersion) build=\(build) deleteInvalidCacheFirst=\(deleteInvalidCacheFirst)")
        RemoteProfileUpdater.shared.refreshProfile(
            deleteInvalidCacheFirst: deleteInvalidCacheFirst
        ) { ok, status in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
                refreshOffsetDetail()
                if mgr.profileReady {
                    humanError = nil
                    usedLocalCache = false
                    mgr.logmsg("[offset] cloud fetch ok status=\(status)")
                    if thenStart {
                        startAfterOffsetReady()
                    }
                } else {
                    starting = false
                    humanError = offsetErrorMessage(status: status)
                    mgr.logmsg("[offset] cloud fetch failed ok=\(ok) status=\(status) message=\(humanError ?? "")")
                }
            }
        }
    }

    private func offsetErrorMessage(status: String) -> String {
        let lower = status.lowercased()
        if lower.contains("not-found") || lower.contains("http-404") {
            return "云端暂无这台机型和系统构建的偏移（\(machine) / \(build)）。先确认系统版本在支持范围内，稍后再点重新检测。"
        }
        if lower.contains("reject") || lower.contains("verify") {
            return "云端偏移校验没通过，可能是偏移文件有问题。已保留本地状态，稍后重新拉取；详细原因已记日志。"
        }
        if lower.contains("timeout") || lower.contains("timed out")
            || lower.contains("network") || lower.contains("offline")
            || lower.contains("could not connect")
            || status.contains("断开") || status.contains("网络")
            || status.contains("互联网") || status.contains("连接") {
            return "拉云端偏移时网络异常，检查网络后点重新检测。详细原因已记日志。"
        }
        if lower.contains("cache-write") {
            return "云端偏移下载到了，但保存到本地失败。清出一些存储空间后重试。"
        }
        return "没拉到这台设备的偏移配置（\(machine) / \(build)，原因：\(status)）。换个网络或稍后再点重新检测。"
    }

    private func start() {
        humanError = nil
        starting = true
        offsets_init()
        if useOldChain() {
            mgr.profileReady = isSupportedSystem()
            guard mgr.profileReady else {
                starting = false
                humanError = "这个系统版本暂不支持。支持 \(config.supportedIOS)。"
                mgr.logmsg("[offset] old chain unsupported system=\(systemVersion) build=\(build)")
                return
            }
            let status = RemoteProfileUpdater.shared.offsetCacheStatus()
            usedLocalCache = status.exists
            offsetDetail = status.exists ? "本地缓存" : "本机提取"
            mgr.logmsg("[offset] old chain start machine=\(machine) system=\(systemVersion) build=\(build) localCache=\(status.exists)")
            startAfterOffsetReady()
            return
        }

        let status = RemoteProfileUpdater.shared.offsetCacheStatus()
        mgr.logmsg("[offset] start check machine=\(machine) system=\(systemVersion) build=\(build) exists=\(status.exists) valid=\(status.valid) detail=\(status.detail)")
        if status.valid {
            usedLocalCache = true
            offsetDetail = "本地缓存"
            mgr.profileReady = lara_profile_ready()
            if mgr.profileReady {
                startAfterOffsetReady()
                return
            }
            badCacheDetail = "本地偏移缓存校验通过，但初始化准备时读不到，可能是缓存与当前机型或系统不匹配。"
            showBadCacheDialog = true
            return
        }
        if status.exists {
            usedLocalCache = true
            badCacheDetail = status.detail
            showBadCacheDialog = true
            return
        }
        usedLocalCache = false
        fetchProfile(deleteInvalidCacheFirst: false, thenStart: true)
    }

    private func startAfterOffsetReady() {
        if mgr.dsready {
            initSystem()
            return
        }
        mgr.run { success in
            DispatchQueue.main.async {
                if success {
                    initSystem()
                } else {
                    starting = false
                    mgr.logmsg("[offset] init failed usedLocalCache=\(usedLocalCache) machine=\(machine) system=\(systemVersion) build=\(build)")
                    if usedLocalCache, !useOldChain() {
                        badCacheDetail = "这次使用的是本地偏移缓存，初始化没成功，可能是缓存损坏或与当前机型、系统不匹配。"
                        showBadCacheDialog = true
                    } else {
                        humanError = "初始化失败。关掉其他占用内存的 App、保持亮屏，再点重试；多次失败就重启手机后再试。"
                    }
                }
            }
        }
    }

    private func initSystem() {
        if mgr.vfsready && mgr.sbxready {
            starting = false
            return
        }
        if mgr.vfsready {
            escapeSandbox()
            return
        }
        mgr.vfsinit { ok in
            DispatchQueue.main.async {
                if ok && mgr.vfsready {
                    escapeSandbox()
                } else {
                    starting = false
                    humanError = "偏移已准备好，但系统初始化这一步失败。点重试再来一次；还不行就重启手机后重新初始化。"
                    mgr.logmsg("[offset] vfs init failed machine=\(machine) build=\(build)")
                }
            }
        }
    }

    private func escapeSandbox() {
        mgr.sbxescape { ok in
            DispatchQueue.main.async {
                starting = false
                if !(ok && mgr.sbxready) {
                    humanError = "偏移已准备好，但沙盒处理这一步没完成。点重试再来一次；还不行就重启手机后重新初始化。"
                    mgr.logmsg("[offset] sandbox escape failed machine=\(machine) build=\(build)")
                }
            }
        }
    }
}
