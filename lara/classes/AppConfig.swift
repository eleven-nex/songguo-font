//
//  AppConfig.swift
//  松果字体（基于 lara-f2，AGPL-3.0）
//
//  集中配置：偏移源、字体云端源。换域名只改这里。
//

import Foundation
import Combine

enum AppConfig {
    static let appName = "松果字体"
    static let maker = "松果应用坞出品"

    // 双线路：线路1咱服务器，线路2咱 GitHub 数据仓 songguo-font-data。
    // 线路1拉不到（网络失败/404/校验不过）自动切线路2。两条都是咱自己的。
    // profiles 文件自带 Ed25519 签名，App 内嵌公钥校验，两条线路都不改内容。
    // 两条线路路径一致：{base}/profile/{机型}/{构建}.json
    static let profilePrimaryBase = "https://zy.yuanhuanwuyu.com/fonts/font-profiles/v1"
    static let profileGitHubBase = "https://raw.githubusercontent.com/eleven-nex/songguo-font-data/main/font-profiles/v1"
    static let dataGitHubBase = "https://raw.githubusercontent.com/eleven-nex/songguo-font-data/main"
    static let dataPrimaryBase = "https://zy.yuanhuanwuyu.com/fonts"

    /// 咱自己数据的另一条线路地址：线路1(zy) <-> 线路2(GitHub数据仓)同路径互换。
    /// 只用于顺序 fallback：先请求原地址，失败才请求这个，不要两条都加载合并。
    /// 非咱两条线路的地址（用户本地添加的源等）返回 nil，不乱切。
    static func alternateLineURL(for urlString: String) -> String? {
        if urlString.hasPrefix(dataPrimaryBase + "/") {
            return dataGitHubBase + String(urlString.dropFirst(dataPrimaryBase.count))
        }
        if urlString.hasPrefix(dataGitHubBase + "/") {
            return dataPrimaryBase + String(urlString.dropFirst(dataGitHubBase.count))
        }
        return nil
    }

    /// 顺序 fallback 地址表：[原地址] 或 [原地址, 另一条线路]。
    static func lineFallbackURLs(for urlString: String) -> [String] {
        if let alt = alternateLineURL(for: urlString) { return [urlString, alt] }
        return [urlString]
    }

    // 云端总配置：服务器放一个 sources.json，里面列全部作者仓库
    // （作者名/仓库名/图标/fonts.json 地址），App 先读它列作者源，
    // 点进作者再读其 fonts.json 列字体。咱 35 款是预置第一个源。
    // 总配置拉不到时只显示内置的松果源。
    static let sourcesIndexURLs = [
        "https://zy.yuanhuanwuyu.com/fonts/sources.json",
        "https://raw.githubusercontent.com/eleven-nex/songguo-font-data/main/sources.json",
    ]

    // 字体云端源：占位咱域名，fonts.json 兼容 larafonts 格式，
    // 35 款字体托管后把字体文件与 fonts.json 放到该路径即可。
    static let presetFontRepo = "https://zy.yuanhuanwuyu.com/fonts/fonts.json"
    static let presetSourceName = "松果字体精选"
    static let presetSourceAuthor = "松果应用坞"
    static let presetSourceIcon = "https://zy.yuanhuanwuyu.com/fonts/fonts/icon.png"

    static let repoURL = "https://github.com/eleven-nex/songguo-font"
    static let upstreamRepoURL = "https://github.com/Ping-2o/lara-f2"
    static let laraRepoURL = "https://github.com/rooootdev/lara"
    static let supportedRangeText = "iOS 17.0–18.7.1 / 26.0–26.0.1 / 27.0–27.2.1"
    // 云端 App 配置：支持范围/机型/最新版本不写死，服务器改 app-config.json 即可。
    static let appConfigURLs = [
        "https://zy.yuanhuanwuyu.com/fonts/app-config.json",
        "https://raw.githubusercontent.com/eleven-nex/songguo-font-data/main/app-config.json",
    ]
    static let fallbackDevices = [
        "iPhone XR / XS / XS Max（iOS 17–18.7.1 / 26.0–26.0.1）",
        "iPhone SE 第 2、3 代",
        "iPhone 11 / 11 Pro / 11 Pro Max",
        "iPhone 12 / 12 mini / 12 Pro / 12 Pro Max",
        "iPhone 13 / 13 mini / 13 Pro / 13 Pro Max",
        "iPhone 14 / 14 Plus / 14 Pro / 14 Pro Max",
        "iPhone 15 / 15 Plus / 15 Pro / 15 Pro Max",
        "iPhone 16 / 16 Plus / 16 Pro / 16 Pro Max / 16e",
        "iPhone 17 / 17 Pro / 17 Pro Max / Air",
        "多数 iPad（Pro / Air / mini / 数字系列）",
    ]
}

struct RemoteAppConfig: Decodable {
    var supported_ios: String?
    var supported_devices: [String]?
    var latest_version: String?
    var update_url: String?
    var update_notes: String?
}

@MainActor
final class AppConfigStore: ObservableObject {
    static let shared = AppConfigStore()
    @Published var supportedIOS = AppConfig.supportedRangeText
    @Published var supportedDevices = AppConfig.fallbackDevices
    @Published var latestVersion: String?
    @Published var updateURL: String?
    @Published var updateNotes: String?
    @Published var showUpdateAlert = false
    private var fetched = false

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
    var hasUpdate: Bool {
        guard let latest = latestVersion else { return false }
        return latest.compare(currentVersion, options: .numeric) == .orderedDescending
    }

    func fetchIfNeeded() async {
        if fetched { return }
        fetched = true
        await fetch()
    }
    func fetch() async {
        var cfg: RemoteAppConfig?
        for urlString in AppConfig.appConfigURLs {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 15
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let decoded = try? JSONDecoder().decode(RemoteAppConfig.self, from: data) {
                cfg = decoded
                break
            }
        }
        guard let cfg else { return }
        if let v = cfg.supported_ios, !v.isEmpty { supportedIOS = v }
        if let d = cfg.supported_devices, !d.isEmpty { supportedDevices = d }
        latestVersion = cfg.latest_version
        updateURL = cfg.update_url
        updateNotes = cfg.update_notes
        if hasUpdate { showUpdateAlert = true }
    }
}

/// 英文/底层报错转中文人话，给用户看的提示统一走这里。
enum HumanError {
    static func translate(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("sbx not ready") || lower.contains("vfs not ready")
            || lower.contains("not ready") {
            return "还没初始化，先到「初始化」页一键初始化，成功后再回来。"
        }
        if lower.contains("source file not found") || lower.contains("does not exist") {
            return "字体文件不见了，重新下载或重新导入再试。"
        }
        if lower.contains("permission") || lower.contains("operation not permitted")
            || lower.contains("errno=1") || lower.contains("errno=13") {
            return "没有写入权限，先确认初始化已完成，再重试；还不行就重启手机后重新初始化。"
        }
        if lower.contains("no space") || lower.contains("errno=28") {
            return "手机存储空间不足，清出一些空间再试。"
        }
        if lower.contains("timed out") || lower.contains("network") || lower.contains("offline")
            || lower.contains("could not connect") || lower.contains("internet") {
            return "网络不通，检查网络后重试。"
        }
        // 已是中文的原样返回。
        if message.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return message
        }
        return "操作失败，先确认初始化已完成，再重试；还不行就重启手机后重新初始化。"
    }
}
