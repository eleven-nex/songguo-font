//
//  FontSkeleton.swift
//  松果字体：锁屏/键盘/电池/斜体槽位骨架生成
//
//  系统 ADTNumeric.ttc 不是单 face：iOS 27 为 13 个隐藏时钟 face
//  （.SFSoftTime-Regular、.ADTSlabTime-Regular 等），锁屏按隐藏名找
//  字体。只写一个 ADTNumeric-Regular face 会让大时钟找不到字形，
//  显示问号方框（v1.5.5 实测）。Keycaps/SFUIRounded/SFUIItalic 同理
//  可能与包内内部名不一致。
//
//  修法：应用前读系统原文件（或首次覆写前的备份），把原文件每个
//  face 的 name 表原样保留，字形表换成选中字体的，拼回同名集合；
//  CoreText 校验每个原 face 名都在、数字与冒号有字形后才允许写。
//

import Foundation
import CoreText

enum FontSkeleton {

    struct FaceInfo {
        var postScript: String
        var nameTable: Data
    }

    struct Prepared {
        var data: Data
        var faceNames: [String]
    }

    // MARK: - 对外入口

    /// 用原文件骨架 + 源字体字形生成可写数据。
    /// requiredChars 每个 face 都必须有字形（如锁屏 0-9 与冒号）。
    /// 失败返回原因，调用方不写文件。
    static func prepare(original: Data,
                        source: Data,
                        requiredChars: [UniChar],
                        requireClockFaces: Bool) -> (prepared: Prepared?, reason: String?) {
        guard let originalFaces = faces(of: original), !originalFaces.isEmpty else {
            return (nil, "读不出系统原字体的内部结构，未应用。")
        }
        if requireClockFaces,
           !originalFaces.contains(where: { isClockFace($0.postScript) }) {
            return (nil, "锁屏原字体已被旧版本覆盖且没有可用备份，先重启手机恢复原字体，再重新应用锁屏。")
        }
        guard let sourceTables = bestFaceTables(of: source) else {
            return (nil, "选中字体读不出字形表，未应用。")
        }
        let shared = sourceTables.filter { $0.tag != "name" && $0.tag != "DSIG" }
        guard shared.contains(where: { $0.tag == "cmap" }),
              shared.contains(where: { $0.tag == "glyf" }) else {
            return (nil, "选中字体缺少字形表，未应用。")
        }
        let isCollection = tag(of: original) == "ttcf"
        let data: Data?
        if isCollection {
            data = buildCollection(shared: shared, faces: originalFaces)
        } else {
            data = buildSingle(shared: shared, face: originalFaces[0])
        }
        guard let data, !data.isEmpty else {
            return (nil, "生成系统同名字体失败，未应用。")
        }
        if let reason = validate(data,
                                 faceNames: originalFaces.map(\.postScript),
                                 requiredChars: requiredChars) {
            return (nil, reason)
        }
        return (Prepared(data: data,
                         faceNames: originalFaces.map(\.postScript)), nil)
    }

    static func isClockFace(_ ps: String) -> Bool {
        guard ps.hasPrefix(".") else { return false }
        return (ps.contains("Time-") || ps.contains("Numeric-"))
            && (ps.hasPrefix(".ADT") || ps.hasPrefix(".SF")
                || ps.hasPrefix(".NewYork"))
    }

    /// 原文件是否含时钟 face（挑备份/现文件时用）。
    static func hasClockFaces(_ data: Data) -> Bool {
        (faces(of: data) ?? []).contains { isClockFace($0.postScript) }
    }

    static func faceNames(of data: Data) -> [String] {
        (faces(of: data) ?? []).map(\.postScript)
    }

    // MARK: - CoreText 校验

    private static func validate(_ data: Data,
                                 faceNames: [String],
                                 requiredChars: [UniChar]) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(
            data as CFData) as? [CTFontDescriptor], !descriptors.isEmpty else {
            return "生成的字体系统读不出来，未应用。"
        }
        var byName: [String: CTFontDescriptor] = [:]
        for descriptor in descriptors {
            if let name = CTFontDescriptorCopyAttribute(
                descriptor, kCTFontNameAttribute) as? String {
                byName[name] = descriptor
            }
        }
        for name in faceNames {
            guard let descriptor = byName[name] else {
                return "生成的字体缺少系统需要的 \(name)，未应用。"
            }
            if requiredChars.isEmpty { continue }
            let font = CTFontCreateWithFontDescriptor(descriptor, 40, nil)
            var chars = requiredChars
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            let ok = CTFontGetGlyphsForCharacters(
                font, &chars, &glyphs, chars.count)
            if !ok || glyphs.contains(0) {
                return "选中字体缺数字或冒号字形，未应用，免得锁屏变问号。"
            }
        }
        return nil
    }

    // MARK: - sfnt 解析

    private struct TableInfo {
        var tag: String
        var data: Data
    }

    private static func tag(of data: Data) -> String {
        guard data.count >= 4 else { return "" }
        return String(bytes: [UInt8](data.prefix(4)), encoding: .ascii) ?? ""
    }

    private static func u16(_ d: Data, _ o: Int) -> Int {
        guard o + 2 <= d.count else { return 0 }
        return Int(d[d.startIndex + o]) << 8 | Int(d[d.startIndex + o + 1])
    }

    private static func u32(_ d: Data, _ o: Int) -> Int {
        guard o + 4 <= d.count else { return 0 }
        return Int(d[d.startIndex + o]) << 24
            | Int(d[d.startIndex + o + 1]) << 16
            | Int(d[d.startIndex + o + 2]) << 8
            | Int(d[d.startIndex + o + 3])
    }

    /// 每个 face 的目录偏移；单字体为 [0]。
    private static func faceDirectories(of data: Data) -> [Int]? {
        if tag(of: data) == "ttcf" {
            let count = u32(data, 8)
            guard count > 0, count < 256, data.count >= 12 + count * 4
            else { return nil }
            return (0..<count).map { u32(data, 12 + $0 * 4) }
        }
        return data.count >= 12 ? [0] : nil
    }

    private static func tables(of data: Data,
                               directory: Int) -> [TableInfo]? {
        let count = u16(data, directory + 4)
        guard count > 0, count < 64,
              directory + 12 + count * 16 <= data.count else { return nil }
        var out: [TableInfo] = []
        for i in 0..<count {
            let record = directory + 12 + i * 16
            let tableTag = String(
                bytes: [UInt8](data[data.startIndex + record
                                    ..< data.startIndex + record + 4]),
                encoding: .ascii) ?? ""
            let offset = u32(data, record + 8)
            let length = u32(data, record + 12)
            guard offset >= 0, length >= 0,
                  offset + length <= data.count else { return nil }
            var tableData = data.subdata(
                in: data.startIndex + offset
                    ..< data.startIndex + offset + length)
            if tableTag == "head", tableData.count >= 12 {
                // checkSumAdjustment 清零，避免校验不一致被拒。
                for i in 8..<12 { tableData[tableData.startIndex + i] = 0 }
            }
            out.append(TableInfo(tag: tableTag, data: tableData))
        }
        return out
    }

    private static func bestFaceTables(of data: Data) -> [TableInfo]? {
        guard let directories = faceDirectories(of: data),
              let first = directories.first else { return nil }
        return tables(of: data, directory: first)
    }

    private static func faces(of data: Data) -> [FaceInfo]? {
        guard let directories = faceDirectories(of: data) else { return nil }
        var out: [FaceInfo] = []
        for directory in directories {
            guard let faceTables = tables(of: data, directory: directory),
                  let nameTable = faceTables.first(where: { $0.tag == "name" })
            else { continue }
            let ps = nameString(nameTable.data, nameID: 6) ?? ""
            if !ps.isEmpty {
                out.append(FaceInfo(postScript: ps, nameTable: nameTable.data))
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func nameString(_ table: Data, nameID: Int) -> String? {
        guard table.count >= 6 else { return nil }
        let count = u16(table, 2)
        let storage = u16(table, 4)
        var fallback: String?
        for i in 0..<count {
            let record = 6 + i * 12
            guard record + 12 <= table.count else { break }
            let platform = u16(table, record)
            let nid = u16(table, record + 6)
            let length = u16(table, record + 8)
            let offset = u16(table, record + 10)
            guard nid == nameID,
                  storage + offset + length <= table.count else { continue }
            let bytes = table.subdata(
                in: table.startIndex + storage + offset
                    ..< table.startIndex + storage + offset + length)
            if platform == 3 || platform == 0 {
                if let text = String(data: bytes, encoding: .utf16BigEndian) {
                    return text
                }
            } else if let text = String(data: bytes, encoding: .macOSRoman) {
                fallback = text
            }
        }
        return fallback
    }

    // MARK: - 拼装

    private static func checksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        var index = 0
        while index < data.count {
            var word: UInt32 = 0
            for shift in 0..<4 {
                word <<= 8
                if index + shift < data.count {
                    word |= UInt32(data[data.startIndex + index + shift])
                }
            }
            sum = sum &+ word
            index += 4
        }
        return sum
    }

    private static func pad4(_ value: Int) -> Int { (value + 3) & ~3 }

    private static func writeU16(_ out: inout Data, _ offset: Int, _ value: Int) {
        out[out.startIndex + offset] = UInt8((value >> 8) & 0xFF)
        out[out.startIndex + offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeU32(_ out: inout Data, _ offset: Int, _ value: Int) {
        out[out.startIndex + offset] = UInt8((value >> 24) & 0xFF)
        out[out.startIndex + offset + 1] = UInt8((value >> 16) & 0xFF)
        out[out.startIndex + offset + 2] = UInt8((value >> 8) & 0xFF)
        out[out.startIndex + offset + 3] = UInt8(value & 0xFF)
    }

    private static func writeDirectory(_ out: inout Data,
                                       at directory: Int,
                                       records: [(tag: String,
                                                  checksum: UInt32,
                                                  offset: Int,
                                                  length: Int)]) {
        let sorted = records.sorted { $0.tag < $1.tag }
        writeU32(&out, directory, 0x00010000)
        writeU16(&out, directory + 4, sorted.count)
        var searchRange = 1
        var entrySelector = 0
        while searchRange * 2 <= sorted.count {
            searchRange *= 2
            entrySelector += 1
        }
        writeU16(&out, directory + 6, searchRange * 16)
        writeU16(&out, directory + 8, entrySelector)
        writeU16(&out, directory + 10, sorted.count * 16 - searchRange * 16)
        for (index, record) in sorted.enumerated() {
            let at = directory + 12 + index * 16
            out.replaceSubrange(
                out.startIndex + at ..< out.startIndex + at + 4,
                with: Array(record.tag.utf8.prefix(4)))
            writeU32(&out, at + 4, Int(record.checksum))
            writeU32(&out, at + 8, record.offset)
            writeU32(&out, at + 12, record.length)
        }
    }

    private static func buildSingle(shared: [TableInfo],
                                    face: FaceInfo) -> Data? {
        let tables = shared + [TableInfo(tag: "name", data: face.nameTable)]
        let directorySize = 12 + tables.count * 16
        var cursor = pad4(directorySize)
        var offsets: [Int] = []
        for table in tables {
            offsets.append(cursor)
            cursor = pad4(cursor + table.data.count)
        }
        var out = Data(count: cursor)
        let records = tables.enumerated().map { index, table in
            (tag: table.tag, checksum: checksum(table.data),
             offset: offsets[index], length: table.data.count)
        }
        writeDirectory(&out, at: 0, records: records)
        for (index, table) in tables.enumerated() {
            out.replaceSubrange(
                out.startIndex + offsets[index]
                    ..< out.startIndex + offsets[index] + table.data.count,
                with: table.data)
        }
        return out
    }

    private static func buildCollection(shared: [TableInfo],
                                        faces: [FaceInfo]) -> Data? {
        let tablesPerFace = shared.count + 1
        let directorySize = 12 + tablesPerFace * 16
        let headerSize = 12 + faces.count * 4
        var cursor = pad4(headerSize + faces.count * directorySize)
        var sharedOffsets: [Int] = []
        for table in shared {
            sharedOffsets.append(cursor)
            cursor = pad4(cursor + table.data.count)
        }
        var nameOffsets: [Int] = []
        for face in faces {
            nameOffsets.append(cursor)
            cursor = pad4(cursor + face.nameTable.count)
        }
        var out = Data(count: cursor)
        out.replaceSubrange(out.startIndex ..< out.startIndex + 4,
                            with: Array("ttcf".utf8))
        writeU32(&out, 4, 0x00010000)
        writeU32(&out, 8, faces.count)
        for index in faces.indices {
            writeU32(&out, 12 + index * 4, headerSize + index * directorySize)
        }
        for (faceIndex, face) in faces.enumerated() {
            var records = shared.enumerated().map { index, table in
                (tag: table.tag, checksum: checksum(table.data),
                 offset: sharedOffsets[index], length: table.data.count)
            }
            records.append((tag: "name",
                            checksum: checksum(face.nameTable),
                            offset: nameOffsets[faceIndex],
                            length: face.nameTable.count))
            writeDirectory(&out,
                           at: headerSize + faceIndex * directorySize,
                           records: records)
        }
        for (index, table) in shared.enumerated() {
            out.replaceSubrange(
                out.startIndex + sharedOffsets[index]
                    ..< out.startIndex + sharedOffsets[index] + table.data.count,
                with: table.data)
        }
        for (index, face) in faces.enumerated() {
            out.replaceSubrange(
                out.startIndex + nameOffsets[index]
                    ..< out.startIndex + nameOffsets[index] + face.nameTable.count,
                with: face.nameTable)
        }
        return out
    }
}
