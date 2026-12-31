//
//  lara.swift
//  松果字体（基于 lara-f2，AGPL-3.0）
//
//  三页：初始化 / 字体库 / 关于，原生 TabView 底栏
//  （iOS 26/27 系统自动液态玻璃悬浮效果）。
//

import SwiftUI
import UniformTypeIdentifiers
import Darwin

var weonadebugbuild_pjbweouttahereexclamationmark: Bool = false
var gAutorunMode: Bool = false

final class SongguoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        _ = FontCatalogStore.shared
        FontBackgroundDownloader.shared.backgroundCompletionHandler =
            completionHandler
    }
}

@main
struct lara: App {
    @UIApplicationDelegateAdaptor(SongguoAppDelegate.self)
    private var appDelegate
    @StateObject private var mgr = laramgr.shared
    @Environment(\.scenePhase) var scenephase
    @State private var selectedtab = 0
    @ObservedObject private var config = AppConfigStore.shared
    @Environment(\.openURL) private var openURL

    init() {
        #if DEBUG
        weonadebugbuild_pjbweouttahereexclamationmark = true
        #endif

        // fix file picker
        let fixMethod = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.fix_init(forOpeningContentTypes:asCopy:)))!
        let origMethod = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.init(forOpeningContentTypes:asCopy:)))!
        method_exchangeImplementations(origMethod, fixMethod)

        globallogger.capture()
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedtab) {
                InitView()
                    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
                    .tabItem {
                        Label("初始化", systemImage: "bolt.fill")
                    }
                    .tag(0)

                FontLibraryView(mgr: mgr, goInit: { selectedtab = 0 })
                    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
                    .tabItem {
                        Label("字体库", systemImage: "character.book.closed.fill")
                    }
                    .tag(1)

                AboutView()
                    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
                    .tabItem {
                        Label("关于", systemImage: "info.circle.fill")
                    }
                    .tag(2)
            }
            // 底栏给材质背景，内容滚到下面不再透出来压字（v1.4.1）
            .toolbarBackground(.regularMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .environmentObject(mgr)
            .overlay {
                if mgr.showrespring {
                    respringview()
                        .brightness(-1.0)
                        .ignoresSafeArea()
                }
            }
            .task { await config.fetchIfNeeded() }
            .alert("有新版本", isPresented: $config.showUpdateAlert) {
                Button("去更新") {
                    if let u = config.updateURL, let url = URL(string: u) { openURL(url) }
                }
                Button("稍后再说", role: .cancel) {}
            } message: {
                Text("最新版本 \(config.latestVersion ?? "")\n\(config.updateNotes ?? "")")
            }
            .onAppear {
                mgr.sceneIsActive = true
                if useOldChain() {
                    // iOS 27 以下走 DarkSword + 本机 kernelcache 算偏移，
                    // 不拉云端 profile；有缓存 kernelcache 才解析，没有就等
                    // 初始化时提取，不要在启动时硬跑 xpf 报错。
                    offsets_init()
                    mgr.profileReady = isSupportedSystem()
                    init_offsets()
                    mgr.hasOffsets = emergencyfixfunctiontobereplacedlateronquestionmark()
                } else {
                    // iOS 27 走签名 profile，偏移全在 profile 里，
                    // 不跑 xpf/kernelcache。
                    _ = RemoteProfileUpdater.shared.ensureProfileForStartup()
                    offsets_init()
                    mgr.profileReady = lara_profile_ready()
                    init_offsets()
                    mgr.hasOffsets = mgr.profileReady
                }
            }
            .onChange(of: scenephase, perform: handleScenePhase)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                mgr.terminateForLifecycle()
            }
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            handlebg("inactive")
        case .background:
            handlebg("background")
            globallogger.stopcapture()
        case .active:
            globallogger.capture()
            mgr.handleSceneBecameActive()
        @unknown default:
            break
        }
    }

    private func handlebg(_ reason: String) {
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(
            withName: "songguo-font-lifecycle-suspend", expirationHandler: {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            })
        mgr.suspendForBackground {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        _ = reason
    }
}

// file picker fixes
extension UIDocumentPickerViewController {
    @objc func fix_init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> UIDocumentPickerViewController {
        return fix_init(forOpeningContentTypes: contentTypes, asCopy: true)
    }
}

// make strings compatiable with errors
extension String: @retroactive Error {}
