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

    private var machine: String { String(cString: lara_profile_current_machine()) }
    private var build: String { String(cString: lara_profile_current_build()) }
    private var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    private var allReady: Bool { mgr.dsready && mgr.vfsready && mgr.sbxready }
    private var busy: Bool { starting || fetchingProfile || mgr.dsrunning || mgr.vfsrunning || mgr.sbxrunning }

    var body: some View {
        NavigationStack {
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
                    stepRow(index: 1, title: "运行漏洞",
                            state: stepState(done: mgr.dsready, running: mgr.dsrunning,
                                             failed: mgr.dsattempted && mgr.dsfailed),
                            detail: mgr.dsrunning ? "\(Int(mgr.dsprogress * 100))%" : nil)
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
                                Text((mgr.dsattempted && mgr.dsfailed) ? "重试一键初始化" : "一键初始化")
                            }
                            Spacer()
                        }
                        .font(.headline)
                    }
                    .disabled(busy || allReady || isdebugged())

                    if !useOldChain() && !mgr.profileReady && !fetchingProfile {
                        Button { fetchProfile() } label: {
                            Label("重新检测支持情况", systemImage: "arrow.clockwise")
                        }
                    }
                    if mgr.dsrunning {
                        Button(role: .destructive) { mgr.cancelRun(); starting = false } label: {
                            Label("取消", systemImage: "xmark.circle")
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
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
            .navigationTitle("初始化")
            .onAppear {
                if !useOldChain() && !mgr.profileReady && !fetchingProfile { fetchProfile() }
            }
        }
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

    private func fetchProfile() {
        guard !fetchingProfile else { return }
        fetchingProfile = true
        RemoteProfileUpdater.shared.refreshProfile { ok, status in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
                if !mgr.profileReady {
                    humanError = "没拉到这台设备的偏移配置（\(machine) / \(build)，原因：\(status)）。换个网络或稍后再点重新检测。"
                } else if humanError != nil {
                    humanError = nil
                }
                _ = ok
            }
        }
    }

    private func start() {
        humanError = nil
        starting = true
        offsets_init()
        if useOldChain() {
            mgr.profileReady = isSupportedSystem()
            guard mgr.profileReady else {
                starting = false
                humanError = "这个系统版本暂不支持。支持 iOS 17.0–18.7.1、26.0–26.0.1、27.0–27.2.1。"
                return
            }
            if mgr.dsready { initSystem(); return }
            mgr.run { success in
                DispatchQueue.main.async {
                    if success { initSystem() } else {
                        starting = false
                        humanError = "漏洞运行失败。关掉其他占用内存的 App、保持亮屏，再点重试；多次失败就重启手机后再试。首次初始化还要提取系统内核算偏移，可能稍慢。"
                    }
                }
            }
            return
        }
        mgr.profileReady = lara_profile_ready()
        guard mgr.profileReady else {
            starting = false
            fetchProfile()
            humanError = "还没检测到支持配置，先联网重新检测；仍不行说明机型或系统暂不支持。"
            return
        }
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
                    humanError = "漏洞运行失败。关掉其他占用内存的 App、保持亮屏，再点重试；多次失败就重启手机后再试。"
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
                    humanError = "系统初始化失败。点重试再来一次；还不行就重启手机后重新初始化。"
                }
            }
        }
    }

    private func escapeSandbox() {
        mgr.sbxescape { ok in
            DispatchQueue.main.async {
                starting = false
                if !(ok && mgr.sbxready) {
                    humanError = "初始化没完全成功。点重试再来一次；还不行就重启手机后重新初始化。"
                }
            }
        }
    }
}
