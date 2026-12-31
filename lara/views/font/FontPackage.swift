//
//  FontPackage.swift
//  松果字体：字体压缩包（一款一 zip）解包、校验、分槽位存储
//
//  包内固定 4 个文件（电脑预拆，手机不再现转）：
//    manifest.json   包说明（id/显示名/各文件 sha256）
//    SFUI.ttf        英文/数字槽，覆写系统 SFUI.ttf
//    PingFangUI.ttc  中文槽，覆写系统苹方文件
//    preview.ttf     预览小字体（可选，只供列表预览渲染）
//  解包后分槽位存 Documents/FontPackages/<id>/，整包一键应用，
//  也可自由搭配：中文槽选一款、英文数字槽选另一款。
//  zip 只认 stored/deflate 两种压缩，deflate 用系统 zlib 解
//  （bridging header 已 import zlib.h，工程链接 -lz）。
//

import Foundation
import CryptoKit

struct FontPackageError: Error {
    let message: String
}

struct FontPackageManifest: Decodable {
    var schemaVersion: Int?
    var kind: String?
    var id: String?
    var displayNameZh: String?
    var displayNameEn: String?
    var files: [String: FileInfo]?

    struct FileInfo: Decodable {
        var sha256: String?
        var sizeBytes: Int?

        enum CodingKeys: String, CodingKey {
            case sha256
            case sizeBytes = "size_bytes"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case kind
        case id
        case displayNameZh = "display_name_zh"
        case displayNameEn = "display_name_en"
        case files
    }
}

/// 已解包安装的字体包，两个槽位文件分开存，可整包用也可拆开混搭。
struct InstalledFontPackage: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    /// 来源："cloud" 云端下载 / "local" 本地导入。
    var source: String
    var sfuiPath: String
    var pingfangPath: String
    var previewPath: String?
    var keycapsPath: String?

    var sfuiURL: URL { URL(fileURLWithPath: sfuiPath) }
    var pingfangURL: URL { URL(fileURLWithPath: pingfangPath) }
    var previewURL: URL? { previewPath.map { URL(fileURLWithPath: $0) } }
    var keycapsURL: URL? { keycapsPath.map { URL(fileURLWithPath: $0) } }
    var sourceText: String { source == "cloud" ? "云端字体包" : "本地字体包" }
}

enum FontPackageStore {
    private static let allowedEntries: Set<String> = [
        "SFUI.ttf", "PingFangUI.ttc", "Keycaps.ttc", "preview.ttf", "manifest.json"
    ]
    private static let chineseKey = "songguo.slot.chinesePackageID"
    private static let latinKey = "songguo.slot.latinPackageID"
    private static let cloudMapKey = "songguo.cloudPackageMap"

    static var rootDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("FontPackages", isDirectory: true)
    }

    /// 云端 zip 下载暂存目录，解包成功后删 zip，只留分槽位文件。
    static var downloadsDir: URL {
        rootDir.appendingPathComponent("Downloads", isDirectory: true)
    }

    private static var indexURL: URL {
        rootDir.appendingPathComponent("index.json")
    }

    // MARK: - 已安装列表

    static func loadAll() -> [InstalledFontPackage] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([InstalledFontPackage].self, from: data)
        else { return [] }
        let fm = FileManager.default
        return list
            .filter { fm.fileExists(atPath: $0.sfuiPath) && fm.fileExists(atPath: $0.pingfangPath) }
            .sorted { $0.name < $1.name }
    }

    private static func saveAll(_ list: [InstalledFontPackage]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    static func isInstalled(id: String) -> Bool {
        loadAll().contains { $0.id == id }
    }

    static func package(id: String) -> InstalledFontPackage? {
        loadAll().first { $0.id == id }
    }

    // MARK: - 解包安装

    /// 解 zip、校验、按槽位落盘。同 id 重装视为更新，替换旧包。
    /// fallbackName：云端用 fonts.json 的 name，本地用 zip 文件名。
    static func install(zipURL: URL, fallbackName: String, source: String) throws -> InstalledFontPackage {
        let scoped = zipURL.startAccessingSecurityScopedResource()
        defer { if scoped { zipURL.stopAccessingSecurityScopedResource() } }

        guard let zipData = try? Data(contentsOf: zipURL), !zipData.isEmpty else {
            throw FontPackageError(message: "字体包文件读不了，重新下载或重新导入再试。")
        }
        guard zipData.count <= 64 * 1024 * 1024 else {
            throw FontPackageError(message: "字体包太大了（超过 64MB），这不是正常的松果字体包。")
        }
        let entries = try ZipReader.entries(zipData)
        for name in entries.keys where !allowedEntries.contains(name) {
            throw FontPackageError(message: "字体包里有不认识的文件「\(name)」，只支持松果字体包（SFUI.ttf + PingFangUI.ttc + Keycaps.ttc + preview.ttf + manifest.json）。")
        }
        guard let sfui = entries["SFUI.ttf"], let pingfang = entries["PingFangUI.ttc"] else {
            throw FontPackageError(message: "字体包不完整，缺英文数字槽 SFUI.ttf 或中文槽 PingFangUI.ttc。")
        }
        guard let manifestData = entries["manifest.json"] else {
            throw FontPackageError(message: "字体包缺 manifest.json 说明文件，不是完整的松果字体包。")
        }
        let manifest: FontPackageManifest
        do {
            manifest = try JSONDecoder().decode(FontPackageManifest.self, from: manifestData)
        } catch {
            throw FontPackageError(message: "字体包的 manifest.json 读不懂，包可能损坏了。")
        }
        if let kind = manifest.kind, !kind.lowercased().contains("songguo") {
            throw FontPackageError(message: "这不是松果字体包，换正确的字体包再试。")
        }
        if let schema = manifest.schemaVersion, schema > 1 {
            throw FontPackageError(message: "字体包版本太新，先把松果字体升级到最新版再导入。")
        }
        // manifest 里给了 sha256/大小就逐个核对，防下载损坏或包被改过。
        if let files = manifest.files {
            for (name, info) in files {
                guard let data = entries[name] else { continue }
                if let size = info.sizeBytes, size != data.count {
                    throw FontPackageError(message: "字体包校验没通过（\(name) 大小对不上），重新下载再试。")
                }
                if let sha = info.sha256, sha.lowercased() != sha256Hex(data) {
                    throw FontPackageError(message: "字体包校验没通过（\(name) 哈希对不上），重新下载再试。")
                }
            }
        }
        guard isTrueType(sfui) else {
            throw FontPackageError(message: "英文数字槽 SFUI.ttf 不是有效的字体文件，包可能损坏了。")
        }
        guard pingfang.count >= 4, Array(pingfang.prefix(4)) == Array("ttcf".utf8) else {
            throw FontPackageError(message: "中文槽 PingFangUI.ttc 不是有效的苹方字体文件，包可能损坏了。")
        }
        let keycaps = entries["Keycaps.ttc"]
        if let keycaps, !(keycaps.count >= 4 && Array(keycaps.prefix(4)) == Array("ttcf".utf8)) {
            throw FontPackageError(message: "键盘槽 Keycaps.ttc 不是有效的 TTC 字体文件，包可能损坏了。")
        }
        let preview = entries["preview.ttf"]
        if let preview, !isTrueType(preview) {
            throw FontPackageError(message: "预览字体 preview.ttf 不是有效的字体文件，包可能损坏了。")
        }

        let rawName = (manifest.displayNameZh ?? fallbackName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawName.isEmpty ? fallbackName : rawName
        var id = sanitizeID(manifest.id ?? "")
        if id.isEmpty { id = sanitizeID(fallbackName) }
        if id.isEmpty { id = "pkg-" + String(sha256Hex(sfui).prefix(12)) }

        let fm = FileManager.default
        let staging = rootDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let dest = rootDir.appendingPathComponent(id, isDirectory: true)
        do {
            try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try sfui.write(to: staging.appendingPathComponent("SFUI.ttf"), options: .atomic)
            try pingfang.write(to: staging.appendingPathComponent("PingFangUI.ttc"), options: .atomic)
            if let keycaps {
                try keycaps.write(to: staging.appendingPathComponent("Keycaps.ttc"), options: .atomic)
            }
            if let preview {
                try preview.write(to: staging.appendingPathComponent("preview.ttf"), options: .atomic)
            }
            try manifestData.write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            // 换包：旧包先挪开，新包就位成功才删旧包，失败能还原。
            var backup: URL?
            if fm.fileExists(atPath: dest.path) {
                let bak = rootDir.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
                try fm.moveItem(at: dest, to: bak)
                backup = bak
            }
            do {
                try fm.moveItem(at: staging, to: dest)
            } catch {
                if let backup { try? fm.moveItem(at: backup, to: dest) }
                throw error
            }
            if let backup { try? fm.removeItem(at: backup) }
        } catch let error as FontPackageError {
            try? fm.removeItem(at: staging)
            throw error
        } catch {
            try? fm.removeItem(at: staging)
            throw FontPackageError(message: "字体包保存失败，手机存储空间可能不足，清出一些空间再试。")
        }

        let installed = InstalledFontPackage(
            id: id,
            name: name,
            source: source,
            sfuiPath: dest.appendingPathComponent("SFUI.ttf").path,
            pingfangPath: dest.appendingPathComponent("PingFangUI.ttc").path,
            previewPath: preview == nil ? nil : dest.appendingPathComponent("preview.ttf").path,
            keycapsPath: keycaps == nil ? nil : dest.appendingPathComponent("Keycaps.ttc").path
        )
        var list = loadAll().filter { $0.id != id }
        list.append(installed)
        saveAll(list)
        return installed
    }

    /// 删除已安装字体包（只删包文件，不动当前系统字体）。
    static func remove(_ package: InstalledFontPackage) {
        // id 必须是我们 sanitize 过的样子，防索引被改后误删别处。
        if sanitizeID(package.id) == package.id, !package.id.isEmpty {
            try? FileManager.default.removeItem(
                at: rootDir.appendingPathComponent(package.id, isDirectory: true))
        }
        saveAll(loadAll().filter { $0.id != package.id })
        if chineseID == package.id { setChineseID(nil) }
        if latinID == package.id { setLatinID(nil) }
        var map = cloudMap()
        map = map.filter { $0.value != package.id }
        UserDefaults.standard.set(map, forKey: cloudMapKey)
    }

    // MARK: - 槽位选择记录（自由搭配状态）

    static var chineseID: String? { UserDefaults.standard.string(forKey: chineseKey) }
    static var latinID: String? { UserDefaults.standard.string(forKey: latinKey) }

    static func setChineseID(_ id: String?) {
        if let id { UserDefaults.standard.set(id, forKey: chineseKey) }
        else { UserDefaults.standard.removeObject(forKey: chineseKey) }
    }

    static func setLatinID(_ id: String?) {
        if let id { UserDefaults.standard.set(id, forKey: latinKey) }
        else { UserDefaults.standard.removeObject(forKey: latinKey) }
    }

    static func clearSlotSelection() {
        setChineseID(nil)
        setLatinID(nil)
    }

    // MARK: - 云端条目 -> 已安装包 的对应关系

    private static func cloudMap() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: cloudMapKey) as? [String: String] ?? [:]
    }

    static func cloudPackageID(forKey key: String) -> String? {
        cloudMap()[key]
    }

    static func setCloudPackageID(_ id: String, forKey key: String) {
        var map = cloudMap()
        map[key] = id
        UserDefaults.standard.set(map, forKey: cloudMapKey)
    }

    static func cloudKey(forPackageID id: String) -> String? {
        cloudMap().first { $0.value == id }?.key
    }

    // MARK: - 小工具

    static func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        var text = String(cleaned)
        while text.hasPrefix(".") || text.hasPrefix("-") { text.removeFirst() }
        while text.hasSuffix(".") || text.hasSuffix("-") { text.removeLast() }
        if text.count > 80 { text = String(text.prefix(80)) }
        return text
    }

    private static func isTrueType(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let magic = [UInt8](data.prefix(4))
        let ascii = String(bytes: magic, encoding: .ascii) ?? ""
        return magic == [0, 1, 0, 0] || ascii == "true"
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 极简 zip 读取（只读中央目录，stored/deflate，带 CRC 校验）

enum ZipReader {
    /// 返回 [文件名: 内容]，文件名只取最后一截（包内不许带目录）。
    /// __MACOSX、._ 开头、.DS_Store 这类系统垃圾文件直接跳过。
    static func entries(_ data: Data) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else {
            throw FontPackageError(message: "这不是有效的 zip 字体包。")
        }
        // 找结尾记录 EOCD（签名 50 4B 05 06），注释最长 64KB。
        var eocd = -1
        let floor = max(0, bytes.count - 22 - 65535)
        var i = bytes.count - 22
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06,
               i + 22 + u16(bytes, i + 20) == bytes.count {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else {
            throw FontPackageError(message: "这不是有效的 zip 字体包，文件可能下载损坏了。")
        }
        let total = u16(bytes, eocd + 10)
        let centralOffset = Int(u32(bytes, eocd + 16))
        guard total > 0, total <= 128, centralOffset < bytes.count else {
            throw FontPackageError(message: "字体包内容不对，只支持一款一包的松果字体包。")
        }

        var result: [String: Data] = [:]
        var totalUncompressed = 0
        var pos = centralOffset
        for _ in 0..<total {
            guard pos + 46 <= bytes.count,
                  bytes[pos] == 0x50, bytes[pos + 1] == 0x4B,
                  bytes[pos + 2] == 0x01, bytes[pos + 3] == 0x02 else {
                throw FontPackageError(message: "字体包目录损坏，重新下载再试。")
            }
            let flags = u16(bytes, pos + 8)
            let method = u16(bytes, pos + 10)
            let crc = u32(bytes, pos + 16)
            let compressedSize = u32(bytes, pos + 20)
            let uncompressedSize = u32(bytes, pos + 24)
            let nameLength = u16(bytes, pos + 28)
            let extraLength = u16(bytes, pos + 30)
            let commentLength = u16(bytes, pos + 32)
            let localOffset = Int(u32(bytes, pos + 42))
            let nameStart = pos + 46
            guard nameStart + nameLength <= bytes.count else {
                throw FontPackageError(message: "字体包目录损坏，重新下载再试。")
            }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) ?? ""
            pos = nameStart + nameLength + extraLength + commentLength

            let base = (name as NSString).lastPathComponent
            if name.hasSuffix("/") || name.contains("__MACOSX")
                || base.hasPrefix("._") || base == ".DS_Store" {
                continue
            }
            guard flags & 1 == 0 else {
                throw FontPackageError(message: "字体包带密码，解不开，换没加密的包。")
            }
            guard compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF,
                  uncompressedSize <= 48 * 1024 * 1024 else {
                throw FontPackageError(message: "字体包里有文件太大了，这不是正常的松果字体包。")
            }
            totalUncompressed += Int(uncompressedSize)
            guard totalUncompressed <= 96 * 1024 * 1024 else {
                throw FontPackageError(message: "字体包解开后太大了，这不是正常的松果字体包。")
            }
            guard result[base] == nil else {
                throw FontPackageError(message: "字体包里有重名文件「\(base)」，包做得不对。")
            }
            // 本地头：文件名/扩展区长度可能和中央目录不一样，以本地头为准找数据。
            guard localOffset + 30 <= bytes.count,
                  bytes[localOffset] == 0x50, bytes[localOffset + 1] == 0x4B,
                  bytes[localOffset + 2] == 0x03, bytes[localOffset + 3] == 0x04 else {
                throw FontPackageError(message: "字体包目录损坏，重新下载再试。")
            }
            let localNameLength = u16(bytes, localOffset + 26)
            let localExtraLength = u16(bytes, localOffset + 28)
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            let dataEnd = dataStart + Int(compressedSize)
            guard dataStart >= 0, dataEnd <= bytes.count, dataStart <= dataEnd else {
                throw FontPackageError(message: "字体包不完整，重新下载再试。")
            }
            let raw = Data(bytes[dataStart..<dataEnd])
            let content: Data
            switch method {
            case 0:
                guard raw.count == Int(uncompressedSize) else {
                    throw FontPackageError(message: "字体包不完整，重新下载再试。")
                }
                content = raw
            case 8:
                guard let inflated = inflateRaw(raw, expectedSize: Int(uncompressedSize)) else {
                    throw FontPackageError(message: "字体包解压失败，文件可能下载损坏了，重新下载再试。")
                }
                content = inflated
            default:
                throw FontPackageError(message: "字体包用了不支持的压缩方式，重新打包成普通 zip 再试。")
            }
            guard crc32(content) == crc else {
                throw FontPackageError(message: "字体包校验没通过（\(base) 损坏），重新下载再试。")
            }
            result[base] = content
        }
        return result
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// zip 的 deflate 是裸流（无 zlib 头），windowBits 传 -15。
    private static func inflateRaw(_ source: Data, expectedSize: Int) -> Data? {
        if expectedSize == 0 { return Data() }
        guard !source.isEmpty, source.count <= Int(UInt32.max) else { return nil }
        var destination = Data(count: expectedSize)
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -15, "1.2.11",
                                       Int32(MemoryLayout<z_stream>.size))
        guard initStatus == 0 else { return nil }
        defer { _ = inflateEnd(&stream) }
        let status: Int32 = source.withUnsafeBytes { sourceRaw in
            destination.withUnsafeMutableBytes { destinationRaw in
                guard let sourceBase = sourceRaw.baseAddress,
                      let destinationBase = destinationRaw.baseAddress else { return -1 }
                stream.next_in = UnsafeMutablePointer<UInt8>(
                    mutating: sourceBase.assumingMemoryBound(to: UInt8.self))
                stream.avail_in = UInt32(source.count)
                stream.next_out = destinationBase.assumingMemoryBound(to: UInt8.self)
                stream.avail_out = UInt32(expectedSize)
                return inflate(&stream, 4) // Z_FINISH
            }
        }
        // Z_STREAM_END = 1，且解出字节数必须和目录里写的一致。
        guard status == 1, Int(stream.total_out) == expectedSize else { return nil }
        return destination
    }
}
