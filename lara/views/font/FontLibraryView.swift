//
//  FontLibraryView.swift
//  松果字体（基于 lara-f2，AGPL-3.0）第二页：字体库
//  lara
//
//  Created by ruter on 28.03.26.
//

import SwiftUI
import Foundation
import CoreText
import UIKit
import UniformTypeIdentifiers
import Combine

struct importedfont: Identifiable, Codable {
    var id: String { name }
    let name: String
    let path: String
}

enum styletarget: String, CaseIterable {
    case standard = "Standard"
    case mono = "Mono"
    case italic = "Italic"

    var path: String {
        switch self {
            case .standard: return laramgr.fontpath
            case .mono: return laramgr.monofontpath
            case .italic: return laramgr.italicfontpath
        }
    }
}

enum FontOverwriteSafety {
    private static let blockedFragments = [
        "/coreaddition/",
        "applecoloremoji",
        "/keyboard",
        "/keyboards/",
        "lastresort",
        "symbol"
    ]

    static func isBlockedTarget(_ path: String) -> Bool {
        let lower = path.lowercased()
        return blockedFragments.contains { lower.contains($0) }
    }

    static func validateSourceFont(_ url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else {
            return "只支持 .ttf / .otf / .ttc 字体文件。"
        }
        guard let data = try? Data(contentsOf: url), data.count >= 12 else {
            return "字体文件为空或读不了，换一个试试。"
        }
        let magic = [UInt8](data.prefix(4))
        let ascii = String(bytes: magic, encoding: .ascii) ?? ""
        let validMagic = magic == [0, 1, 0, 0] || ascii == "true" || ascii == "OTTO" || ascii == "ttcf"
        guard validMagic else {
            return "这不是有效的字体文件。"
        }
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        guard let descriptors, !descriptors.isEmpty else {
            return "系统读不出这个字体的字形，换处理好的字体文件。"
        }
        return nil
    }

    static func readFile(_ mgr: laramgr, _ path: String) -> Data? {
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty {
            return data
        }
        if mgr.vfsready, let data = mgr.vfsread(path: path, maxSize: 160 * 1024 * 1024), !data.isEmpty {
            return data
        }
        return nil
    }

    static func backupURL(for target: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Fonts", isDirectory: true)
            .appendingPathComponent("Originals", isDirectory: true)
            .appendingPathComponent((target as NSString).lastPathComponent)
    }

    static func backupAndOverwrite(mgr: laramgr, target: String, sourceURL: URL) -> (ok: Bool, message: String) {
        if isBlockedTarget(target) {
            return (false, "表情符号等系统关键字体受保护，不能覆写。")
        }
        if let why = validateSourceFont(sourceURL) {
            return (false, why)
        }
        guard let sourceData = try? Data(contentsOf: sourceURL) else {
            return (false, "读不了选中的字体文件。")
        }
        guard let original = readFile(mgr, target), !original.isEmpty else {
            return (false, "读不了当前系统字体，先确认已初始化完成。")
        }
        guard sourceData.count <= original.count else {
            return (false, "字体文件太大了，换子集处理过的版本。")
        }
        let backup = backupURL(for: target)
        do {
            try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try original.write(to: backup, options: .atomic)
            }
        } catch {
            return (false, "原字体备份失败，先别继续，重启后再试。")
        }
        let res = mgr.lara_overwritefile(target: target, data: sourceData)
        guard res.ok else { return (false, HumanError.translate(res.message)) }
        if let check = readFile(mgr, target) {
            let prefixOK = check.count >= sourceData.count && check.prefix(sourceData.count) == sourceData
            // 源比原文件小时（如苹方槽），尾部可能是补零也可能是原尾部，两种都算覆写成功。
            let tail = check.dropFirst(sourceData.count)
            let tailOK = tail.allSatisfy { $0 == 0 } || tail == original.dropFirst(sourceData.count)
            if !(prefixOK && tailOK) {
                _ = mgr.lara_overwritefile(target: target, data: original)
                return (false, "字体校验没通过，已自动恢复原字体。")
            }
        }
        lara_flush_font_caches()
        return (true, "字体已应用，正在注销桌面生效。")
    }

    static func restore(mgr: laramgr, target: String) -> (ok: Bool, message: String) {
        let backup = backupURL(for: target)
        guard let data = try? Data(contentsOf: backup), !data.isEmpty else {
            return (false, "没有原字体备份；重启手机即可恢复原字体。")
        }
        let res = mgr.lara_overwritefile(target: target, data: data)
        if res.ok {
            lara_flush_font_caches()
            return (true, "已恢复原字体，正在注销桌面生效。")
        }
        return (false, HumanError.translate(res.message))
    }
    /// 找到本机实际存在的苹方文件（能读到才算存在）。
    static func pingfangTarget(_ mgr: laramgr) -> String? {
        for path in laramgr.pingfangfontpaths {
            if let data = readFile(mgr, path), !data.isEmpty { return path }
        }
        return nil
    }

    /// 双槽位应用：SFUI（英文/数字）+ 苹方（中文）。苹方失败则回滚 SFUI，不留半套。
    static func backupAndOverwriteDual(mgr: laramgr, sfuiURL: URL, pingfangURL: URL?) -> (ok: Bool, message: String) {
        let first = backupAndOverwrite(mgr: mgr, target: laramgr.fontpath, sourceURL: sfuiURL)
        guard first.ok else { return first }
        guard let pingfangURL else { return first }
        guard let target = pingfangTarget(mgr) else {
            return (true, "英文数字已换，中文槽位没找到，中文可能还是原样。")
        }
        let second = backupAndOverwrite(mgr: mgr, target: target, sourceURL: pingfangURL)
        if !second.ok {
            _ = restore(mgr: mgr, target: laramgr.fontpath)
            return (false, "中文槽位没换上（\(second.message)），已恢复原字体。")
        }
        return (true, "字体已应用，中文英文一起换，正在注销桌面生效。")
    }

    /// 恢复原字体：SFUI + 苹方两个槽位都恢复（有备份的才恢复）。
    static func restoreAll(mgr: laramgr, primaryTarget: String) -> (ok: Bool, message: String) {
        var result = restore(mgr: mgr, target: primaryTarget)
        for path in laramgr.pingfangfontpaths {
            let backup = backupURL(for: path)
            if FileManager.default.fileExists(atPath: backup.path) {
                let r = restore(mgr: mgr, target: path)
                if r.ok && !result.ok { result = r }
            }
        }
        return result
    }
}

struct FontLibraryView: View {
    @ObservedObject var mgr: laramgr
    @State private var showimporter = false
    @State private var customfonts: [importedfont] = load()
    @StateObject private var indexStore = FontSourceIndexStore()
    @State private var selectedTarget: styletarget = .standard
    @State private var applyingLocal: String?
    @State private var resultMessage: String?
    @State private var showAddManual = false
    @State private var manualURL = ""

    var body: some View {
        NavigationStack {
            List {
                if !(mgr.dsready && mgr.vfsready && mgr.sbxready) {
                    Section {
                        Label("还没初始化，先到「初始化」页一键初始化，再回来选字体。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                }

                Section {
                    ForEach(indexStore.sources) { entry in
                        NavigationLink {
                            AuthorFontsView(mgr: mgr, entry: entry)
                        } label: {
                            FontSourceRow(entry: entry)
                        }
                    }
                    ForEach(indexStore.manualSources) { entry in
                        NavigationLink {
                            AuthorFontsView(mgr: mgr, entry: entry)
                        } label: {
                            FontSourceRow(entry: entry)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                indexStore.removeManual(entry)
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                    Button {
                        manualURL = ""
                        showAddManual = true
                    } label: {
                        Label("本地添加作者源", systemImage: "plus.circle")
                    }
                } header: {
                    HStack {
                        Text("云端作者源")
                        if indexStore.loading {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                } footer: {
                    if let loadError = indexStore.loadError {
                        Text(loadError)
                    } else {
                        Text("点进作者源选字体，先点「下载」，下好再点「应用」注销生效。")
                    }
                }

                Section {
                    Picker("作用范围", selection: $selectedTarget) {
                        ForEach(styletarget.allCases, id: \.self) { target in
                            Text(target == .standard ? "全局" : (target == .mono ? "等宽" : "斜体")).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 5)
                    Button(role: .destructive) {
                        let result = FontOverwriteSafety.restoreAll(mgr: mgr, primaryTarget: selectedTarget.path)
                        mgr.logmsg("[Fonts] restore target=\(selectedTarget.rawValue) ok=\(result.ok) \(result.message)")
                        resultMessage = result.message
                        if result.ok { mgr.respring() }
                    } label: {
                        Label("恢复原字体", systemImage: "arrow.counterclockwise")
                    }

                    if !customfonts.isEmpty {
                        ForEach(customfonts) { font in
                            HStack(spacing: 10) {
                                Image(systemName: "textformat")
                                    .environment(\.locale, Locale(identifier: "en_US"))
                                    .foregroundColor(.secondary)
                                Text(font.name)
                                    .font(viewfontfile(path: font.path, size: 17))
                                Spacer()
                                Button {
                                    if !FileManager.default.fileExists(atPath: font.path) {
                                        mgr.logmsg("custom font missing: \(font.name)")
                                        customfonts.removeAll { $0.name == font.name }
                                        save(customfonts)
                                        resultMessage = "字体文件不见了，已从列表移除。"
                                        return
                                    }
                                    let url = URL(fileURLWithPath: font.path)
                                    let target = selectedTarget
                                    let name = font.name
                                    applyingLocal = name
                                    mgr.logmsg("[font-conv] local apply \(name) 开始后台转换")
                                    Task.detached(priority: .userInitiated) {
                                        let converted = FontConverter.convert(sfui: url, pingfang: nil)
                                        await MainActor.run {
                                            let result: (ok: Bool, message: String)
                                            if target == .standard {
                                                result = FontOverwriteSafety.backupAndOverwriteDual(mgr: mgr, sfuiURL: converted.sfui, pingfangURL: converted.pingfang)
                                            } else {
                                                result = FontOverwriteSafety.backupAndOverwrite(mgr: mgr, target: target.path, sourceURL: converted.sfui)
                                            }
                                            applyingLocal = nil
                                            if result.ok { mgr.logmsg("font changed to \(name)") } else { mgr.logmsg("font overwrite refused: \(result.message)") }
                                            resultMessage = result.ok ? "已换成「\(name)」，正在注销桌面生效。" : result.message
                                            if result.ok { mgr.respring() }
                                        }
                                    }
                                } label: {
                                    if applyingLocal == font.name {
                                        HStack(spacing: 4) {
                                            ProgressView().scaleEffect(0.8)
                                            Text("转换中")
                                        }
                                    } else {
                                        Text("应用")
                                    }
                                }
                                .disabled(applyingLocal != nil)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }

                    Button {
                        showimporter = true
                    } label: {
                        Label("本地导入字体", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Text("本地字体")
                } footer: {
                    Text("本地导入需为处理好的字体文件（.ttf / .otf / .ttc）。")
                }

                Section {
                    Text(globallogger.logs.last ?? "暂无日志")
                        .font(.system(size: 13, design: .monospaced))

                    Button {
                        mgr.respring()
                    } label: {
                        Label("注销桌面（Respring）", systemImage: "arrow.clockwise")
                    }
                }
            }
            .navigationTitle("字体库")
            .refreshable {
                await indexStore.refresh()
            }
            .task {
                await indexStore.refresh()
            }
            .fileImporter(
                isPresented: $showimporter,
                allowedContentTypes: [.font],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let importurl = urls.first {
                    importfont(importurl)
                }
            }
            .alert("本地添加作者源", isPresented: $showAddManual) {
                TextField("sources.json 或 fonts.json 链接", text: $manualURL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("添加") {
                    let target = manualURL
                    Task { resultMessage = await indexStore.addManual(urlString: target) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("粘贴作者总配置 sources.json（整批作者一起加）或单个仓库 fonts.json 链接，添加后保存在本地，可左滑删除。")
            }
            .alert("提示", isPresented: Binding(
                get: { resultMessage != nil },
                set: { if !$0 { resultMessage = nil } }
            )) {
                Button("好", role: .cancel) { resultMessage = nil }
            } message: {
                Text(resultMessage ?? "")
            }
        }
    }

    func importfont(_ url: URL) {
        if let why = FontOverwriteSafety.validateSourceFont(url) {
            mgr.logmsg("[Fonts] import refused: \(why)")
            resultMessage = why
            return
        }
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Custom")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)

        do {
            if !fm.fileExists(atPath: dest.path) {
                try fm.copyItem(at: url, to: dest)
            }

            let name = url.deletingPathExtension().lastPathComponent
            let font = importedfont(name: name, path: dest.path)

            if !customfonts.contains(where: {$0.name == name}) {
                customfonts.append(font)
                save(customfonts)
            }

        } catch {
            print("font import failed:", error)
            resultMessage = "导入失败，换个文件再试。"
        }
    }
}

private func viewfontfile(path: String, size: CGFloat) -> Font {
    let fileurl = URL(fileURLWithPath: path)

    if let data = try? Data(contentsOf: fileurl) as CFData,
       let provider = CGDataProvider(data: data),
       let cgFont = CGFont(provider) {

        let ctFont = CTFontCreateWithGraphicsFont(cgFont, size, nil, nil)
        let uiFont = ctFont as UIFont
        return Font(uiFont)
    }

    return .system(size: size)
}

private let fontkey = "customfonts"
private let fontrepokey = "fontrepos"
private let defaultrepo = AppConfig.presetFontRepo
private let presetrepos = [AppConfig.presetFontRepo]

private func load() -> [importedfont] {
    guard let storeddata = UserDefaults.standard.data(forKey: fontkey),
          let fonts = try? JSONDecoder().decode([importedfont].self, from: storeddata)
    else { return [] }
    let fm = FileManager.default
    let filtered = fonts.filter { fm.fileExists(atPath: $0.path) }
    if filtered.count != fonts.count {
        save(filtered)
    }
    return filtered
}

private func save(_ fonts: [importedfont]) {
    if let encoded = try? JSONEncoder().encode(fonts) {
        UserDefaults.standard.set(encoded, forKey: fontkey)
    }
}

private func loadrepourls() -> [String] {
    if let storeddata = UserDefaults.standard.data(forKey: fontrepokey),
       let urls = try? JSONDecoder().decode([String].self, from: storeddata),
       !urls.isEmpty {
        let filtered = urls.filter { !$0.contains("rooootdev/larafonts") }
        return filtered.isEmpty ? presetrepos : filtered
    }
    return presetrepos
}

private func saverepourls(_ urls: [String]) {
    if let encoded = try? JSONEncoder().encode(urls) {
        UserDefaults.standard.set(encoded, forKey: fontrepokey)
    }
}

private func isdefaultrepo(_ url: String) -> Bool {
    presetrepos.contains(url)
}

struct fontrepostate: Identifiable {
    let id: String
    let url: String
    var isloading: Bool
    var error: String?
    var data: fontrepodata?

    init(url: String, isloading: Bool, error: String?, data: fontrepodata?) {
        self.id = url
        self.url = url
        self.isloading = isloading
        self.error = error
        self.data = data
    }
}

	struct fontrepodata: Decodable, Identifiable {
	    var id: String { name }
	    let name: String
	    let author: String
	    let icon: String?
	    let fonts: [fontrepofont]
	    let emojis: [fontrepofont]

	    enum CodingKeys: String, CodingKey {
	        case name = "repo_name"
	        case author = "repo_author"
	        case icon = "repo_icon"
	        case fonts
	        case emojis
	        case emoji
	    }

	    init(from decoder: Decoder) throws {
	        let container = try decoder.container(keyedBy: CodingKeys.self)
	        name = try container.decode(String.self, forKey: .name)
	        author = try container.decode(String.self, forKey: .author)
	        icon = try container.decodeIfPresent(String.self, forKey: .icon)
	        fonts = try container.decodeIfPresent([fontrepofont].self, forKey: .fonts) ?? []
	        emojis = try container.decodeIfPresent([fontrepofont].self, forKey: .emojis)
	            ?? container.decodeIfPresent([fontrepofont].self, forKey: .emoji)
	            ?? []
	    }
	}

struct fontrepofont: Decodable, Identifiable {
    var id: String { url }
    let name: String
    let url: String
    let format: String?
    /// 预览小字体地址（几十 KB，只含字体名+示例字），未下载时先拉它渲染预览。
    let preview: String?
    /// 苹方槽文件地址（中文），应用时与主字体双槽位一起覆写；老源没有则只换主字体。
    let pingfang: String?
}

struct repofontrow: View {
    @ObservedObject var mgr: laramgr
    let repo: fontrepodata
    let font: fontrepofont
    @ObservedObject var repostore: fontrepostore
    @Binding var resultMessage: String?
    @State private var downloaded = false
    @State private var applying = false
    @State private var previewFont: Font?
    @State private var previewSampleFont: Font?

    private var downloading: Bool { repostore.downloading.contains(font.url) }
    private var progress: Double? { repostore.downloadProgress[font.url] }

    /// 名字渲染字体：已下载用完整字体，未下载用预览小字体，都没有用系统字体。
    private func nameFont(localurl: URL?) -> Font {
        if downloaded, let localurl {
            return viewfontfile(path: localurl.path, size: 17)
        }
        return previewFont ?? .system(size: 17)
    }

    private func sampleFont(localurl: URL?) -> Font? {
        if downloaded, let localurl {
            return viewfontfile(path: localurl.path, size: 15)
        }
        return previewSampleFont
    }

    var body: some View {
        let localurl = localfonturl(repo: repo, font: font)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(font.name)
                    .font(nameFont(localurl: localurl))
                if let sample = sampleFont(localurl: localurl) {
                    Text("永字八法 天地人和 Aa 123")
                        .font(sample)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if downloading {
                    if let progress {
                        ProgressView(value: progress)
                            .frame(maxWidth: 160)
                        Text("下载中 \(Int(progress * 100))%")
                            .font(.caption).foregroundColor(.secondary).monospacedDigit()
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("下载中…").font(.caption).foregroundColor(.secondary)
                        }
                    }
                } else if applying {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.8)
                        Text("转换字体中，请稍等…").font(.caption).foregroundColor(.secondary)
                    }
                } else if downloaded {
                    Label("已下载", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundColor(.green)
                }
            }
            Spacer()
            if downloaded {
                Button {
                    apply()
                } label: {
                    if applying {
                        HStack(spacing: 4) {
                            ProgressView().scaleEffect(0.8)
                            Text("转换中")
                        }
                    } else {
                        Text("应用")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(applying)
            } else {
                Button {
                    download()
                } label: {
                    if downloading {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Text("下载")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(downloading)
            }
        }
        .onAppear { refreshDownloaded() }
        .task { await loadPreview() }
    }

    private func refreshDownloaded() {
        guard let localurl = localfonturl(repo: repo, font: font),
              FileManager.default.fileExists(atPath: localurl.path) else {
            downloaded = false
            return
        }
        if font.pingfang != nil {
            guard let pf = localpingfangurl(repo: repo, font: font),
                  FileManager.default.fileExists(atPath: pf.path) else {
                downloaded = false
                return
            }
        }
        downloaded = true
    }

    /// 未下载时自动拉预览小字体（几十 KB）缓存本地，渲染字体名+示例字。
    @MainActor
    private func loadPreview() async {
        guard previewFont == nil, !downloaded,
              let preview = font.preview, let remote = URL(string: preview)
        else { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FontPreviews", isDirectory: true)
            .appendingPathComponent(sanitizefilename(repo.name), isDirectory: true)
        let local = dir.appendingPathComponent(remote.lastPathComponent)
        if !fm.fileExists(atPath: local.path) {
            // 顺序 fallback：预览先走所在线路，不通才切另一条。
            var previewData: Data?
            for urlString in AppConfig.lineFallbackURLs(for: preview) {
                guard let u = URL(string: urlString) else { continue }
                var req = URLRequest(url: u)
                req.timeoutInterval = 10
                if let (data, response) = try? await URLSession.shared.data(for: req),
                   let http = response as? HTTPURLResponse, http.statusCode == 200,
                   data.count > 1024, data.count < 2 * 1024 * 1024 {
                    previewData = data
                    break
                }
            }
            guard let data = previewData else { return }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? data.write(to: local, options: .atomic)) != nil else { return }
        }
        previewFont = viewfontfile(path: local.path, size: 17)
        previewSampleFont = viewfontfile(path: local.path, size: 15)
    }

    @MainActor
    private func download() {
        guard !downloading, !downloaded else { return }
        Task { @MainActor in
            let ok = await repostore.dlfont(font, repo: repo)
            refreshDownloaded()
            if !(ok && downloaded) {
                resultMessage = "字体下载失败，检查网络后重试。"
            }
        }
    }

    @MainActor
    private func apply() {
        guard !applying, downloaded else { return }
        guard let localurl = localfonturl(repo: repo, font: font) else {
            resultMessage = "字体文件不见了，重新下载再试。"
            return
        }
        applying = true
        let pingfang = localpingfangurl(repo: repo, font: font)
        let name = font.name
        // 转换放后台线程，界面显示「转换中」不卡；覆写回主线程做。
        mgr.logmsg("[font-conv] apply \(name) 开始后台转换")
        Task.detached(priority: .userInitiated) {
            let converted = FontConverter.convert(sfui: localurl, pingfang: pingfang)
            await MainActor.run {
                mgr.logmsg("[font-conv] apply \(name) sfui=\(converted.sfui.lastPathComponent) pingfang=\(converted.pingfang?.lastPathComponent ?? "nil")")
                let result = FontOverwriteSafety.backupAndOverwriteDual(mgr: mgr, sfuiURL: converted.sfui, pingfangURL: converted.pingfang)
                applying = false
                if result.ok { mgr.logmsg("font changed to \(name)") } else { mgr.logmsg("font overwrite refused: \(result.message)") }
                resultMessage = result.ok ? "已换成「\(name)」，正在注销桌面生效。" : result.message
                if result.ok { mgr.respring() }
            }
        }
    }
}

private func localfonturl(repo: fontrepodata, font: fontrepofont) -> URL? {
    guard let remoteurl = URL(string: font.url) else { return nil }
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let repoDir = docs.appendingPathComponent("FontRepos")
        .appendingPathComponent(sanitizefilename(repo.name))
    return repoDir.appendingPathComponent(remoteurl.lastPathComponent)
}

private func localpingfangurl(repo: fontrepodata, font: fontrepofont) -> URL? {
    guard let pingfang = font.pingfang, let remoteurl = URL(string: pingfang) else { return nil }
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let repoDir = docs.appendingPathComponent("FontRepos")
        .appendingPathComponent(sanitizefilename(repo.name))
    // v1.1.2 苹方文件已更新（补系统私有字体名），本地缓存改名强制重新下载，旧缓存不再使用。
    let base = (remoteurl.lastPathComponent as NSString).deletingPathExtension
    return repoDir.appendingPathComponent(base + "-v2.ttc")
}

private func sanitizefilename(_ name: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "._-"))
    let cleaned = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    return String(cleaned)
}

final class fontrepostore: ObservableObject {
    @Published var repos: [fontrepostate] = []
    @Published var downloading: Set<String> = []
    @Published var downloadProgress: [String: Double] = [:]

    private var repourls: [String] = loadrepourls()
    private var pendingdownload: Set<String> = []

    @MainActor
    func refreshrepos() async {
        let urls = repourls
        repos = urls.map { fontrepostate(url: $0, isloading: true, error: nil, data: nil) }

        await withTaskGroup(of: (String, Result<fontrepodata, Error>).self) { group in
            for url in urls {
                group.addTask {
                    do {
                        let repodata = try await self.fetchrepo(url)
                        return (url, .success(repodata))
                    } catch {
                        return (url, .failure(error))
                    }
                }
            }

            for await (url, result) in group {
                if let idx = repos.firstIndex(where: { $0.url == url }) {
                    repos[idx].isloading = false
                    switch result {
                    case .success(let repodata):
                        repos[idx].data = repodata
                        repos[idx].error = nil
                        let repo = repodata
                        Task {
                            await self.ensurerepofontsdownloaded(repo)
                            await MainActor.run {
                                self.pendingdownload.remove(url)
                            }
                        }
                    case .failure(let error):
                        repos[idx].data = nil
                        repos[idx].error = "字体源拉取失败，检查网络后重试。"
                    }
                }
            }
        }
    }

    func addrepo(_ urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, URL(string: trimmed) != nil else { return }
        guard !repourls.contains(trimmed) else { return }
        repourls.append(trimmed)
        saverepourls(repourls)
        pendingdownload.insert(trimmed)
        await refreshrepos()
    }

    func removerepo(_ url: String) {
        repourls.removeAll { $0 == url }
        if repourls.isEmpty {
            repourls = presetrepos
        }
        saverepourls(repourls)
        Task { @MainActor in
            await refreshrepos()
        }
    }

    func dlallfonts(for repoURL: String, repo: fontrepodata? = nil) async {
        let repoData = repo ?? repos.first(where: { $0.url == repoURL })?.data
        guard let repoData else { return }
        for font in repoData.fonts {
            await dlfont(font, repo: repoData)
        }
    }

    func ensurerepofontsdownloaded(_ repo: fontrepodata) async {
        for font in repo.fonts {
            guard let localurl = localfonturl(repo: repo, font: font) else { continue }
            if FileManager.default.fileExists(atPath: localurl.path) {
                continue
            }
            await dlfont(font, repo: repo)
        }
    }

    @discardableResult
    func dlfont(_ font: fontrepofont, repo: fontrepodata) async -> Bool {
        guard let remoteurl = URL(string: font.url) else { return false }
        guard let localurl = localfonturl(repo: repo, font: font) else { return false }
        let pfLocal = localpingfangurl(repo: repo, font: font)
        if FileManager.default.fileExists(atPath: localurl.path),
           pfLocal == nil || FileManager.default.fileExists(atPath: pfLocal!.path) { return true }

        await MainActor.run {
            downloading.insert(font.url)
            downloadProgress[font.url] = 0
        }
        defer {
            Task { @MainActor in
                downloading.remove(font.url)
                downloadProgress.removeValue(forKey: font.url)
            }
        }

        let url = font.url
        // 顺序 fallback：先下载所在线路，失败才切另一条线路同路径，不并发不合并。
        // 每次尝试都记日志：线路/地址/状态/耗时/大小，失败记原因，方便排查慢和失败。
        func attempt(_ urlString: String, to local: URL, kind: String) async -> Bool {
            guard let u = URL(string: urlString) else {
                laramgr.shared.logmsg("[font-dl] \(font.name) \(kind) 地址无效 url=\(urlString)")
                return false
            }
            let line = urlString.hasPrefix(AppConfig.dataPrimaryBase) ? "线路1(zy)"
                : urlString.hasPrefix(AppConfig.dataGitHubBase) ? "线路2(GitHub)" : "其他源"
            let start = Date()
            let result = await FontDownloader.download(from: u, to: local) { value in
                Task { @MainActor in self.downloadProgress[url] = value }
            }
            let elapsed = Date().timeIntervalSince(start)
            let sizeText = result.bytes >= 0 ? "\(result.bytes)字节" : "未知"
            if result.ok {
                laramgr.shared.logmsg(String(format: "[font-dl] %@ %@ %@ 成功 status=%d 耗时=%.1fs 大小=%@ url=%@",
                                             font.name, kind, line, result.status, elapsed, sizeText, urlString))
            } else {
                laramgr.shared.logmsg(String(format: "[font-dl] %@ %@ %@ 失败 status=%d 耗时=%.1fs 大小=%@ 原因=%@ url=%@",
                                             font.name, kind, line, result.status, elapsed, sizeText,
                                             result.reason ?? "未知", urlString))
            }
            return result.ok
        }
        var ok = FileManager.default.fileExists(atPath: localurl.path)
        if !ok {
            for urlString in AppConfig.lineFallbackURLs(for: font.url) {
                ok = await attempt(urlString, to: localurl, kind: "主字体")
                if ok { break }
            }
        }
        // 中文苹方槽文件一起下，缺了中文不生效。
        if ok, let pingfang = font.pingfang, let pfLocal,
           !FileManager.default.fileExists(atPath: pfLocal.path) {
            var pfOK = false
            for urlString in AppConfig.lineFallbackURLs(for: pingfang) {
                pfOK = await attempt(urlString, to: pfLocal, kind: "苹方")
                if pfOK { break }
            }
            ok = pfOK
        }
        if !ok {
            await MainActor.run {
                if let idx = repos.firstIndex(where: { $0.data?.name == repo.name }) {
                    repos[idx].error = "字体下载失败，检查网络后重试。"
                }
            }
        }
        return ok
    }

    private func fetchrepo(_ urlString: String) async throws -> fontrepodata {
        guard let repourl = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        let (repodata, _) = try await URLSession.shared.data(from: repourl)
        return try JSONDecoder().decode(fontrepodata.self, from: repodata)
    }
}


/// 带进度的字体下载：URLSessionDownloadDelegate 回报百分比。
private struct FontDownloadResult {
    let ok: Bool
    let status: Int
    let bytes: Int64
    let reason: String?
}

private final class FontDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<FontDownloadResult, Never>?
    private var destination: URL?
    private var onProgress: ((Double) -> Void)?
    private var session: URLSession?
    private var status: Int = 0
    private var bytes: Int64 = -1
    private var reason: String?

    static func download(from remote: URL, to local: URL,
                         onProgress: @escaping (Double) -> Void) async -> FontDownloadResult {
        let downloader = FontDownloader()
        return await withCheckedContinuation { continuation in
            downloader.continuation = continuation
            downloader.destination = local
            downloader.onProgress = onProgress
            let session = URLSession(configuration: .default, delegate: downloader, delegateQueue: nil)
            downloader.session = session
            session.downloadTask(with: remote).resume()
        }
    }

    private func finish(_ ok: Bool) {
        session?.finishTasksAndInvalidate()
        continuation?.resume(returning: FontDownloadResult(ok: ok, status: status, bytes: bytes, reason: reason))
        continuation = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        bytes = totalBytesWritten
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse { status = http.statusCode }
        if let size = try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber {
            bytes = size.int64Value
        }
        guard let destination else { reason = "无目标路径"; finish(false); return }
        if status != 0 && status != 200 {
            reason = "HTTP \(status)"
            finish(false)
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            finish(true)
        } catch {
            reason = "保存失败: \(error.localizedDescription)"
            finish(false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error {
            if let http = task.response as? HTTPURLResponse { status = http.statusCode }
            reason = error.localizedDescription
            finish(false)
        }
    }
}
