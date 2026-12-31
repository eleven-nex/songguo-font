//
//  FontSources.swift
//  松果字体（基于 lara-f2，AGPL-3.0）
//
//  云端两层结构：
//  第一层 总配置 sources.json（服务器托管）列全部作者仓库；
//  第二层 点进作者读其 fonts.json（larafonts 格式）列字体。
//  总配置格式：
//  { "sources": [ { "name": "仓库名", "author": "作者名",
//                   "icon": "图标地址", "url": "fonts.json 地址" } ] }
//

import SwiftUI
import Foundation
import Combine

struct FontSourceEntry: Identifiable, Codable, Hashable {
    var id: String { url }
    let name: String
    let author: String
    let icon: String?
    let url: String
    /// 本地添加的源可删；总配置/预置源不可删。
    var isManual: Bool = false

    enum CodingKeys: String, CodingKey { case name, author, icon, url }
}

private struct SourcesIndex: Decodable {
    let sources: [FontSourceEntry]
}

/// 松果自有云端线路。只管自有源，不管用户自定义源。
enum CloudLine: String, CaseIterable, Identifiable {
    case primary
    case github

    var id: String { rawValue }
    var title: String {
        switch self {
        case .primary: return "线路 1（松果服务器）"
        case .github: return "线路 2（GitHub 数据仓）"
        }
    }
    var shortTitle: String {
        switch self {
        case .primary: return "线路 1"
        case .github: return "线路 2"
        }
    }
    var indexURL: String {
        switch self {
        case .primary: return AppConfig.sourcesIndexURLs[0]
        case .github: return AppConfig.sourcesIndexURLs[1]
        }
    }

    /// 把松果自有地址切到指定线路；自定义源地址原样返回。
    func rewriteOwnURL(_ urlString: String) -> String {
        let primary = AppConfig.dataPrimaryBase
        let github = AppConfig.dataGitHubBase
        switch self {
        case .primary:
            if urlString.hasPrefix(github + "/") {
                return primary + String(urlString.dropFirst(github.count))
            }
        case .github:
            if urlString.hasPrefix(primary + "/") {
                return github + String(urlString.dropFirst(primary.count))
            }
        }
        return urlString
    }

    func isOwnURL(_ urlString: String) -> Bool {
        urlString.hasPrefix(AppConfig.dataPrimaryBase + "/")
            || urlString.hasPrefix(AppConfig.dataGitHubBase + "/")
    }
}

final class FontSourceIndexStore: ObservableObject {
    @Published var sources: [FontSourceEntry] = FontSourceIndexStore.fallbackSources
    @Published var loading = false
    @Published var loadError: String?
    @Published var manualSources: [FontSourceEntry] = FontSourceIndexStore.loadManual()

    /// 总配置拉不到时的兜底：只显示松果源。
    static let fallbackSources: [FontSourceEntry] = [
        FontSourceEntry(name: AppConfig.presetSourceName,
                        author: AppConfig.presetSourceAuthor,
                        icon: AppConfig.presetSourceIcon,
                        url: AppConfig.presetFontRepo),
    ]

    private static let manualKey = "manualFontSources"

    private static func loadManual() -> [FontSourceEntry] {
        guard let data = UserDefaults.standard.data(forKey: manualKey),
              let list = try? JSONDecoder().decode([FontSourceEntry].self, from: data)
        else { return [] }
        return list
            .filter { !$0.url.contains("rooootdev/larafonts") }
            .map { var e = $0; e.isManual = true; return e }
    }

    private func saveManual() {
        if let data = try? JSONEncoder().encode(manualSources) {
            UserDefaults.standard.set(data, forKey: Self.manualKey)
        }
    }

    /// 本地添加源，两种地址都支持：
    /// 1. 作者总配置 sources.json：里面列的全部作者仓库一起加进来；
    /// 2. 单个仓库 fonts.json：加这一个作者源，名字/作者/图标从文件里读。
    /// 添加的源持久化保存（UserDefaults），可左滑删除；预置源拉不到时照常可用。
    /// 返回给用户看的结果文案。
    @MainActor
    func addManual(urlString: String) async -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http" else {
            return "地址不对，粘贴完整的 https 链接。"
        }
        let data: Data
        do {
            let (d, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return "这个地址打不开，确认链接没错再试。"
            }
            data = d
        } catch {
            return "拉取失败，检查网络后重试。"
        }
        // 先按总配置解：解出 sources 数组就是多作者总配置。
        if let index = try? JSONDecoder().decode(SourcesIndex.self, from: data),
           !index.sources.isEmpty {
            var added = 0
            for var entry in index.sources {
                entry.isManual = true
                guard !sources.contains(where: { $0.url == entry.url }),
                      !manualSources.contains(where: { $0.url == entry.url }) else { continue }
                manualSources.append(entry)
                added += 1
            }
            saveManual()
            return added > 0 ? "已添加 \(added) 个作者源。" : "这些作者源已经都在列表里了。"
        }
        // 再按单个仓库解：读出仓库名/作者/图标。
        if let repo = try? JSONDecoder().decode(fontrepodata.self, from: data) {
            guard !sources.contains(where: { $0.url == trimmed }),
                  !manualSources.contains(where: { $0.url == trimmed }) else {
                return "这个源已经在列表里了。"
            }
            manualSources.append(FontSourceEntry(name: repo.name, author: repo.author,
                                                 icon: repo.icon, url: trimmed, isManual: true))
            saveManual()
            return "已添加「\(repo.name)」。"
        }
        return "这个链接不是字体源配置，粘贴 sources.json 总配置或 fonts.json 仓库链接。"
    }

    func removeManual(_ entry: FontSourceEntry) {
        manualSources.removeAll { $0.url == entry.url }
        saveManual()
    }

    /// 编辑自定义源链接。先验证新链接，失败保留旧源。
    @MainActor
    func updateManual(_ entry: FontSourceEntry,
                      urlString: String) async -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == entry.url { return "链接没有变化。" }
        let oldSources = manualSources
        manualSources.removeAll { $0.url == entry.url }
        let result = await addManual(urlString: trimmed)
        if result.hasPrefix("已添加") {
            return result
        }
        manualSources = oldSources
        saveManual()
        return result
    }

    /// 只刷新指定自有线路的总配置；自定义源不在这里处理。
    @MainActor
    func refresh(line: CloudLine = .primary) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        guard let url = URL(string: line.indexURL) else {
            loadError = "云端线路地址不对。"
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else {
                loadError = "\(line.shortTitle)总配置拉取失败，检查网络后重试。"
                return
            }
            let index = try JSONDecoder().decode(SourcesIndex.self, from: data)
            guard !index.sources.isEmpty else {
                loadError = "\(line.shortTitle)暂时没有字体源。"
                return
            }
            sources = index.sources
                .filter { !$0.url.contains("rooootdev/larafonts") }
                .map { entry in
                    FontSourceEntry(
                        name: entry.name,
                        author: entry.author,
                        icon: entry.icon.map { line.rewriteOwnURL($0) },
                        url: line.rewriteOwnURL(entry.url),
                        isManual: false
                    )
                }
            loadError = nil
        } catch {
            loadError = "\(line.shortTitle)总配置拉取失败：\(error.localizedDescription)"
        }
    }
}

/// 作者源一行：图标 + 仓库名 + 作者。
struct FontSourceRow: View {
    let entry: FontSourceEntry

    var body: some View {
        HStack(spacing: 12) {
            if let icon = entry.icon, let iconURL = URL(string: icon) {
                AsyncImage(url: iconURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "textformat").foregroundColor(.primary.opacity(0.72))
                        .environment(\.locale, Locale(identifier: "en_US"))
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: "textformat")
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .frame(width: 40, height: 40)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.headline)
                Text(entry.author).font(.footnote).foregroundColor(.primary.opacity(0.72))
            }
            Spacer()
            if entry.isManual {
                Text("本地添加")
                    .font(.footnote)
                    .foregroundColor(.primary.opacity(0.72))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}

/// 第二层：某作者的字体列表，读其 fonts.json。
struct AuthorFontsView: View {
    @ObservedObject var mgr: laramgr
    let entry: FontSourceEntry
    @StateObject private var repostore = fontrepostore()
    @State private var repoData: fontrepodata?
    @State private var loadError: String?
    @State private var loading = true
    @State private var resultMessage: String?

    var body: some View {
        List {
            if loading {
                HStack { Text("加载字体中…"); Spacer(); ProgressView() }
            } else if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Button { Task { await load() } } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                    }
                }
            } else if let repoData {
                if repoData.fonts.isEmpty {
                    Text("这个源里还没有字体。").foregroundColor(.primary.opacity(0.72))
                }
                ForEach(repoData.fonts) { font in
                    repofontrow(mgr: mgr, repo: repoData, font: font, repostore: repostore, resultMessage: $resultMessage)
                }
            }
            Section {
                Color.clear.frame(height: 80)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("提示", isPresented: Binding(
            get: { resultMessage != nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) { resultMessage = nil }
        } message: {
            Text(resultMessage ?? "")
        }
    }

    @MainActor
    private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        // 顺序 fallback：先 entry.url（所在线路），不通才切另一条线路同路径。
        for urlString in AppConfig.lineFallbackURLs(for: entry.url) {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            if let (data, response) = try? await URLSession.shared.data(for: req),
               let http = response as? HTTPURLResponse, http.statusCode == 200,
               let decoded = try? JSONDecoder().decode(fontrepodata.self, from: data) {
                repoData = decoded
                return
            }
        }
        loadError = "字体列表拉取失败，检查网络后重试。"
    }
}
