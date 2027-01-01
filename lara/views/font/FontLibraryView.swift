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
        // CJKSymbolsFallback 与 Keycaps 是字体组明确接入的槽位，
        // 不能被通用保护规则误拦；表情等仍拦截。
        if lower.hasSuffix("/cjksymbolsfallback.ttc") { return false }
        if lower.hasSuffix("/keycaps.ttc") { return false }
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
        let parent = ((target as NSString).deletingLastPathComponent as NSString)
            .lastPathComponent
        return docs.appendingPathComponent("Fonts", isDirectory: true)
            .appendingPathComponent("Originals", isDirectory: true)
            .appendingPathComponent("\(parent)-\((target as NSString).lastPathComponent)")
    }

    private static func legacyBackupURL(for target: String) -> URL {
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

    /// 事务回滚用：把应用前读到的原数据写回。
    static func overwriteData(mgr: laramgr, target: String, data: Data) -> Bool {
        if isBlockedTarget(target) { return false }
        let result = mgr.lara_overwritefile(target: target, data: data)
        if result.ok { lara_flush_font_caches() }
        return result.ok
    }

    static func restore(mgr: laramgr, target: String) -> (ok: Bool, message: String) {
        let backup = backupURL(for: target)
        let data = (try? Data(contentsOf: backup))
            ?? (try? Data(contentsOf: legacyBackupURL(for: target)))
        guard let data, !data.isEmpty else {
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

    /// 清键盘缓存：只删 com.apple.keyboards 目录内内容。
    /// 目录不存在视为无缓存；列目录或删除失败明确返回原因并记日志。
    static func clearKeyboardCache() -> (ok: Bool, message: String) {
        let dir = "/var/mobile/Library/Caches/com.apple.keyboards"
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir) else {
            laramgr.shared.logmsg("[font-keyboard] cache dir missing, nothing to clear")
            return (true, "键盘缓存目录不存在，无需清理。")
        }
        do {
            let items = try fm.contentsOfDirectory(atPath: dir)
            var failures: [String] = []
            for item in items {
                do {
                    try fm.removeItem(atPath: (dir as NSString).appendingPathComponent(item))
                } catch {
                    failures.append("\(item)：\(error.localizedDescription)")
                }
            }
            if failures.isEmpty {
                laramgr.shared.logmsg("[font-keyboard] cache cleared items=\(items.count)")
                return (true, "键盘缓存已清理。")
            }
            let message = "键盘缓存没清干净：\(failures.joined(separator: "；"))"
            laramgr.shared.logmsg("[font-keyboard] cache clear failed \(message)")
            return (false, message)
        } catch {
            let message = "键盘缓存目录读不了：\(error.localizedDescription)"
            laramgr.shared.logmsg("[font-keyboard] cache clear failed \(message)")
            return (false, message)
        }
    }

    /// 恢复原字体：英文、中文、锁屏、双电池（及旧版斜体/键盘/CJK
    /// 有备份的槽位）一起恢复；没有备份的槽位不乱写。
    /// 有备份的槽位一起恢复；没有备份的槽位不乱写。
    static func restoreAll(mgr: laramgr, primaryTarget: String) -> (ok: Bool, message: String) {
        var result = restore(mgr: mgr, target: primaryTarget)
        var targets = laramgr.pingfangfontpaths + [laramgr.fontpath]
            + laramgr.italicfontpaths + laramgr.lockfontpaths
            + laramgr.batteryfontpaths + laramgr.statusbarfontpaths
            + laramgr.keyboardfontpaths
            + laramgr.cjkfallbackfontpaths
        var seenTargets = Set<String>()
        targets = targets.filter { seenTargets.insert($0).inserted }
        targets.removeAll { $0 == primaryTarget }
        var keyboardRestored = result.ok
            && laramgr.keyboardfontpaths.contains(primaryTarget)
        for path in targets {
            let backup = backupURL(for: path)
            let legacy = legacyBackupURL(for: path)
            if FileManager.default.fileExists(atPath: backup.path)
                || FileManager.default.fileExists(atPath: legacy.path) {
                let r = restore(mgr: mgr, target: path)
                if r.ok, laramgr.keyboardfontpaths.contains(path) {
                    keyboardRestored = true
                }
                if r.ok && !result.ok { result = r }
            }
        }
        // 键盘跟英文走：恢复后清键盘缓存（旧键盘槽有备份同理）。
        // 缓存失败不掩盖恢复结果，但必须把原因告诉用户。
        _ = keyboardRestored
        if result.ok {
            let cache = clearKeyboardCache()
            if !cache.ok {
                result = (true, "\(result.message) 但\(cache.message) 键盘可能暂时还是旧样子，注销或重启后再看。")
            }
        }
        if result.ok {
            FontGroupStore.shared.clearApplied()
        }
        return result
    }
}

struct FontLibraryView: View {
    @ObservedObject var mgr: laramgr
    var goInit: () -> Void = {}
    @ObservedObject private var catalogStore = FontCatalogStore.shared
    @ObservedObject private var groupStore = FontGroupStore.shared
    @State private var showimporter = false
    @State private var customfonts: [importedfont] = load()
    @StateObject private var indexStore = FontSourceIndexStore()
    @State private var selectedTarget: styletarget = .standard
    @State private var applyingLocal: String?
    @State private var resultMessage: String?
    @State private var showAddManual = false
    @State private var manualURL = ""
    @State private var packages: [InstalledFontPackage] = FontPackageStore.loadAll()
    @State private var chinesePackageID: String? = FontPackageStore.chineseID
    @State private var latinPackageID: String? = FontPackageStore.latinID
    @State private var applyingPackageKey: String?
    @State private var importingPackage = false
    @State private var importKind: ImportKind = .package

    /// 本地导入两种：字体包 zip（推荐）/ 原始字体文件（兼容模式，手机现转）。
    private enum ImportKind {
        case package
        case rawFont
    }

    /// 字体包应用方式：整包 / 只换中文槽 / 只换英文数字槽。
    private enum PackageApplyMode: String {
        case whole
        case chinese
        case latin
    }

    var body: some View {
        NavigationStack { libraryBodyStage4 }
    }

    private var libraryBodyStage1: AnyView {
        AnyView(
            List {
                if !(mgr.dsready && mgr.vfsready && mgr.sbxready) {
                    Section {
                        Label("还没初始化，先到「初始化」页一键初始化，再回来选字体。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                }

                Section {
                    NavigationLink {
                        FontCatalogView(mgr: mgr)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "cloud.fill")
                                .foregroundColor(.blue)
                                .frame(width: 32, height: 32)
                                .background(Color.blue.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("字体库")
                                    .font(.headline)
                                Text(catalogEntrySubtitle)
                                    .font(.footnote)
                                    .foregroundColor(.primary.opacity(0.72))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 3)
                    }
                    NavigationLink {
                        LocalFontsView(mgr: mgr, goInit: goInit)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundColor(.green)
                                .frame(width: 32, height: 32)
                                .background(Color.green.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("本地字体")
                                    .font(.headline)
                                Text(groupStore.groups.isEmpty
                                     ? "还没有字体组"
                                     : "\(groupStore.groups.count) 个字体组 · 当前：\(groupStore.currentGroupName ?? "未应用")")
                                    .font(.footnote)
                                    .foregroundColor(.primary.opacity(0.72))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 3)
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
                        if result.ok {
                            FontPackageStore.clearSlotSelection()
                            chinesePackageID = nil
                            latinPackageID = nil
                        }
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
                                    .foregroundColor(.primary.opacity(0.72))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(font.name)
                                        .font(viewfontfile(path: font.path, size: 17))
                                    FontBadge(text: "原始字体 · 兼容模式（手机现转）", color: .orange)
                                }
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
                                    mgr.logmsg("[font-conv] local apply \(name) 原始字体兼容模式开始后台转换")
                                    Task.detached(priority: .userInitiated) {
                                        let converted = FontConverter.convert(sfui: url)
                                        await MainActor.run {
                                            let result: (ok: Bool, message: String)
                                            if target == .standard {
                                                result = FontOverwriteSafety.backupAndOverwriteDual(mgr: mgr, sfuiURL: converted.sfui, pingfangURL: converted.pingfang)
                                            } else {
                                                result = FontOverwriteSafety.backupAndOverwrite(mgr: mgr, target: target.path, sourceURL: converted.sfui)
                                            }
                                            applyingLocal = nil
                                            if result.ok {
                                                FontPackageStore.clearSlotSelection()
                                                chinesePackageID = nil
                                                latinPackageID = nil
                                                mgr.logmsg("font changed to \(name) (local raw)")
                                            } else { mgr.logmsg("font overwrite refused: \(result.message)") }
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
                        importKind = .rawFont
                        showimporter = true
                    } label: {
                        Label("本地导入原始字体（兼容模式）", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Text("本地原始字体（兼容模式）")
                } footer: {
                    Text("推荐用上面的本地字体组。原始字体（.ttf / .otf / .ttc）是兼容模式，应用时手机现转双槽位；「作用范围」只影响这里和恢复原字体。")
                        .foregroundColor(.primary.opacity(0.72))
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
                Section {
                    Color.clear.frame(height: 80)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        )
    }

    private var libraryBodyStage2: AnyView {
        AnyView(
            libraryBodyStage1
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
            .navigationTitle("字体库")
            .onAppear {
                reloadPackages()
            }
            .task {
                if catalogStore.items.isEmpty {
                    await catalogStore.refresh(autoMeasure: true)
                }
            }
        )
    }

    private var libraryBodyStage3: AnyView {
        AnyView(
            libraryBodyStage2
            .fileImporter(
                isPresented: $showimporter,
                allowedContentTypes: importKind == .package ? [.zip] : [.font],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let importurl = urls.first {
                    if importKind == .package {
                        importpackage(importurl)
                    } else {
                        importfont(importurl)
                    }
                }
            }
        )
    }

    private var libraryBodyStage4: AnyView {
        AnyView(
            libraryBodyStage3
            .alert("提示", isPresented: Binding(
                get: { resultMessage != nil },
                set: { if !$0 { resultMessage = nil } }
            )) {
                Button("好", role: .cancel) { resultMessage = nil }
            } message: {
                Text(resultMessage ?? "")
            }
        )
    }


    // MARK: - 字体包自由搭配

    private var catalogEntrySubtitle: String {
        if catalogStore.items.isEmpty {
            return "点进去加载可下载字体 · \(catalogStore.currentLineText)"
        }
        return "\(catalogStore.downloadableCount) 个可下载 · \(catalogStore.currentLineText)"
    }

    private var slotStatusText: String {
        func slotName(_ id: String?) -> String {
            guard let id else { return "原字体" }
            return packages.first { $0.id == id }?.name ?? "已删除的字体包"
        }
        return "当前中文：\(slotName(chinesePackageID)) · 英文数字：\(slotName(latinPackageID))"
    }

    /// 混搭状态（中文/英文数字不是同一款）时，一键恢复以中文那款整包为准；
    /// 中文那款已被删则用英文数字那款。
    private var mixedRestorePackage: InstalledFontPackage? {
        guard let chinesePackageID, let latinPackageID,
              chinesePackageID != latinPackageID else { return nil }
        return packages.first { $0.id == chinesePackageID }
            ?? packages.first { $0.id == latinPackageID }
    }

    private func reloadPackages() {
        packages = FontPackageStore.loadAll()
        chinesePackageID = FontPackageStore.chineseID
        latinPackageID = FontPackageStore.latinID
    }

    @ViewBuilder
    private func packageRow(_ package: InstalledFontPackage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(package.name)
                    .font(package.previewPath.map { viewfontfile(path: $0, size: 17) }
                          ?? .system(size: 17))
                FontBadge(text: package.sourceText, color: .green)
                if chinesePackageID == package.id, latinPackageID == package.id {
                    FontBadge(text: "当前整包", color: .blue)
                } else {
                    if chinesePackageID == package.id {
                        FontBadge(text: "当前中文", color: .blue)
                    }
                    if latinPackageID == package.id {
                        FontBadge(text: "当前英文数字", color: .blue)
                    }
                }
            }
            if let previewPath = package.previewPath {
                Text("松果字体全局预览 Aa 123")
                    .font(viewfontfile(path: previewPath, size: 15))
                    .foregroundColor(.primary.opacity(0.72))
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                packageApplyButton(package, mode: .whole, title: "整包应用", prominent: true)
                packageApplyButton(package, mode: .chinese, title: "只换中文", prominent: false)
                packageApplyButton(package, mode: .latin, title: "只换英文数字", prominent: false)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func packageApplyButton(_ package: InstalledFontPackage,
                                    mode: PackageApplyMode,
                                    title: String,
                                    prominent: Bool) -> some View {
        let key = "\(package.id)-\(mode.rawValue)"
        // borderedProminent / bordered 是两种样式类型，不能三目混用，分开写。
        if prominent {
            Button {
                applyPackage(package, mode: mode)
            } label: {
                packageApplyLabel(key: key, title: title)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(applyingPackageKey != nil)
        } else {
            Button {
                applyPackage(package, mode: mode)
            } label: {
                packageApplyLabel(key: key, title: title)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(applyingPackageKey != nil)
        }
    }

    @ViewBuilder
    private func packageApplyLabel(key: String, title: String) -> some View {
        if applyingPackageKey == key {
            HStack(spacing: 4) {
                ProgressView().scaleEffect(0.8)
                Text("应用中")
            }
        } else {
            Text(title)
        }
    }

    /// 字体包应用：整包双槽位一起换，或只换一个槽位自由搭配。
    /// 包内文件已预拆好，直接覆写，手机不再现转。
    private func applyPackage(_ package: InstalledFontPackage, mode: PackageApplyMode) {
        guard applyingPackageKey == nil else { return }
        if mode != .latin, FontOverwriteSafety.pingfangTarget(mgr) == nil {
            resultMessage = "中文槽位没找到，先确认已初始化完成，再回来应用。"
            return
        }
        applyingPackageKey = "\(package.id)-\(mode.rawValue)"
        mgr.logmsg("[font-pkg] apply \(mode.rawValue) \(package.name) id=\(package.id) 直接覆写，不现转")
        Task { @MainActor in
            await Task.yield()
            let result: (ok: Bool, message: String)
            switch mode {
            case .whole:
                result = FontOverwriteSafety.backupAndOverwriteDual(
                    mgr: mgr, sfuiURL: package.sfuiURL, pingfangURL: package.pingfangURL)
                if result.ok {
                    FontPackageStore.setChineseID(package.id)
                    FontPackageStore.setLatinID(package.id)
                }
            case .chinese:
                // 上面已确认中文槽位存在，这里再取一次防状态变化。
                if let target = FontOverwriteSafety.pingfangTarget(mgr) {
                    result = FontOverwriteSafety.backupAndOverwrite(
                        mgr: mgr, target: target, sourceURL: package.pingfangURL)
                } else {
                    result = (false, "中文槽位没找到，先确认已初始化完成，再回来应用。")
                }
                if result.ok { FontPackageStore.setChineseID(package.id) }
            case .latin:
                result = FontOverwriteSafety.backupAndOverwrite(
                    mgr: mgr, target: laramgr.fontpath, sourceURL: package.sfuiURL)
                if result.ok { FontPackageStore.setLatinID(package.id) }
            }
            applyingPackageKey = nil
            reloadPackages()
            if result.ok {
                mgr.logmsg("font package applied \(mode.rawValue) \(package.name)")
            } else {
                mgr.logmsg("font package overwrite refused: \(result.message)")
            }
            switch mode {
            case .whole:
                resultMessage = result.ok
                    ? "已整包应用「\(package.name)」，中文英文同一款，正在注销桌面生效。"
                    : result.message
            case .chinese:
                resultMessage = result.ok
                    ? "已把中文换成「\(package.name)」，正在注销桌面生效。"
                    : result.message
            case .latin:
                resultMessage = result.ok
                    ? "已把英文数字换成「\(package.name)」，正在注销桌面生效。"
                    : result.message
            }
            if result.ok { mgr.respring() }
        }
    }

    /// 本地导入字体包：只选一个 zip，解包校验后分槽位存储。
    func importpackage(_ url: URL) {
        guard !importingPackage else { return }
        importingPackage = true
        let fallbackName = url.deletingPathExtension().lastPathComponent
        Task.detached(priority: .userInitiated) {
            let installResult = Result {
                try FontPackageStore.install(zipURL: url,
                                             fallbackName: fallbackName,
                                             source: "local")
            }
            await MainActor.run {
                importingPackage = false
                switch installResult {
                case .success(let package):
                    reloadPackages()
                    mgr.logmsg("[font-pkg] local import ok \(package.name) id=\(package.id)")
                    resultMessage = "字体包「\(package.name)」已导入，点「整包应用」即可换上。"
                case .failure(let error):
                    let message = (error as? FontPackageError)?.message
                        ?? "字体包导入失败，换个包再试。"
                    mgr.logmsg("[font-pkg] local import failed: \(message)")
                    resultMessage = message
                }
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
    var id: String { downloadKey }
    let name: String
    /// 旧格式主字体地址（兼容老 fonts.json，应用时手机现转）。
    let url: String?
    let format: String?
    /// 预览小字体地址（几十 KB），未下载时先单独拉它渲染预览，
    /// 不用等整包/整字体下完。新旧格式都可填。
    let preview: String?
    /// 旧格式苹方槽文件地址（兼容字段，保留解码；旧格式应用走本地现转，不再单独下它）。
    let pingfang: String?
    /// 新格式字体包地址（fonts.json 字段名 package）：一款一 zip
    /// （manifest.json + SFUI.ttf + PingFangUI.ttc + preview.ttf），
    /// 电脑预拆好，下载解包直接应用，不现转。
    /// 属性名避开 Swift 上下文关键字 package，叫 packageURL。
    let packageURL: String?

    enum CodingKeys: String, CodingKey {
        case name, url, format, preview, pingfang
        case packageURL = "package"
    }

    /// package 字段旧版指向 zip 包，新版指向单个原字体文件；
    /// 按扩展名区分，单字体走本地生成 5 文件。
    var isPackage: Bool {
        guard let packageURL else { return false }
        return (packageURL as NSString).pathExtension.lowercased() == "zip"
    }
    /// 下载状态/进度用的唯一键，字体包优先。
    var downloadKey: String { packageURL ?? url ?? name }
}

/// 小徽标：字体包 / 旧格式 / 兼容模式等标注。
struct FontBadge: View {
    let text: String
    var color: Color = .primary.opacity(0.72)

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
    }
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
    @State private var installedPackage: InstalledFontPackage?

    private var downloading: Bool { repostore.downloading.contains(font.downloadKey) }
    private var progress: Double? { repostore.downloadProgress[font.downloadKey] }

    /// 名字渲染字体：旧格式已下载用完整字体；字体包和未下载时用云端单独加载的
    /// 预览小字体（包内 preview.ttf 是子集，可能缺字体名用字，不拿它渲染名字）。
    private func nameFont(localurl: URL?) -> Font {
        if downloaded, !font.isPackage, let localurl {
            return viewfontfile(path: localurl.path, size: 17)
        }
        return previewFont ?? .system(size: 17)
    }

    private func sampleFont(localurl: URL?) -> Font? {
        if let installedPackage, let previewPath = installedPackage.previewPath {
            return viewfontfile(path: previewPath, size: 15)
        }
        if downloaded, !font.isPackage, let localurl {
            return viewfontfile(path: localurl.path, size: 15)
        }
        return previewSampleFont
    }

    var body: some View {
        let localurl = localfonturl(repo: repo, font: font)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(font.name)
                        .font(nameFont(localurl: localurl))
                    if font.isPackage {
                        FontBadge(text: "字体包", color: .green)
                    } else {
                        FontBadge(text: "旧格式 · 手机转换", color: .orange)
                    }
                }
                if let sample = sampleFont(localurl: localurl) {
                    Text("松果字体全局预览 Aa 123")
                        .font(sample)
                        .foregroundColor(.primary.opacity(0.72))
                        .lineLimit(1)
                }
                if downloading {
                    if let progress {
                        ProgressView(value: progress)
                            .frame(maxWidth: 160)
                        Text("下载中 \(Int(progress * 100))%")
                            .font(.footnote).foregroundColor(.primary.opacity(0.72)).monospacedDigit()
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("下载中…").font(.footnote).foregroundColor(.primary.opacity(0.72))
                        }
                    }
                } else if applying {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.8)
                        Text(font.isPackage ? "应用中，请稍等…" : "转换字体中，请稍等…")
                            .font(.footnote).foregroundColor(.primary.opacity(0.72))
                    }
                } else if downloaded {
                    Label(font.isPackage ? "已下载字体包" : "已下载", systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundColor(.green)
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
                            Text(font.isPackage ? "应用中" : "转换中")
                        }
                    } else {
                        Text(font.isPackage ? "应用整包" : "应用")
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
        if font.isPackage {
            if let id = FontPackageStore.cloudPackageID(forKey: font.downloadKey),
               let package = FontPackageStore.package(id: id) {
                installedPackage = package
                downloaded = true
                return
            }
            // 不按同名兜底认领旧包：云端包换新地址（新版字体包）时
            // 必须重新下载，不能拿旧包冒充新版（v1.4.1 英文槽骨架修复）。
            installedPackage = nil
            downloaded = false
            return
        }
        guard let localurl = localfonturl(repo: repo, font: font),
              FileManager.default.fileExists(atPath: localurl.path) else {
            downloaded = false
            return
        }
        downloaded = true
    }

    /// 预览单独加载：云端 preview 小字体（几十 KB）先拉下来缓存，
    /// 没下载整包/整字体也能看到长什么样。缓存名带字体名防 preview.ttf 重名串位。
    @MainActor
    private func loadPreview() async {
        guard previewFont == nil,
              let preview = font.preview, let remote = URL(string: preview)
        else { return }
        if downloaded, !font.isPackage { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FontPreviews", isDirectory: true)
            .appendingPathComponent(sanitizefilename(repo.name), isDirectory: true)
        let local = dir.appendingPathComponent(
            sanitizefilename(font.name) + "-" + remote.lastPathComponent)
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
                resultMessage = font.isPackage
                    ? "字体包下载或解包失败，检查网络后重试；还不行看日志里的原因。"
                    : "字体下载失败，检查网络后重试。"
            }
        }
    }

    @MainActor
    private func apply() {
        guard !applying, downloaded else { return }
        if font.isPackage {
            applyPackage()
        } else {
            applyLegacy()
        }
    }

    /// 字体包整包应用：包内双槽位已预拆好，直接覆写，手机不再现转。
    @MainActor
    private func applyPackage() {
        refreshDownloaded()
        guard let package = installedPackage else {
            resultMessage = "字体包文件不见了，重新下载再试。"
            return
        }
        guard FontOverwriteSafety.pingfangTarget(mgr) != nil else {
            resultMessage = "中文槽位没找到，先确认已初始化完成，再回来应用。"
            return
        }
        applying = true
        let name = font.name
        mgr.logmsg("[font-pkg] apply whole \(name) id=\(package.id) 直接覆写双槽位，不现转")
        Task { @MainActor in
            await Task.yield()
            let result = FontOverwriteSafety.backupAndOverwriteDual(
                mgr: mgr, sfuiURL: package.sfuiURL, pingfangURL: package.pingfangURL)
            applying = false
            if result.ok {
                FontPackageStore.setChineseID(package.id)
                FontPackageStore.setLatinID(package.id)
                mgr.logmsg("font changed to \(name) (package whole)")
            } else {
                mgr.logmsg("font package overwrite refused: \(result.message)")
            }
            resultMessage = result.ok
                ? "已整包应用「\(name)」，中文英文同一款，正在注销桌面生效。"
                : result.message
            if result.ok { mgr.respring() }
        }
    }

    /// 旧格式兼容：老 fonts.json 只有 url，应用时手机现转双槽位。
    @MainActor
    private func applyLegacy() {
        guard let localurl = localfonturl(repo: repo, font: font) else {
            resultMessage = "字体文件不见了，重新下载再试。"
            return
        }
        applying = true
        let name = font.name
        // 转换放后台线程，界面显示「转换中」不卡；覆写回主线程做。
        mgr.logmsg("[font-conv] apply \(name) 旧格式开始后台转换")
        Task.detached(priority: .userInitiated) {
            let converted = FontConverter.convert(sfui: localurl)
            await MainActor.run {
                mgr.logmsg("[font-conv] apply \(name) sfui=\(converted.sfui.lastPathComponent) pingfang=\(converted.pingfang?.lastPathComponent ?? "nil")")
                let result = FontOverwriteSafety.backupAndOverwriteDual(mgr: mgr, sfuiURL: converted.sfui, pingfangURL: converted.pingfang)
                applying = false
                if result.ok {
                    FontPackageStore.clearSlotSelection()
                    mgr.logmsg("font changed to \(name) (legacy)")
                } else {
                    mgr.logmsg("font overwrite refused: \(result.message)")
                }
                resultMessage = result.ok ? "已换成「\(name)」，正在注销桌面生效。" : result.message
                if result.ok { mgr.respring() }
            }
        }
    }
}

private func localfonturl(repo: fontrepodata, font: fontrepofont) -> URL? {
    guard let urlString = font.url, let remoteurl = URL(string: urlString) else { return nil }
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let repoDir = docs.appendingPathComponent("FontRepos")
        .appendingPathComponent(sanitizefilename(repo.name))
    return repoDir.appendingPathComponent(remoteurl.lastPathComponent)
}

/// 云端字体包 zip 下载暂存路径（解包成功后删掉，只留分槽位文件）。
private func packageziplocalurl(repo: fontrepodata, font: fontrepofont) -> URL {
    FontPackageStore.downloadsDir.appendingPathComponent(
        sanitizefilename(repo.name + "-" + font.name) + ".zip")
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
            if font.isPackage {
                if let id = FontPackageStore.cloudPackageID(forKey: font.downloadKey),
                   FontPackageStore.isInstalled(id: id) {
                    continue
                }
            } else if let localurl = localfonturl(repo: repo, font: font),
                      FileManager.default.fileExists(atPath: localurl.path) {
                continue
            }
            await dlfont(font, repo: repo)
        }
    }

    /// 下载一款字体。新格式下 zip 解包分槽位存储；旧格式只下主字体，
    /// 应用时手机现转（兼容老 fonts.json）。
    @discardableResult
    func dlfont(_ font: fontrepofont, repo: fontrepodata) async -> Bool {
        if font.isPackage {
            return await dlpackage(font, repo: repo)
        }
        guard let urlString = font.url, URL(string: urlString) != nil,
              let localurl = localfonturl(repo: repo, font: font) else { return false }
        if FileManager.default.fileExists(atPath: localurl.path) { return true }
        let key = font.downloadKey
        await MainActor.run {
            downloading.insert(key)
            downloadProgress[key] = 0
        }
        defer {
            Task { @MainActor in
                downloading.remove(key)
                downloadProgress.removeValue(forKey: key)
            }
        }
        var ok = false
        for candidate in AppConfig.lineFallbackURLs(for: urlString) {
            ok = await attemptDownload(fontName: font.name, key: key,
                                       urlString: candidate, to: localurl, kind: "主字体(旧格式)")
            if ok { break }
        }
        if !ok { await markRepoError(repo: repo) }
        return ok
    }

    /// 下载字体包 zip -> 解包校验 -> 分槽位存储，成功删 zip。
    private func dlpackage(_ font: fontrepofont, repo: fontrepodata) async -> Bool {
        guard let packageString = font.packageURL, URL(string: packageString) != nil else {
            return false
        }
        if let id = FontPackageStore.cloudPackageID(forKey: font.downloadKey),
           FontPackageStore.isInstalled(id: id) {
            return true
        }
        let key = font.downloadKey
        let zipLocal = packageziplocalurl(repo: repo, font: font)
        await MainActor.run {
            downloading.insert(key)
            downloadProgress[key] = 0
        }
        defer {
            Task { @MainActor in
                downloading.remove(key)
                downloadProgress.removeValue(forKey: key)
            }
        }
        var downloadedZip = false
        for candidate in AppConfig.lineFallbackURLs(for: packageString) {
            downloadedZip = await attemptDownload(fontName: font.name, key: key,
                                                  urlString: candidate, to: zipLocal, kind: "字体包zip")
            if downloadedZip { break }
        }
        guard downloadedZip else {
            await markRepoError(repo: repo)
            return false
        }
        // 解包+校验放后台，不卡界面。
        let fallbackName = font.name
        let installResult = await Task.detached(priority: .userInitiated) {
            Result { try FontPackageStore.install(zipURL: zipLocal,
                                                  fallbackName: fallbackName,
                                                  source: "cloud") }
        }.value
        switch installResult {
        case .success(let package):
            FontPackageStore.setCloudPackageID(package.id, forKey: key)
            try? FileManager.default.removeItem(at: zipLocal)
            laramgr.shared.logmsg("[font-pkg] \(font.name) 解包完成 id=\(package.id) 双槽位已分开存")
            return true
        case .failure(let error):
            let message = (error as? FontPackageError)?.message ?? error.localizedDescription
            laramgr.shared.logmsg("[font-pkg] \(font.name) 解包失败: \(message)")
            await markRepoError(repo: repo)
            return false
        }
    }

    @MainActor
    private func markRepoError(repo: fontrepodata) {
        if let idx = repos.firstIndex(where: { $0.data?.name == repo.name }) {
            repos[idx].error = "字体下载失败，检查网络后重试。"
        }
    }

    /// 单次下载尝试：顺序 fallback 由调用方逐条试，每次都记日志
    /// （线路/地址/状态/耗时/大小，失败记原因），方便排查慢和失败。
    private func attemptDownload(fontName: String, key: String, urlString: String,
                                 to local: URL, kind: String) async -> Bool {
        guard let u = URL(string: urlString) else {
            laramgr.shared.logmsg("[font-dl] \(fontName) \(kind) 地址无效 url=\(urlString)")
            return false
        }
        let line = urlString.hasPrefix(AppConfig.dataPrimaryBase) ? "线路1(zy)"
            : urlString.hasPrefix(AppConfig.dataGitHubBase) ? "线路2(GitHub)" : "其他源"
        let start = Date()
        let result = await FontDownloader.download(from: u, to: local) { value in
            Task { @MainActor in self.downloadProgress[key] = value }
        }
        let elapsed = Date().timeIntervalSince(start)
        let sizeText = result.bytes >= 0 ? "\(result.bytes)字节" : "未知"
        if result.ok {
            laramgr.shared.logmsg(String(format: "[font-dl] %@ %@ %@ 成功 status=%d 耗时=%.1fs 大小=%@ url=%@",
                                         fontName, kind, line, result.status, elapsed, sizeText, urlString))
        } else {
            laramgr.shared.logmsg(String(format: "[font-dl] %@ %@ %@ 失败 status=%d 耗时=%.1fs 大小=%@ 原因=%@ url=%@",
                                         fontName, kind, line, result.status, elapsed, sizeText,
                                         result.reason ?? "未知", urlString))
        }
        return result.ok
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
