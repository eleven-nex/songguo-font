//
//  FontGroupStore.swift
//  松果字体：本地字体组统一数据层
//
//  云端下载、本地 zip、本地单字体最终都进字体组；
//  preview.ttf 只作云端预览，不进组内文件列表。
//

import Foundation
import Combine
import CryptoKit
import CoreText

enum FontFileCategory: String, Codable, CaseIterable, Identifiable {
    case chinese
    case latin
    case italic
    case lock
    case battery
    case statusBar
    case keyboard
    case cjkFallback
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chinese: return "中文"
        case .latin: return "英文数字符号"
        case .italic: return "斜体"
        case .lock: return "锁屏"
        case .battery: return "电池"
        case .statusBar: return "状态栏电池"
        case .keyboard: return "键盘"
        case .cjkFallback: return "日文 / CJK 符号回退"
        case .other: return "其他"
        }
    }

    var systemFilename: String? {
        switch self {
        case .chinese: return "PingFangUI.ttc"
        case .latin: return "SFUI.ttf"
        case .italic: return "SFUIItalic.ttf"
        case .lock: return "ADTNumeric.ttc"
        case .battery: return "SFUIRounded.ttf"
        case .statusBar: return "SFProRoundedStatusBar.ttf"
        case .keyboard: return "Keycaps.ttc"
        case .cjkFallback: return "CJKSymbolsFallback.ttc"
        case .other: return nil
        }
    }

    static func exact(filename: String) -> FontFileCategory? {
        allCases.first { $0.systemFilename == filename }
    }

    /// v1.5.8 照参考 App：只应用中文/英文/锁屏/双电池五文件。
    /// 键盘跟英文走（应用英文后清键盘缓存）；斜体/键盘/CJK 是
    /// 旧版文件，保留显示但不再应用。
    static let menuCategories: [FontFileCategory] = [
        .chinese, .latin, .lock, .battery, .statusBar
    ]

    var isLegacy: Bool {
        self == .keyboard || self == .italic || self == .cjkFallback
    }
}

enum FontFileOrigin: String, Codable {
    case manual
    case generated
    case cloud

    var title: String {
        switch self {
        case .manual: return "手动导入"
        case .generated: return "自动生成"
        case .cloud: return "云端下载"
        }
    }
}

struct FontGroupFile: Identifiable, Codable, Equatable {
    var id: String
    var filename: String
    var storedName: String
    var category: FontFileCategory
    var origin: FontFileOrigin
    var selected: Bool
    var scalePercent: Int
    var sourceName: String?
    var note: String?
}

struct FontGroup: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var files: [FontGroupFile]
    var previewStoredName: String?
    var cloudKey: String?
    var author: String?
    var createdAt: Date

    var visibleFiles: [FontGroupFile] {
        files.filter { $0.filename != "preview.ttf" }
    }

    func files(in category: FontFileCategory) -> [FontGroupFile] {
        visibleFiles.filter { $0.category == category }
    }

    func selectedFile(in category: FontFileCategory) -> FontGroupFile? {
        files(in: category).first { $0.selected }
    }

    var isComplete: Bool {
        FontFileCategory.menuCategories.allSatisfy {
            selectedFile(in: $0) != nil
        }
    }
}

struct FontImportItem {
    let filename: String
    let data: Data
}

enum FontImportDestination: Equatable {
    case newGroup(name: String)
    case existingGroup(id: String)
}

struct FontApplyOutcome {
    var ok: Bool
    var applied: [FontFileCategory]
    var untouched: [FontFileCategory]
    var skippedReasons: [String]
    var message: String
    var shouldPromptRespring: Bool
}

@MainActor
final class FontGroupStore: ObservableObject {
    static let shared = FontGroupStore()

    @Published private(set) var groups: [FontGroup] = []
    /// category rawValue -> "groupID|fileID"
    @Published private(set) var applied: [String: String] = [:]

    private let appliedKey = "songguo.fontGroups.applied.v1"
    private let migratedLegacyKey = "songguo.fontGroups.migratedLegacy.v1"

    private var rootDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        return docs.appendingPathComponent("FontGroups", isDirectory: true)
    }

    private var indexURL: URL {
        rootDir.appendingPathComponent("index.json")
    }

    private init() {
        applied = UserDefaults.standard.dictionary(forKey: appliedKey)
            as? [String: String] ?? [:]
        groups = loadGroups()
        migrateInstalledPackagesIfNeeded()
        pruneMissingFiles()
        refreshGeneratedFilesIfNeeded()
    }

    // MARK: - 查询

    func group(id: String) -> FontGroup? {
        groups.first { $0.id == id }
    }

    func group(forCloudKey key: String) -> FontGroup? {
        groups.first { group in
            guard let cloudKey = group.cloudKey else { return false }
            // v1.4.3 迁移组只存旧 downloadKey，新版 key 带源地址前缀。
            return cloudKey == key || key.hasSuffix("|" + cloudKey)
        }
    }

    func isDownloaded(cloudKey: String) -> Bool {
        group(forCloudKey: cloudKey) != nil
    }

    var currentGroupName: String? {
        // 优先用中文槽判断当前组，其次英文槽。
        for category in FontFileCategory.menuCategories {
            if let value = applied[category.rawValue],
               let groupID = value.split(separator: "|").first,
               let group = group(id: String(groupID)) {
                return group.name
            }
        }
        return nil
    }

    func isGroupCurrent(_ group: FontGroup) -> Bool {
        applied.values.contains { $0.hasPrefix(group.id + "|") }
    }

    func fileURL(group: FontGroup, file: FontGroupFile) -> URL {
        rootDir.appendingPathComponent(group.id, isDirectory: true)
            .appendingPathComponent(file.storedName)
    }

    func previewURL(group: FontGroup) -> URL? {
        if let previewStoredName = group.previewStoredName {
            let url = rootDir.appendingPathComponent(group.id, isDirectory: true)
                .appendingPathComponent(previewStoredName)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        for category in FontFileCategory.menuCategories {
            if let file = group.selectedFile(in: category)
                ?? group.files(in: category).first {
                return fileURL(group: group, file: file)
            }
        }
        return group.visibleFiles.first.map { fileURL(group: group, file: $0) }
    }

    // MARK: - 组管理

    @discardableResult
    func createGroup(name: String) -> FontGroup {
        let clean = cleanGroupName(name, fallback: "未命名字体组")
        let group = FontGroup(
            id: "group-" + UUID().uuidString,
            name: clean,
            files: [],
            previewStoredName: nil,
            cloudKey: nil,
            author: nil,
            createdAt: Date()
        )
        groups.append(group)
        save()
        return group
    }

    func rename(groupID: String, name: String) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].name = cleanGroupName(name, fallback: groups[index].name)
        save()
    }

    func delete(groupID: String) {
        guard let group = group(id: groupID) else { return }
        if groupID.hasPrefix("legacy-package-") {
            var migrated = Set(UserDefaults.standard.stringArray(
                forKey: migratedLegacyKey) ?? [])
            migrated.insert(String(groupID.dropFirst("legacy-package-".count)))
            UserDefaults.standard.set(Array(migrated), forKey: migratedLegacyKey)
        }
        try? FileManager.default.removeItem(
            at: rootDir.appendingPathComponent(group.id, isDirectory: true))
        groups.removeAll { $0.id == groupID }
        applied = applied.filter { !$0.value.hasPrefix(groupID + "|") }
        saveApplied()
        save()
        laramgr.shared.logmsg("[font-group] deleted \(group.name) id=\(group.id)")
    }

    func deleteFile(groupID: String, fileID: String) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let file = groups[groupIndex].files.first(where: { $0.id == fileID })
        else { return }
        try? FileManager.default.removeItem(
            at: fileURL(group: groups[groupIndex], file: file))
        groups[groupIndex].files.removeAll { $0.id == fileID }
        // 删掉已勾选文件后，同类别只剩一个时自动勾上，避免组不可用。
        let remaining = groups[groupIndex].files(in: file.category)
        if file.selected, remaining.count == 1,
           let remainingID = remaining.first?.id,
           let fileIndex = groups[groupIndex].files.firstIndex(where: { $0.id == remainingID }) {
            groups[groupIndex].files[fileIndex].selected = true
        }
        save()
    }

    func setSelected(groupID: String, fileID: String, selected: Bool) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }),
              let fileIndex = groups[groupIndex].files.firstIndex(where: { $0.id == fileID })
        else { return }
        let file = groups[groupIndex].files[fileIndex]
        // 旧版键盘/斜体/CJK 只保留显示，不再勾选应用。
        if file.category.isLegacy { return }
        let category = file.category
        if selected, category != .other {
            for index in groups[groupIndex].files.indices
            where groups[groupIndex].files[index].category == category {
                groups[groupIndex].files[index].selected = false
            }
        }
        groups[groupIndex].files[fileIndex].selected = selected
        // 双电池同勾同取消：勾电池自动勾同来源状态栏电池，反之亦然。
        if category == .battery || category == .statusBar {
            let pair: FontFileCategory = category == .battery ? .statusBar : .battery
            let pairFiles = groups[groupIndex].files.indices.filter {
                groups[groupIndex].files[$0].category == pair
            }
            if selected {
                let match = pairFiles.first {
                    groups[groupIndex].files[$0].sourceName == file.sourceName
                } ?? pairFiles.first
                for index in pairFiles {
                    groups[groupIndex].files[index].selected = index == match
                }
            } else {
                for index in pairFiles {
                    groups[groupIndex].files[index].selected = false
                }
            }
        }
        save()
    }

    func setScale(groupID: String, fileID: String?, percent: Int) {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let clamped = min(120, max(80, percent))
        if let fileID {
            guard let fileIndex = groups[groupIndex].files.firstIndex(where: { $0.id == fileID })
            else { return }
            groups[groupIndex].files[fileIndex].scalePercent = clamped
        } else {
            for index in groups[groupIndex].files.indices {
                groups[groupIndex].files[index].scalePercent = clamped
            }
        }
        save()
    }

    nonisolated func clearApplied() {
        Task { @MainActor in
            applied = [:]
            saveApplied()
            objectWillChange.send()
        }
    }

    // MARK: - 导入冲突

    func conflicts(items: [FontImportItem],
                   destination: FontImportDestination) -> [String] {
        guard case .existingGroup(let groupID) = destination,
              let group = group(id: groupID) else { return [] }
        let existing = Set(group.visibleFiles
            .filter { $0.origin != .generated }
            .map(\.filename))
        return items.map(\.filename).filter { existing.contains($0) }
    }

    // MARK: - 导入

    func importItems(_ items: [FontImportItem],
                     destination: FontImportDestination,
                     replaceConflicts: Bool) async throws -> FontGroup {
        let groupID: String
        switch destination {
        case .newGroup(let name):
            groupID = createGroup(name: name).id
        case .existingGroup(let id):
            guard group(id: id) != nil else {
                throw FontPackageError(message: "字体组不见了，重新选择再导入。")
            }
            groupID = id
        }
        do {
            let processed = try await Task.detached(priority: .userInitiated) {
                try Self.process(items: items)
            }.value
            if !replaceConflicts {
                let conflicts = importConflicts(processed: processed,
                                                groupID: groupID)
                if !conflicts.isEmpty {
                    throw FontPackageError(
                        message: "CONFLICT:" + conflicts.joined(separator: "、"))
                }
            }
            return try install(processed: processed,
                               groupID: groupID,
                               replaceConflicts: replaceConflicts,
                               fillMissing: true)
        } catch {
            // 新建组导入失败不留空组。
            if case .newGroup = destination,
               group(id: groupID)?.files.isEmpty == true {
                delete(groupID: groupID)
            }
            throw error
        }
    }

    func importZip(url: URL,
                   destination: FontImportDestination?,
                   fallbackName: String,
                   replaceConflicts: Bool,
                   cloudKey: String? = nil,
                   author: String? = nil,
                   directCloudPackage: Bool = false) async throws -> FontGroup {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw FontPackageError(message: "字体包文件读不了，重新选择再试。")
        }
        return try await importZipData(
            data,
            destination: destination,
            fallbackName: fallbackName,
            replaceConflicts: replaceConflicts,
            cloudKey: cloudKey,
            author: author,
            directCloudPackage: directCloudPackage
        )
    }

    func importZipData(_ data: Data,
                       destination: FontImportDestination?,
                       fallbackName: String,
                       replaceConflicts: Bool,
                       cloudKey: String? = nil,
                       author: String? = nil,
                       directCloudPackage: Bool = false) async throws -> FontGroup {
        guard data.count <= 96 * 1024 * 1024 else {
            throw FontPackageError(message: "字体包太大了，换正常字体包再试。")
        }
        let entries = try ZipReader.entries(data)
        var manifestName: String?
        if let manifestData = entries["manifest.json"],
           let manifest = try? JSONDecoder().decode(FontPackageManifest.self,
                                                    from: manifestData) {
            manifestName = manifest.displayNameZh
            if directCloudPackage {
                try validateCloudManifest(manifest, entries: entries)
            }
        }
        let previewData = entries["preview.ttf"]
        let fontItems = entries
            .filter { name, _ in
                ["ttf", "otf", "ttc"].contains(
                    (name as NSString).pathExtension.lowercased())
                    && name != "preview.ttf"
            }
            .map { FontImportItem(filename: $0.key, data: $0.value) }
            .sorted { $0.filename < $1.filename }
        guard !fontItems.isEmpty else {
            throw FontPackageError(message: "字体包里没有字体文件。")
        }

        let resolvedDestination: FontImportDestination
        if let destination {
            resolvedDestination = destination
        } else if let cloudKey, let existing = group(forCloudKey: cloudKey) {
            resolvedDestination = .existingGroup(id: existing.id)
        } else {
            resolvedDestination = .newGroup(
                name: manifestName ?? fallbackName)
        }

        let group: FontGroup
        if directCloudPackage {
            group = try await importDirectItems(
                fontItems,
                destination: resolvedDestination,
                replaceExistingGroupFiles: cloudKey != nil)
        } else {
            group = try await importItems(
                fontItems,
                destination: resolvedDestination,
                replaceConflicts: replaceConflicts)
        }

        guard let index = groups.firstIndex(where: { $0.id == group.id }) else {
            return group
        }
        if let cloudKey { groups[index].cloudKey = cloudKey }
        if let author { groups[index].author = author }
        if destination == nil, let manifestName, !manifestName.isEmpty {
            groups[index].name = manifestName
        }
        if let previewData {
            let storedName = "preview-\(UUID().uuidString).ttf"
            let url = rootDir.appendingPathComponent(group.id, isDirectory: true)
                .appendingPathComponent(storedName)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            if (try? previewData.write(to: url, options: .atomic)) != nil {
                if let old = groups[index].previewStoredName {
                    try? FileManager.default.removeItem(
                        at: rootDir.appendingPathComponent(group.id, isDirectory: true)
                            .appendingPathComponent(old))
                }
                groups[index].previewStoredName = storedName
            }
        }
        save()
        return groups[index]
    }

    /// 云端旧格式单字体：下载后按本地导入逻辑转换补齐进组。
    func importDownloadedFont(data: Data,
                              filename: String,
                              displayName: String,
                              cloudKey: String,
                              author: String) async throws -> FontGroup {
        let destination: FontImportDestination
        if let existing = group(forCloudKey: cloudKey) {
            destination = .existingGroup(id: existing.id)
        } else {
            destination = .newGroup(name: displayName)
        }
        let isNewGroup: Bool
        if case .newGroup = destination { isNewGroup = true } else { isNewGroup = false }
        let group = try await importItems(
            [FontImportItem(filename: filename, data: data)],
            destination: destination,
            replaceConflicts: true)
        // 单字体本地生成 5 文件：中文没生成出来就是失败（如 CFF OTF
        // 转不了），明确报错，不把坏文件当已下载。
        guard group.selectedFile(in: .chinese) != nil else {
            let reason = group.visibleFiles.first { $0.category == .other }?.note
                ?? "这个字体生成不了中文文件，未导入。"
            if isNewGroup { delete(groupID: group.id) }
            throw FontPackageError(message: reason)
        }
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else {
            return group
        }
        groups[index].cloudKey = cloudKey
        groups[index].author = author
        groups[index].name = displayName
        save()
        return groups[index]
    }

    private func importDirectItems(_ items: [FontImportItem],
                                   destination: FontImportDestination,
                                   replaceExistingGroupFiles: Bool) async throws -> FontGroup {
        let processed = items.map { item -> ProcessedFontFile in
            if let category = FontFileCategory.exact(filename: item.filename) {
                return ProcessedFontFile(
                    filename: item.filename,
                    data: item.data,
                    category: category,
                    origin: .cloud,
                    sourceName: nil,
                    note: nil
                )
            }
            return ProcessedFontFile(
                filename: item.filename,
                data: item.data,
                category: .other,
                origin: .cloud,
                sourceName: nil,
                note: Self.legacyUnsupportedReason(filename: item.filename)
                    ?? "文件名不是系统字体名，未找到匹配的系统字体路径，不会应用。"
            )
        }
        guard processed.contains(where: { $0.category != .other }) else {
            throw FontPackageError(message: "云端字体包里没有可用的系统字体文件。")
        }
        let groupID: String
        switch destination {
        case .newGroup(let name):
            groupID = createGroup(name: name).id
        case .existingGroup(let id):
            groupID = id
        }
        if replaceExistingGroupFiles,
           let index = groups.firstIndex(where: { $0.id == groupID }) {
            for file in groups[index].files {
                try? FileManager.default.removeItem(
                    at: fileURL(group: groups[index], file: file))
            }
            groups[index].files = []
            save()
        }
        return try install(processed: processed,
                           groupID: groupID,
                           replaceConflicts: true,
                           fillMissing: false)
    }

    // MARK: - 导入处理（参考 App 行为）

    private struct ProcessedFontFile {
        var filename: String
        var data: Data
        var category: FontFileCategory
        var origin: FontFileOrigin
        var sourceName: String?
        var note: String?
    }

    private nonisolated static func process(items: [FontImportItem]) throws -> [ProcessedFontFile] {
        var result: [ProcessedFontFile] = []
        for item in items where item.filename != "preview.ttf" {
            let ext = (item.filename as NSString).pathExtension.lowercased()
            guard ["ttf", "otf", "ttc"].contains(ext) else {
                result.append(ProcessedFontFile(
                    filename: item.filename,
                    data: item.data,
                    category: .other,
                    origin: .manual,
                    sourceName: nil,
                    note: "不是 ttf、otf 或 ttc 字体文件，未找到匹配的系统字体路径。"
                ))
                continue
            }

            if let category = FontFileCategory.exact(filename: item.filename) {
                if category == .chinese {
                    // 直接导入 PingFangUI.ttc 也修复结构；修复失败保留原文件并说明。
                    if let repaired = FontConverter.repairPingFangUI(item.data) {
                        result.append(ProcessedFontFile(
                            filename: item.filename,
                            data: repaired,
                            category: .chinese,
                            origin: .manual,
                            sourceName: nil,
                            note: repaired == item.data ? nil : "已修复 PingFangUI 结构。"
                        ))
                    } else {
                        result.append(ProcessedFontFile(
                            filename: item.filename,
                            data: item.data,
                            category: .chinese,
                            origin: .manual,
                            sourceName: nil,
                            note: "PingFangUI 结构修复失败，保留原文件，应用可能不生效。"
                        ))
                    }
                } else {
                    result.append(ProcessedFontFile(
                        filename: item.filename,
                        data: item.data,
                        category: category,
                        origin: .manual,
                        sourceName: nil,
                        note: nil
                    ))
                }
                continue
            }

            if item.filename == "PingFang.ttc" {
                if let converted = FontConverter.makePingFangUI(from: item.data) {
                    result.append(ProcessedFontFile(
                        filename: "PingFangUI.ttc",
                        data: converted,
                        category: .chinese,
                        origin: .generated,
                        sourceName: item.filename,
                        note: "由旧版 PingFang.ttc 转换。"
                    ))
                } else {
                    result.append(otherFile(
                        item,
                        reason: "旧版 PingFang.ttc 转换失败，未找到可用的系统字体路径。"))
                }
                continue
            }

            if let reason = legacyUnsupportedReason(filename: item.filename) {
                result.append(otherFile(item, reason: reason))
                continue
            }

            if FontConverter.isSpecialPurposeFilename(item.filename) {
                result.append(otherFile(
                    item,
                    reason: "这是特殊用途成品，但文件名不是系统字体名，未找到匹配的系统字体路径。改成 SFUI.ttf、ADTNumeric.ttc、SFUIRounded.ttf、SFProRoundedStatusBar.ttf 等系统字体文件名后再导入。"))
                continue
            }

            if FontConverter.isCFF(item.data) {
                result.append(otherFile(
                    item,
                    reason: "这是 CFF 结构的 OTF 字体，本地转不了中文文件，未导入。换 TTF 版或处理好的字体包再试。"))
                continue
            }

            if FontConverter.hasChineseCoverage(item.data) {
                if let converted = FontConverter.makePingFangUI(from: item.data) {
                    result.append(ProcessedFontFile(
                        filename: "PingFangUI.ttc",
                        data: converted,
                        category: .chinese,
                        origin: .generated,
                        sourceName: item.filename,
                        note: "由普通中文字体转换。"
                    ))
                    // 同一来源同时生成英文槽；锁屏、双电池在 install
                    // 阶段按组内缺项补齐，避免覆盖手动成品。
                    if let latin = FontConverter.makeSFUI(from: item.data) {
                        result.append(ProcessedFontFile(
                            filename: "SFUI.ttf",
                            data: latin,
                            category: .latin,
                            origin: .generated,
                            sourceName: item.filename,
                            note: "由同一中文字体生成。"
                        ))
                    }
                } else {
                    result.append(otherFile(
                        item,
                        reason: "有中文覆盖，但转换失败，未找到可用的系统字体路径。换处理好的字体文件再试。"))
                }
                continue
            }

            result.append(otherFile(
                item,
                reason: "没有足够中文覆盖，也不是系统字体文件名，未找到匹配的系统字体路径。"))
        }
        if result.isEmpty {
            throw FontPackageError(message: "没有可导入的字体文件。")
        }
        return result
    }

    private nonisolated static func otherFile(_ item: FontImportItem,
                                              reason: String) -> ProcessedFontFile {
        ProcessedFontFile(
            filename: item.filename,
            data: item.data,
            category: .other,
            origin: .manual,
            sourceName: nil,
            note: reason
        )
    }

    /// 老越狱/巨魔包文件识别：本轮不新增这些槽位，
    /// 但必须说明是什么、为什么暂不支持，不能只标“其他”。
    private nonisolated static func legacyUnsupportedReason(filename: String) -> String? {
        let lower = filename.lowercased()
        if filename == "SFUISoft.ttc" {
            return "这是老系统锁屏字体 SFUISoft.ttc，与松果现在的锁屏槽 ADTNumeric.ttc 不是一回事，暂不支持，不能改名冒充新锁屏。"
        }
        if filename == "KeycapsPad.ttc" {
            return "这是 iPad 键盘字体 KeycapsPad.ttc；键盘跟英文走，不再单独换键盘文件，未应用。"
        }
        if filename == "PhoneKeyCaps.ttf" || filename == "PhonepadTwo.ttf" {
            return "这是老系统电话键盘字体 \(filename)；键盘跟英文走，不再单独换键盘文件，未应用。"
        }
        if lower.contains("applecoloremoji") || lower.contains("applecoreemoji") {
            return "这是 Emoji 表情字体 \(filename)；松果暂不支持 Emoji 槽，不会应用，避免表情显示异常。"
        }
        return nil
    }

    private func importConflicts(processed: [ProcessedFontFile],
                                 groupID: String) -> [String] {
        var conflicts: [String] = []
        var seen: [String: ProcessedFontFile] = [:]
        for item in processed {
            if let previous = seen[item.filename] {
                let sameGeneratedSource = previous.origin == .generated
                    && item.origin == .generated
                    && previous.sourceName == item.sourceName
                    && previous.category == item.category
                if !sameGeneratedSource, !conflicts.contains(item.filename) {
                    conflicts.append(item.filename)
                }
            } else {
                seen[item.filename] = item
            }
        }
        guard let group = group(id: groupID) else { return conflicts }
        for item in processed {
            let existing = group.visibleFiles.filter {
                $0.filename == item.filename
            }
            let onlySameGeneratedSource = !existing.isEmpty && existing.allSatisfy {
                $0.origin == .generated
                    && item.origin == .generated
                    && $0.sourceName == item.sourceName
                    && $0.category == item.category
            }
            if !existing.isEmpty, !onlySameGeneratedSource,
               !conflicts.contains(item.filename) {
                conflicts.append(item.filename)
            }
        }
        return conflicts
    }

    private func install(processed: [ProcessedFontFile],
                         groupID: String,
                         replaceConflicts: Bool,
                         fillMissing: Bool) throws -> FontGroup {
        guard let groupIndex = groups.firstIndex(where: { $0.id == groupID }) else {
            throw FontPackageError(message: "字体组不见了，重新导入再试。")
        }
        let fm = FileManager.default
        let dir = rootDir.appendingPathComponent(groupID, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if replaceConflicts {
            let incomingNames = Set(processed.map(\.filename))
            let oldFiles = groups[groupIndex].files.filter {
                incomingNames.contains($0.filename)
            }
            for file in oldFiles {
                try? fm.removeItem(at: fileURL(group: groups[groupIndex], file: file))
            }
            groups[groupIndex].files.removeAll {
                incomingNames.contains($0.filename)
            }
        }

        var deduped: [ProcessedFontFile] = []
        for item in processed {
            if let index = deduped.firstIndex(where: {
                $0.filename == item.filename
            }) {
                // 同名只留一个：手动成品优先，其余后导入的替换先导入的。
                if deduped[index].origin == .generated
                    || item.origin != .generated {
                    deduped[index] = item
                }
            } else {
                deduped.append(item)
            }
        }
        for item in deduped {
            // 手动成品优先：手动文件进来后，删掉同类别自动生成文件。
            if item.origin != .generated, item.category != .other {
                let generated = groups[groupIndex].files.filter {
                    $0.category == item.category && $0.origin == .generated
                }
                for file in generated {
                    try? fm.removeItem(at: fileURL(group: groups[groupIndex], file: file))
                }
                groups[groupIndex].files.removeAll {
                    $0.category == item.category && $0.origin == .generated
                }
            }
            // 自动生成不得顶替已有手动成品。
            if item.origin == .generated,
               groups[groupIndex].files.contains(where: {
                   $0.category == item.category && $0.origin != .generated
               }) {
                continue
            }
            // 同一来源重复导入时替换旧生成文件，避免越堆越多。
            if item.origin == .generated, let sourceName = item.sourceName {
                let old = groups[groupIndex].files.filter {
                    $0.origin == .generated
                        && $0.category == item.category
                        && $0.sourceName == sourceName
                }
                for file in old {
                    try? fm.removeItem(at: fileURL(group: groups[groupIndex], file: file))
                }
                groups[groupIndex].files.removeAll {
                    $0.origin == .generated
                        && $0.category == item.category
                        && $0.sourceName == sourceName
                }
            }

            let fileID = UUID().uuidString
            let storedName = "\(fileID)-\(item.filename)"
            let url = dir.appendingPathComponent(storedName)
            try item.data.write(to: url, options: .atomic)
            let hasSelected = groups[groupIndex].files.contains {
                $0.category == item.category && $0.selected
            }
            groups[groupIndex].files.append(FontGroupFile(
                id: fileID,
                filename: item.filename,
                storedName: storedName,
                category: item.category,
                origin: item.origin,
                selected: item.category != .other && !hasSelected,
                scalePercent: 100,
                sourceName: item.sourceName,
                note: item.note
            ))
        }

        if fillMissing {
            fillMissingGeneratedFiles(groupIndex: groupIndex)
        }
        normalizeSelection(groupIndex: groupIndex)
        save()
        laramgr.shared.logmsg(
            "[font-group] import ok group=\(groups[groupIndex].name) files=\(groups[groupIndex].visibleFiles.count)")
        return groups[groupIndex]
    }

    /// 组里有中文来源、缺英文/锁屏/双电池时自动补齐（共 5 文件）；
    /// 已有手动成品的类别绝不生成覆盖，旧来源生成文件会更新。
    private func fillMissingGeneratedFiles(groupIndex: Int,
                                           forceRegenerate: Bool = false) {
        let group = groups[groupIndex]
        guard let chinese = group.selectedFile(in: .chinese)
                ?? group.files(in: .chinese).first,
              let chineseData = try? Data(contentsOf: fileURL(group: group, file: chinese))
        else { return }
        let sourceName = chinese.sourceName ?? chinese.filename
        let dir = rootDir.appendingPathComponent(group.id, isDirectory: true)
        let categories: [(FontFileCategory, String)] = [
            (.latin, "SFUI.ttf"),
            (.lock, "ADTNumeric.ttc"),
            (.battery, "SFUIRounded.ttf"),
            (.statusBar, "SFProRoundedStatusBar.ttf")
        ]
        for (category, filename) in categories {
            let existing = groups[groupIndex].files(in: category)
            if existing.contains(where: { $0.origin != .generated }) { continue }
            let stale = existing.filter {
                $0.origin == .generated
                    && (forceRegenerate || $0.sourceName != sourceName)
            }
            if !forceRegenerate, existing.contains(where: {
                $0.origin == .generated && $0.sourceName == sourceName
            }) { continue }
            let data: Data?
            switch category {
            case .latin:
                data = FontConverter.makeSFUI(from: chineseData)
            case .lock:
                data = FontConverter.makeLockTTC(from: chineseData)
            case .battery, .statusBar:
                data = FontConverter.makeBatteryFont(from: chineseData)
            default:
                data = nil
            }
            guard let data else { continue }
            for file in stale {
                try? FileManager.default.removeItem(
                    at: fileURL(group: groups[groupIndex], file: file))
            }
            groups[groupIndex].files.removeAll {
                stale.map(\.id).contains($0.id)
            }
            let fileID = UUID().uuidString
            let storedName = "\(fileID)-\(filename)"
            let url = dir.appendingPathComponent(storedName)
            guard (try? data.write(to: url, options: .atomic)) != nil else { continue }
            groups[groupIndex].files.append(FontGroupFile(
                id: fileID,
                filename: filename,
                storedName: storedName,
                category: category,
                origin: .generated,
                selected: true,
                scalePercent: 100,
                sourceName: sourceName,
                note: "组里缺少\(category.title)字体，已由同一字体来源自动补齐。"
            ))
        }
    }

    /// v1.5.8 升级：旧组缺状态栏电池、或英文/锁屏/电池还是旧版
    /// 全量生成文件时，按中文来源重做拉丁子集 5 文件；
    /// 手动成品不碰，旧键盘/斜体文件保留标旧版。
    private func refreshGeneratedFilesIfNeeded() {
        var changed = false
        for groupIndex in groups.indices {
            let group = groups[groupIndex]
            guard group.selectedFile(in: .chinese) != nil
                    || !group.files(in: .chinese).isEmpty else { continue }
            let missingStatusBar = group.files(in: .statusBar).isEmpty
            // 旧版生成文件是全量大文件（>1.5MB），新版拉丁子集
            // 只有几百 KB；只在还是大文件时重做，避免每次启动重生成。
            let hasGenerated = group.visibleFiles.contains { file in
                guard file.origin == .generated,
                      [.latin, .lock, .battery].contains(file.category)
                else { return false }
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: fileURL(group: group, file: file).path)[.size]
                    as? NSNumber)?.intValue ?? 0
                return size > 1_500_000
            }
            let legacySelected = group.visibleFiles.contains {
                $0.category.isLegacy && $0.selected
            }
            guard missingStatusBar || hasGenerated || legacySelected
            else { continue }
            if missingStatusBar || hasGenerated {
                fillMissingGeneratedFiles(groupIndex: groupIndex,
                                          forceRegenerate: true)
            }
            normalizeSelection(groupIndex: groupIndex)
            changed = true
        }
        if changed {
            save()
            laramgr.shared.logmsg(
                "[font-group] v1.5.8 refreshed generated files groups=\(groups.count)")
        }
    }

    private func normalizeSelection(groupIndex: Int) {
        // 旧版文件保留不删，但取消勾选、不再应用。
        for index in groups[groupIndex].files.indices
        where groups[groupIndex].files[index].category.isLegacy {
            groups[groupIndex].files[index].selected = false
            if groups[groupIndex].files[index].note == nil {
                groups[groupIndex].files[index].note = "旧版文件，不再应用（键盘跟英文走）。"
            }
        }
        for category in FontFileCategory.menuCategories {
            let indices = groups[groupIndex].files.indices.filter {
                groups[groupIndex].files[$0].category == category
            }
            guard !indices.isEmpty else { continue }
            let selected = indices.filter {
                groups[groupIndex].files[$0].selected
            }
            if selected.isEmpty {
                // 手动成品优先勾选。
                let preferred = indices.first {
                    groups[groupIndex].files[$0].origin != .generated
                } ?? indices[0]
                groups[groupIndex].files[preferred].selected = true
            } else if selected.count > 1 {
                for index in selected.dropFirst() {
                    groups[groupIndex].files[index].selected = false
                }
            }
        }
    }

    private func validateCloudManifest(_ manifest: FontPackageManifest,
                                       entries: [String: Data]) throws {
        if let kind = manifest.kind, !kind.lowercased().contains("songguo") {
            throw FontPackageError(message: "这不是松果字体包，换正确的字体包再试。")
        }
        if let schema = manifest.schemaVersion, schema > 1 {
            throw FontPackageError(message: "字体包版本太新，先把松果字体升级到最新版再导入。")
        }
        if let files = manifest.files {
            for (name, info) in files {
                guard let data = entries[name] else { continue }
                if let size = info.sizeBytes, size != data.count {
                    throw FontPackageError(message: "字体包校验没通过（\(name) 大小对不上），重新下载再试。")
                }
                if let sha = info.sha256,
                   sha.lowercased() != Self.sha256Hex(data) {
                    throw FontPackageError(message: "字体包校验没通过（\(name) 哈希对不上），重新下载再试。")
                }
            }
        }
    }

    private nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 应用

    /// 列表「应用字体组」与详情勾选应用走同一条路径：
    /// wholeGroup=true 时每类只有一个文件就自动勾上再整组应用；
    /// wholeGroup=false 时只应用详情里勾选的。单类应用同理。
    func apply(groupID: String,
               category: FontFileCategory?,
               wholeGroup: Bool = false,
               mgr: laramgr) -> FontApplyOutcome {
        guard let existingGroup = group(id: groupID) else {
            return FontApplyOutcome(
                ok: false, applied: [], untouched: FontFileCategory.menuCategories,
                skippedReasons: [], message: "字体组不见了，重新导入再试。",
                shouldPromptRespring: false)
        }
        guard mgr.dsready && mgr.vfsready && mgr.sbxready else {
            return FontApplyOutcome(
                ok: false, applied: [], untouched: FontFileCategory.menuCategories,
                skippedReasons: [], message: "还没初始化，先到「初始化」页一键初始化。",
                shouldPromptRespring: false)
        }

        if wholeGroup, category == nil,
           let groupIndex = groups.firstIndex(where: { $0.id == groupID }) {
            var changed = false
            for menuCategory in FontFileCategory.menuCategories {
                let files = groups[groupIndex].files(in: menuCategory)
                if files.count == 1,
                   groups[groupIndex].selectedFile(in: menuCategory) == nil,
                   let only = files.first,
                   let fileIndex = groups[groupIndex].files.firstIndex(
                    where: { $0.id == only.id }) {
                    groups[groupIndex].files[fileIndex].selected = true
                    changed = true
                }
            }
            if changed { save() }
        }
        let group = group(id: groupID) ?? existingGroup
        laramgr.shared.logmsg(
            "[font-group] apply start group=\(group.name) wholeGroup=\(wholeGroup) category=\(category?.rawValue ?? "all") selected=\(group.visibleFiles.filter(\.selected).map { $0.category.rawValue }.joined(separator: ","))")

        let categories: [FontFileCategory]
        if let category {
            categories = [category]
        } else {
            categories = FontFileCategory.menuCategories
        }

        var plan: [(category: FontFileCategory, file: FontGroupFile, target: String, source: URL)] = []
        var skipped: [String] = []
        for itemCategory in categories {
            guard let file = group.selectedFile(in: itemCategory) else {
                if category != nil {
                    let count = group.files(in: itemCategory).count
                    skipped.append(count > 1
                        ? "\(itemCategory.title)有多个字体且都没勾选，请先选一个。"
                        : "组里没有\(itemCategory.title)字体。")
                }
                continue
            }
            guard let target = targetPath(for: itemCategory, mgr: mgr) else {
                skipped.append("\(itemCategory.title)系统槽位没找到，未应用。诊断已记日志，关于页查看日志发回。")
                continue
            }
            guard let scaled = scaledSourceURL(group: group, file: file) else {
                skipped.append("\(file.filename) 大小调整生成失败，未应用。")
                continue
            }
            var source = scaled
            if [.lock, .battery, .statusBar].contains(itemCategory) {
                switch skeletonSource(category: itemCategory,
                                      file: file,
                                      target: target,
                                      scaled: scaled,
                                      mgr: mgr) {
                case .success(let url):
                    source = url
                case .failure(let reason):
                    skipped.append("\(itemCategory.title)没换上：\(reason)")
                    continue
                }
            }
            laramgr.shared.logmsg(
                "[font-group] plan category=\(itemCategory.rawValue) file=\(file.filename) target=\(target) source=\(source.lastPathComponent)")
            plan.append((itemCategory, file, target, source))
        }

        if category == nil {
            for file in group.visibleFiles where file.category == .other {
                skipped.append("\(file.filename)：\(file.note ?? "未找到匹配的系统字体路径。")")
            }
            for file in group.visibleFiles where file.category.isLegacy {
                skipped.append("\(file.filename)：旧版文件，不再应用（键盘跟英文走）。")
            }
        }

        guard !plan.isEmpty else {
            return FontApplyOutcome(
                ok: false,
                applied: [],
                untouched: FontFileCategory.menuCategories,
                skippedReasons: skipped,
                message: skipped.first ?? "没有可应用的字体文件。",
                shouldPromptRespring: false)
        }

        // 先读全部原文件；读不了的类别单独跳过，不连累其他类别。
        var readablePlan: [(category: FontFileCategory, file: FontGroupFile, target: String, source: URL)] = []
        for item in plan {
            if let original = FontOverwriteSafety.readFile(mgr, item.target),
               !original.isEmpty {
                readablePlan.append(item)
            } else {
                let exists = FileManager.default.fileExists(atPath: item.target)
                let size = mgr.vfssize(path: item.target)
                laramgr.shared.logmsg(
                    "[font-slot] \(item.category.rawValue) unreadable target=\(item.target) exists=\(exists) vfsSize=\(size)")
                skipped.append("\(item.category.title)系统槽位读不了，未应用。路径与原因已记日志。")
            }
        }
        plan = readablePlan
        guard !plan.isEmpty else {
            return FontApplyOutcome(
                ok: false, applied: [],
                untouched: FontFileCategory.menuCategories,
                skippedReasons: skipped,
                message: skipped.first ?? "系统字体槽位读不了，先确认已初始化完成。",
                shouldPromptRespring: false)
        }

        var appliedCategories: [FontFileCategory] = []
        var pendingApplied: [String: String] = [:]
        for item in plan {
            let result = FontOverwriteSafety.backupAndOverwrite(
                mgr: mgr, target: item.target, sourceURL: item.source)
            if !result.ok {
                laramgr.shared.logmsg(
                    "[font-group] apply failed group=\(group.name) category=\(item.category.rawValue) target=\(item.target) reason=\(result.message)")
                if category != nil {
                    // 单项应用失败保持原状（覆写层已自回滚校验）。
                    return FontApplyOutcome(
                        ok: false, applied: [],
                        untouched: FontFileCategory.menuCategories,
                        skippedReasons: skipped,
                        message: "\(item.category.title)没换上：\(result.message)",
                        shouldPromptRespring: false)
                }
                // 整组应用单类失败不连累其他类：成功类别保留，逐个提示。
                skipped.append("\(item.category.title)没换上：\(result.message)")
                continue
            }
            appliedCategories.append(item.category)
            pendingApplied[item.category.rawValue] = "\(group.id)|\(item.file.id)"
        }
        for (key, value) in pendingApplied { applied[key] = value }
        saveApplied()
        objectWillChange.send()
        var keyboardCacheWarning: String?
        // 键盘跟英文走：应用英文后清键盘缓存。
        if appliedCategories.contains(.latin) {
            let cache = FontOverwriteSafety.clearKeyboardCache()
            if !cache.ok { keyboardCacheWarning = cache.message }
        }

        let untouched = FontFileCategory.menuCategories.filter {
            !appliedCategories.contains($0)
        }
        // 每类结果直接写进弹窗，不依赖用户翻日志（v1.5.6 实测日志难复制）。
        var parts: [String] = []
        for menuCategory in FontFileCategory.menuCategories {
            if appliedCategories.contains(menuCategory) {
                parts.append("✓ \(menuCategory.title)：已应用")
            } else if let reason = skipped.first(where: {
                $0.hasPrefix(menuCategory.title)
            }) {
                parts.append("✗ \(reason)")
            } else {
                parts.append("— \(menuCategory.title)：没动")
            }
        }
        let otherReasons = skipped.filter { reason in
            !FontFileCategory.menuCategories.contains {
                reason.hasPrefix($0.title)
            }
        }
        parts.append(contentsOf: otherReasons)
        if let keyboardCacheWarning {
            parts.append("\(keyboardCacheWarning) 键盘可能暂时还是旧样子。")
        }
        parts.append("点“注销”后生效。")
        let message = parts.joined(separator: "\n")
        let prompt = true
        laramgr.shared.logmsg(
            "[font-group] apply ok group=\(group.name) applied=\(appliedCategories.map(\.rawValue).joined(separator: ",")) untouched=\(untouched.map(\.rawValue).joined(separator: ","))")
        return FontApplyOutcome(
            ok: true,
            applied: appliedCategories,
            untouched: untouched,
            skippedReasons: skipped,
            message: message,
            shouldPromptRespring: prompt)
    }

    private enum SkeletonResult {
        case success(URL)
        case failure(String)
    }

    /// 锁屏/双电池：用系统原文件骨架（face 名单）+ 选中
    /// 字体字形生成同名文件，校验过才写。原文件已被旧坏包覆盖时
    /// 优先用首次覆写前的备份骨架；都没有就拒绝写，不再出问号。
    private func skeletonSource(category: FontFileCategory,
                                file: FontGroupFile,
                                target: String,
                                scaled: URL,
                                mgr: laramgr) -> SkeletonResult {
        guard let sourceData = try? Data(contentsOf: scaled),
              !sourceData.isEmpty else {
            return .failure("读不了选中的字体文件。")
        }
        let backup = try? Data(contentsOf: FontOverwriteSafety.backupURL(for: target))
        let current = FontOverwriteSafety.readFile(mgr, target)
        let candidates = [backup, current].compactMap { $0 }.filter { !$0.isEmpty }
        guard !candidates.isEmpty else {
            return .failure("读不了系统原字体，先确认已初始化完成。")
        }
        let original: Data
        if category == .lock {
            original = candidates.first(where: { FontSkeleton.hasClockFaces($0) })
                ?? candidates[0]
        } else {
            original = candidates[0]
        }
        let required: [UniChar]
        let required = Array("0123456789:%".utf16)
        let result = FontSkeleton.prepare(
            original: original,
            source: sourceData,
            requiredChars: required,
            requireClockFaces: category == .lock)
        guard let prepared = result.prepared else {
            laramgr.shared.logmsg(
                "[font-skeleton] \(category.rawValue) refuse target=\(target) reason=\(result.reason ?? "unknown") originalFaces=\(FontSkeleton.faceNames(of: original).joined(separator: ","))")
            return .failure(result.reason ?? "生成系统同名字体失败，未应用。")
        }
        if let current, prepared.data.count > current.count {
            laramgr.shared.logmsg(
                "[font-skeleton] \(category.rawValue) tooLarge generated=\(prepared.data.count) original=\(current.count) target=\(target)")
            return .failure("字体文件太大了，换子集处理过的版本。")
        }
        let dir = rootDir.appendingPathComponent("Skeleton", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let ext = (target as NSString).pathExtension
        let url = dir.appendingPathComponent(
            "\(category.rawValue)-\(file.id).\(ext)")
        guard (try? prepared.data.write(to: url, options: .atomic)) != nil else {
            return .failure("生成的字体存不下来，未应用。")
        }
        laramgr.shared.logmsg(
            "[font-skeleton] \(category.rawValue) ok target=\(target) faces=\(prepared.faceNames.joined(separator: ",")) size=\(prepared.data.count)")
        return .success(url)
    }

    private func targetPath(for category: FontFileCategory,
                            mgr: laramgr) -> String? {
        switch category {
        case .chinese:
            return FontOverwriteSafety.pingfangTarget(mgr)
        case .latin:
            return laramgr.fontpath
        case .italic:
            return probeTarget(category, laramgr.italicfontpaths, mgr)
        case .lock:
            return probeTarget(category, laramgr.lockfontpaths, mgr)
        case .battery:
            return probeTarget(category, laramgr.batteryfontpaths, mgr)
        case .statusBar:
            return probeTarget(category, laramgr.statusbarfontpaths, mgr)
        case .keyboard:
            return probeTarget(category, laramgr.keyboardfontpaths, mgr)
        case .cjkFallback:
            return probeTarget(category, laramgr.cjkfallbackfontpaths, mgr)
        case .other:
            return nil
        }
    }

    /// 按候选顺序探测可读目标；全读不到时把 Fonts 各子目录与
    /// CorePrivate 的实际文件名记进日志，下次实测能直接定位真路径。
    private func probeTarget(_ category: FontFileCategory,
                             _ candidates: [String],
                             _ mgr: laramgr) -> String? {
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            if let data = FontOverwriteSafety.readFile(mgr, path),
               !data.isEmpty {
                laramgr.shared.logmsg(
                    "[font-slot] \(category.rawValue) probe hit=\(path) size=\(data.count)")
                return path
            }
            let exists = FileManager.default.fileExists(atPath: path)
            let size = mgr.vfssize(path: path)
            laramgr.shared.logmsg(
                "[font-slot] \(category.rawValue) probe miss=\(path) exists=\(exists) vfsSize=\(size)")
        }
        logFontDirectories(mgr)
        logCoreTextFontURLs(category)
        return nil
    }

    /// 按系统内部名反查真实文件路径，区分“文件不存在”与“读不到”。
    private func logCoreTextFontURLs(_ category: FontFileCategory) {
        let names: [String]
        switch category {
        case .battery:
            names = [".SFUIRounded-Regular", ".SFUIRounded-Bold",
                     "SFUIRounded-Regular"]
        case .statusBar:
            names = [".SFProRoundedStatusBar-Regular",
                     ".SFProRoundedStatusBar-Bold",
                     "SFProRoundedStatusBar-Regular"]
        case .italic:
            names = [".SFUI-RegularItalic", ".SFUI-BoldItalic"]
        case .lock:
            names = ["ADTNumeric", ".ADTNumeric-Regular"]
        case .keyboard:
            names = ["Keycaps", ".Keycaps-Regular"]
        default:
            names = []
        }
        for name in names {
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
            let psName = CTFontCopyPostScriptName(font) as String
            laramgr.shared.logmsg(
                "[font-diag] ctfont name=\(name) ps=\(psName) url=\(url?.path ?? "none")")
        }
    }

    private func logFontDirectories(_ mgr: laramgr) {
        let dirs = [
            "/System/Library/PrivateFrameworks/FontServices.framework/CorePrivate",
            "/System/Library/Fonts",
            "/System/Library/Fonts/Core",
            "/System/Library/Fonts/CoreUI",
            "/System/Library/Fonts/CoreAddition",
            "/System/Library/Fonts/LanguageSupport",
            "/System/Library/Fonts/Cache"
        ]
        for dir in dirs {
            if let items = mgr.vfslistdir(path: dir) {
                let names = items.map { $0.isDir ? "\($0.name)/" : $0.name }
                    .sorted().joined(separator: ",")
                laramgr.shared.logmsg("[font-diag] \(dir): \(names)")
            } else if let names = try? FileManager.default
                .contentsOfDirectory(atPath: dir) {
                laramgr.shared.logmsg(
                    "[font-diag] \(dir): \(names.sorted().joined(separator: ","))")
            } else {
                laramgr.shared.logmsg("[font-diag] \(dir): list failed")
            }
        }
    }

    private func scaledSourceURL(group: FontGroup,
                                 file: FontGroupFile) -> URL? {
        let source = fileURL(group: group, file: file)
        if file.scalePercent == 100 { return source }
        guard let data = try? Data(contentsOf: source),
              let scaled = FontConverter.scaleFont(data, percent: file.scalePercent)
        else { return nil }
        let dir = rootDir.appendingPathComponent("Scaled", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(
            "\(file.id)-\(file.scalePercent)-\(file.filename)")
        guard (try? scaled.write(to: url, options: .atomic)) != nil else {
            return nil
        }
        return url
    }

    // MARK: - 持久化与迁移

    private func loadGroups() -> [FontGroup] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([FontGroup].self, from: data)
        else { return [] }
        return list.sorted { $0.createdAt < $1.createdAt }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: rootDir,
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(groups) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func saveApplied() {
        UserDefaults.standard.set(applied, forKey: appliedKey)
    }

    private func pruneMissingFiles() {
        var changed = false
        for groupIndex in groups.indices {
            let before = groups[groupIndex].files.count
            groups[groupIndex].files.removeAll { file in
                !FileManager.default.fileExists(
                    atPath: fileURL(group: groups[groupIndex], file: file).path)
            }
            if groups[groupIndex].files.count != before {
                changed = true
                normalizeSelection(groupIndex: groupIndex)
            }
        }
        if changed { save() }
    }

    /// v1.4.3 已下载/已导入字体包迁移进字体组，原包文件保留不动。
    private func migrateInstalledPackagesIfNeeded() {
        let packages = FontPackageStore.loadAll()
        guard !packages.isEmpty else { return }
        var changed = false
        var migrated = Set(UserDefaults.standard.stringArray(
            forKey: migratedLegacyKey) ?? [])
        for package in packages {
            let already = groups.contains {
                $0.id == "legacy-package-\(package.id)"
            }
            if already {
                migrated.insert(package.id)
                continue
            }
            if migrated.contains(package.id) { continue }
            let groupID = "legacy-package-\(package.id)"
            let dir = rootDir.appendingPathComponent(groupID, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir,
                                                     withIntermediateDirectories: true)
            var files: [FontGroupFile] = []
            var candidates: [(String, FontFileCategory, URL)] = [
                ("SFUI.ttf", .latin, package.sfuiURL),
                ("PingFangUI.ttc", .chinese, package.pingfangURL)
            ]
            if let keycapsURL = package.keycapsURL {
                candidates.append(("Keycaps.ttc", .keyboard, keycapsURL))
            }
            for (filename, category, source) in candidates {
                guard let data = try? Data(contentsOf: source) else { continue }
                let fileID = UUID().uuidString
                let storedName = "\(fileID)-\(filename)"
                let dest = dir.appendingPathComponent(storedName)
                guard (try? data.write(to: dest, options: .atomic)) != nil else {
                    continue
                }
                files.append(FontGroupFile(
                    id: fileID,
                    filename: filename,
                    storedName: storedName,
                    category: category,
                    origin: package.source == "cloud" ? .cloud : .manual,
                    selected: true,
                    scalePercent: 100,
                    sourceName: nil,
                    note: category.isLegacy ? "旧版文件，不再应用（键盘跟英文走）。" : nil
                ))
            }
            var previewStoredName: String?
            if let previewURL = package.previewURL,
               let data = try? Data(contentsOf: previewURL) {
                let storedName = "preview-\(UUID().uuidString).ttf"
                let dest = dir.appendingPathComponent(storedName)
                if (try? data.write(to: dest, options: .atomic)) != nil {
                    previewStoredName = storedName
                }
            }
            // 反查云端 key，迁移后字体库仍显示已下载。
            let cloudKey = FontPackageStore.cloudKey(forPackageID: package.id)
            groups.append(FontGroup(
                id: groupID,
                name: package.name,
                files: files,
                previewStoredName: previewStoredName,
                cloudKey: cloudKey,
                author: nil,
                createdAt: Date()
            ))
            migrated.insert(package.id)
            changed = true
        }
        UserDefaults.standard.set(Array(migrated), forKey: migratedLegacyKey)
        // 旧版当前中文/英文槽位迁移到 applied。
        if applied.isEmpty {
            if let chineseID = FontPackageStore.chineseID,
               let group = groups.first(where: { $0.id == "legacy-package-\(chineseID)" }),
               let file = group.selectedFile(in: .chinese) {
                applied[FontFileCategory.chinese.rawValue] = "\(group.id)|\(file.id)"
            }
            if let latinID = FontPackageStore.latinID,
               let group = groups.first(where: { $0.id == "legacy-package-\(latinID)" }),
               let file = group.selectedFile(in: .latin) {
                applied[FontFileCategory.latin.rawValue] = "\(group.id)|\(file.id)"
            }
            if !applied.isEmpty { saveApplied() }
        }
        if changed {
            groups.sort { $0.createdAt < $1.createdAt }
            save()
            laramgr.shared.logmsg("[font-group] migrated \(packages.count) legacy packages")
        }
    }

    private func cleanGroupName(_ name: String, fallback: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? fallback : String(clean.prefix(60))
    }
}
