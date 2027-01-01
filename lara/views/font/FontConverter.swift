//
//  FontConverter.swift
//  松果字体：应用前自动转换字体
//
//  1) SFUI 只清零 trak tracking、不改字宽不删表：云端 SFUI 沿用
//     原版 SF 的 trak 值（UPM 2048 下 17pt 为 -52），但文件 UPM
//     已变成 256/512/1000 等，trak 没跟着缩放，系统按 -52/256
//     ≈-0.2em 叠加，英文/数字 pitch 被压到字形宽以下黏成一团
//     （35 款云端字体 30 款 UPM≠2048，全部中招）。清零后字宽
//     回到字体原设计。苹方 TTC 做中文收紧+advance 减半补偿。
//  2) 苹方双槽位：本文件只服务兼容路径——云端旧格式（fonts.json
//     只有 url）和本地原始字体导入，应用时从主字体现场生成
//     112 face 的 PingFangUI.ttc（公开名 + 系统私有
//     .PingFangUIText/.PingFangUIDisplay 名），中文才能生效。
//     新格式字体包（package zip）电脑已预拆双槽位，解包直接
//     覆写，绝不走这里现转（2026-12-31 十一拍板，1.4.0 落地）。
//
//  转换结果缓存到 Documents/ConvertedFonts，源文件没变就复用。
//  转换失败时回退用原文件，不挡应用。
//

import Foundation

enum FontConverter {

    // MARK: - 对外入口

    /// SFUI 只清零 trak（治英文/数字黏连）；苹方槽一律由本地 App
    /// 从主字体现场生成再做中文减半，云端/本地同一套拆法。
    static func convert(sfui: URL) -> (sfui: URL, pingfang: URL?) {
        let fixedSFUI = cachedTrakZeroed(sfui) ?? sfui
        return (fixedSFUI, cachedGeneratedPingFang(from: sfui))
    }

    /// 是否有足够中文覆盖。参考 App 导入时先看中文覆盖，再决定
    /// 普通中文字体转 PingFangUI，还是标为“其他”。
    static func hasChineseCoverage(_ data: Data) -> Bool {
        guard let faceList = faces(data), !faceList.isEmpty else { return false }
        let common = "的一是了不人在有他这为之大来以个中上们到说国和地也子时道出而要于就下得可你年生自会那后能对着事其里所去行过家十用发天如然作方成者多日都三小军二无同么经法当起与好看学进种将还分此心前面又定见只主没公从"
        var bestCommon = 0
        var bestHan = 0
        for face in faceList {
            guard let cmap = parseCmap(data, face) else { continue }
            let covered = common.unicodeScalars.filter { cmap[Int($0.value)] != nil }.count
            let han = cmap.keys.filter { glyphClass($0) == .han }.count
            bestCommon = max(bestCommon, covered)
            bestHan = max(bestHan, han)
        }
        return bestCommon >= 40 || bestHan >= 500
    }

    /// 已是特殊用途成品、但文件名不是系统完整名时不强行转换。
    /// 例如 MaShanZheng-SFUI.ttf 保留原名并标“其他”。
    static func isSpecialPurposeFilename(_ filename: String) -> Bool {
        let exact: Set<String> = [
            "PingFangUI.ttc", "SFUI.ttf", "SFUIItalic.ttf",
            "ADTNumeric.ttc", "SFUIRounded.ttf",
            "SFProRoundedStatusBar.ttf", "Keycaps.ttc",
            "CJKSymbolsFallback.ttc"
        ]
        if exact.contains(filename) { return false }
        let lower = filename.lowercased()
        return ["sfui", "pingfang", "adtnumeric", "cjksymbolsfallback",
                "sfuimono", "sfuirounded", "sfprorounded", "keycaps"]
                .contains { lower.contains($0) }
    }

    /// CFF 结构 OTF（OTTO）：本地生成不了 glyf 中文文件，
    /// 导入时明确提示，不写坏文件。
    static func isCFF(_ data: Data) -> Bool {
        if tag(data, 0) == "OTTO" { return true }
        guard tag(data, 0) == "ttcf",
              let faceList = faces(data), let first = faceList.first
        else { return false }
        return first.tables["CFF "] != nil && first.tables["glyf"] == nil
    }

    /// 从普通字体生成英文数字槽。照参考 App 只留拉丁子集
    /// （字母/数字/标点），文件从几 MB 瘦到几百 KB，
    /// 电池/状态栏小槽才装得下；中文走 PingFangUI 全量。
    static func makeSFUI(from data: Data) -> Data? {
        let extracted = tag(data, 0) == "ttcf" ? extractBestFace(from: data) : data
        guard let extracted, tag(extracted, 0) != "OTTO" else { return nil }
        let source = latinSubset(extracted) ?? extracted
        let rebuilt = rebuildSFUI(source)
        let base = (rebuilt != nil && rebuilt!.count <= source.count) ? rebuilt! : source
        return patchSFUI(base) ?? base
    }

    /// 拉丁子集：保留拉丁/数字/常用标点字形，其余字形清空
    /// （glyph 编号不变，cmap/hmtx 不动，复合字形组件闭包保留）。
    static func latinSubset(_ input: Data) -> Data? {
        guard tag(input, 0) != "ttcf", tag(input, 0) != "OTTO",
              let face = faces(input)?.first,
              let glyf = face.tables["glyf"], let loca = face.tables["loca"],
              let head = face.tables["head"], let maxp = face.tables["maxp"],
              let cmap = parseCmap(input, face)
        else { return nil }
        let numGlyphs = u16(input, maxp.offset + 4)
        guard numGlyphs > 0 else { return nil }
        func keepCodepoint(_ cp: Int) -> Bool {
            (0x20...0x24F).contains(cp) || (0x2000...0x206F).contains(cp)
                || (0x3000...0x303F).contains(cp)
                || (0xFF00...0xFF65).contains(cp)
                || cp == 0x00A0 || cp == 0x2212 || cp == 0x00B7
        }
        var keep = Set<Int>([0])
        for (cp, gid) in cmap where keepCodepoint(cp) && gid < numGlyphs {
            keep.insert(gid)
        }
        let longLoca = i16(input, head.offset + 50) != 0
        func glyphRange(_ gid: Int) -> (Int, Int)? {
            let a: Int, b: Int
            if longLoca {
                a = u32(input, loca.offset + gid * 4)
                b = u32(input, loca.offset + (gid + 1) * 4)
            } else {
                a = u16(input, loca.offset + gid * 2) * 2
                b = u16(input, loca.offset + (gid + 1) * 2) * 2
            }
            guard b >= a, glyf.offset + b <= input.count else { return nil }
            return (a, b)
        }
        // 复合字形组件闭包：组件被清掉会让字母缺笔画。
        var queue = Array(keep)
        while let gid = queue.popLast() {
            guard let (a, b) = glyphRange(gid), b - a >= 10 else { continue }
            let start = glyf.offset + a
            guard i16(input, start) < 0 else { continue }
            var cursor = start + 10
            var more = true
            while more, cursor + 4 <= glyf.offset + b {
                let flags = u16(input, cursor)
                let component = u16(input, cursor + 2)
                if component < numGlyphs, !keep.contains(component) {
                    keep.insert(component)
                    queue.append(component)
                }
                cursor += 4
                cursor += (flags & 0x0001) != 0 ? 4 : 2
                if (flags & 0x0008) != 0 { cursor += 2 }
                else if (flags & 0x0040) != 0 { cursor += 4 }
                else if (flags & 0x0080) != 0 { cursor += 8 }
                more = (flags & 0x0020) != 0
            }
        }
        // 重建 glyf/loca：保留字形原样搬，未保留的清空。
        var newGlyf = Data()
        var newLoca = Data(count: (numGlyphs + 1) * 4)
        for gid in 0..<numGlyphs {
            putU32(&newLoca, gid * 4, UInt32(newGlyf.count))
            if keep.contains(gid), let (a, b) = glyphRange(gid), b > a {
                newGlyf.append(Data(input[(glyf.offset + a)..<(glyf.offset + b)]))
                while newGlyf.count % 4 != 0 { newGlyf.append(0) }
            }
        }
        putU32(&newLoca, numGlyphs * 4, UInt32(newGlyf.count))
        guard newGlyf.count < glyf.length else { return nil }
        // 重组整文件：换 glyf/loca，loca 改长格式，其余表原样。
        var tables: [(tag: String, data: Data)] = []
        for (t, info) in face.tables where t != "DSIG" {
            guard info.offset + info.length <= input.count else { return nil }
            var d = Data(input[info.offset..<(info.offset + info.length)])
            if t == "glyf" { d = newGlyf }
            if t == "loca" { d = newLoca }
            if t == "head", d.count >= 52 {
                putU32(&d, 8, 0)
                putU16(&d, 50, 1)
            }
            tables.append((t, d))
        }
        tables.sort { $0.tag < $1.tag }
        var pow2 = 1, entrySelector = 0
        while pow2 * 2 <= tables.count { pow2 *= 2; entrySelector += 1 }
        var cursor = 12 + tables.count * 16
        var offsets: [Int] = []
        for t in tables {
            cursor = (cursor + 3) & ~3
            offsets.append(cursor)
            cursor += t.data.count
        }
        var out = Data(count: cursor)
        out.replaceSubrange(0..<4, with: Array(input[0..<4]))
        putU16(&out, 4, tables.count)
        putU16(&out, 6, pow2 * 16)
        putU16(&out, 8, entrySelector)
        putU16(&out, 10, tables.count * 16 - pow2 * 16)
        var headOffset: Int?
        for (i, t) in tables.enumerated() {
            out.replaceSubrange(offsets[i]..<(offsets[i] + t.data.count), with: t.data)
            let entry = 12 + i * 16
            out.replaceSubrange(entry..<(entry + 4), with: Array(t.tag.utf8))
            putU32(&out, entry + 4, checksum(out, offsets[i], t.data.count))
            putU32(&out, entry + 8, UInt32(offsets[i]))
            putU32(&out, entry + 12, UInt32(t.data.count))
            if t.tag == "head" { headOffset = offsets[i] }
        }
        if let headOffset {
            putU32(&out, headOffset + 8,
                   0xB1B0AFBA &- checksum(out, 0, out.count))
        }
        laramgr.shared.logmsg(
            "[font-conv] 拉丁子集 \(input.count)->\(out.count)字节 保留字形\(keep.count)")
        return out
    }

    /// 生成锁屏数字 TTC。内部结构沿用来源字体的最佳 face；
    /// 是否只影响锁屏大时钟仍须实机验证。
    static func makeLockTTC(from data: Data) -> Data? {
        // 锁屏只用数字/冒号：先拉丁子集瘦身，应用时再按系统
        // 13 个时钟 face 名单骨架生成。
        let extracted = tag(data, 0) == "ttcf" ? extractBestFace(from: data) : data
        guard let extracted else { return nil }
        return makeSingleFaceTTC(from: latinSubset(extracted) ?? extracted)
    }

    /// 生成键盘 Keycaps.ttc。公开证据只确认目标文件名与路径，
    /// 内部 face 名/字重结构未确认；这里沿用来源最佳 face，
    /// 不改名冒充系统结构，实际生效范围待实机验证。
    static func makeKeyboardTTC(from data: Data) -> Data? {
        makeSingleFaceTTC(from: data)
    }

    private static func makeSingleFaceTTC(from data: Data) -> Data? {
        guard var face = extractBestFace(from: data),
              let parsed = faces(face)?.first else { return nil }
        // TTC 内表偏移是相对 TTC 文件头的绝对偏移。v1.5.2 只拼了
        // 16 字节头没平移表目录偏移，name/cmap 全错位 16 字节，
        // CoreText 读不出字形（锁屏实测失败根因）。逐表 +16。
        for (_, table) in parsed.tables {
            putU32(&face, table.entry + 8, UInt32(table.offset + 16))
        }
        if let head = parsed.tables["head"] {
            putU32(&face, head.offset + 8, 0)
        }
        var out = Data(count: 16)
        out.replaceSubrange(0..<4, with: Array("ttcf".utf8))
        putU32(&out, 4, 0x00010000)
        putU32(&out, 8, 1)
        putU32(&out, 12, 16)
        out.append(face)
        return out
    }

    /// 生成电池/状态栏圆体数字槽（拉丁子集，两个槽共用同一生成）。
    static func makeBatteryFont(from data: Data) -> Data? {
        makeSFUI(from: data)
    }

    /// 修复直接导入的 PingFangUI.ttc：结构齐全时只修字宽；
    /// 缺系统私有 face 名或 face 太少时，抽最佳 face 重新生成。
    static func repairPingFangUI(_ data: Data) -> Data? {
        if tag(data, 0) == "ttcf", let faceList = faces(data) {
            func containsUTF16BE(_ text: String) -> Bool {
                var needle = Data()
                for unit in text.utf16 {
                    needle.append(UInt8(unit >> 8))
                    needle.append(UInt8(unit & 0xFF))
                }
                return data.range(of: needle) != nil
            }
            let hasPrivateNames = containsUTF16BE(".PingFangUIText")
                && containsUTF16BE(".PingFangUIDisplay")
            if faceList.count >= 28, hasPrivateNames {
                return patchWidths(data) ?? data
            }
            guard let face = extractBestFace(from: data),
                  let generated = makePingFangTTC(from: face) else { return nil }
            return patchWidths(generated) ?? generated
        }
        guard let generated = makePingFangTTC(from: data) else { return nil }
        return patchWidths(generated) ?? generated
    }

    /// 普通中文 TTF / 旧 PingFang.ttc 转 PingFangUI.ttc。
    static func makePingFangUI(from data: Data) -> Data? {
        if tag(data, 0) == "ttcf" { return repairPingFangUI(data) }
        guard let generated = makePingFangTTC(from: data) else { return nil }
        return patchWidths(generated) ?? generated
    }

    /// 按百分比缩放显示大小：反向调整 unitsPerEm，字形和字宽
    /// 一起等比变化。每次都从组内原文件生成，不叠加缩放。
    static func scaleFont(_ data: Data, percent: Int) -> Data? {
        let clamped = min(120, max(80, percent))
        if clamped == 100 { return data }
        guard let faceList = faces(data), !faceList.isEmpty else { return nil }
        var out = data
        var headOffsets = Set<Int>()
        for face in faceList {
            guard let head = face.tables["head"],
                  head.offset + 20 <= out.count,
                  !headOffsets.contains(head.offset) else { continue }
            headOffsets.insert(head.offset)
            let upm = max(1, u16(out, head.offset + 18))
            let scaledUPM = max(16, min(16384,
                Int((Double(upm) * 100.0 / Double(clamped)).rounded())))
            putU16(&out, head.offset + 18, scaledUPM)
            putU32(&out, head.offset + 8, 0)
        }
        guard !headOffsets.isEmpty else { return nil }
        // 更新各 face 目录里 head 表校验和。
        for face in faceList {
            guard let head = face.tables["head"] else { continue }
            putU32(&out, head.entry + 4,
                   checksum(out, head.offset, head.length))
        }
        return out
    }

    /// 从 TTC 抽中文覆盖最好的 face，重建成独立 TTF 数据。
    static func extractBestFace(from data: Data) -> Data? {
        guard let faceList = faces(data), !faceList.isEmpty else { return nil }
        if tag(data, 0) != "ttcf" { return data }
        var bestIndex = 0
        var bestScore = -1
        for (index, face) in faceList.enumerated() {
            let cmap = parseCmap(data, face) ?? [:]
            let han = cmap.keys.filter { glyphClass($0) == .han }.count
            let score = han * 10 + cmap.count
            if score > bestScore {
                bestScore = score
                bestIndex = index
            }
        }
        let face = faceList[bestIndex]
        var tables: [(tag: String, data: Data)] = []
        for (tableTag, info) in face.tables where tableTag != "DSIG" {
            guard info.offset + info.length <= data.count else { return nil }
            tables.append((tableTag,
                           Data(data[info.offset..<(info.offset + info.length)])))
        }
        guard tables.contains(where: { $0.tag == "glyf" }),
              tables.contains(where: { $0.tag == "cmap" }) else { return nil }
        tables.sort { $0.tag < $1.tag }
        var pow2 = 1
        var entrySelector = 0
        while pow2 * 2 <= tables.count { pow2 *= 2; entrySelector += 1 }
        var cursor = 12 + tables.count * 16
        var offsets: [Int] = []
        for table in tables {
            cursor = (cursor + 3) & ~3
            offsets.append(cursor)
            cursor += table.data.count
        }
        var out = Data(count: cursor)
        out.replaceSubrange(0..<4, with: Array([0, 1, 0, 0]))
        putU16(&out, 4, tables.count)
        putU16(&out, 6, pow2 * 16)
        putU16(&out, 8, entrySelector)
        putU16(&out, 10, tables.count * 16 - pow2 * 16)
        var headOffset: Int?
        for (index, table) in tables.enumerated() {
            var tableData = table.data
            if table.tag == "head", tableData.count >= 12 {
                putU32(&tableData, 8, 0)
                headOffset = offsets[index]
            }
            out.replaceSubrange(offsets[index]..<(offsets[index] + tableData.count),
                                with: tableData)
            let entry = 12 + index * 16
            out.replaceSubrange(entry..<(entry + 4), with: Array(table.tag.utf8))
            putU32(&out, entry + 4,
                   checksum(out, offsets[index], tableData.count))
            putU32(&out, entry + 8, UInt32(offsets[index]))
            putU32(&out, entry + 12, UInt32(tableData.count))
        }
        if let headOffset {
            let adjustment = 0xB1B0AFBA &- checksum(out, 0, out.count)
            putU32(&out, headOffset + 8, adjustment)
        }
        return out
    }

    /// SFUI trak tracking 清零（原地改数值，不改名不删表，
    /// 目录顺序和其余表一律不动）。无 trak 或失败返回 nil 用原文件。
    private static func cachedTrakZeroed(_ source: URL) -> URL? {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? "ttf" : source.pathExtension
        let cache = cacheDir.appendingPathComponent("\(base)-SFUI-conv18.\(ext)")
        if isFresh(cache, than: source) { return cache }
        guard let data = try? Data(contentsOf: source) else { return nil }
        // 先重建 SFUI（标点墨迹左移+hmtx 展开，见 rebuildSFUI），
        // 重建失败或超原文件大小时回退原地 patch。
        let rebuilt = rebuildSFUI(data)
        let baseData = (rebuilt != nil && rebuilt!.count <= data.count) ? rebuilt! : data
        guard let patched = patchSFUI(baseData) ?? (baseData == data ? nil : baseData) else { return nil }
        do {
            try patched.write(to: cache, options: .atomic)
            laramgr.shared.logmsg("[font-conv] SFUI 已修正(trak清零+wdth中和+英文放宽) \(source.lastPathComponent) -> \(cache.lastPathComponent)")
            return cache
        } catch {
            laramgr.shared.logmsg("[font-conv] SFUI 转换缓存写入失败: \(error.localizedDescription)")
            return nil
        }
    }


    /// SFUI 整批修正（原地改数值，不删表不改名）：trak 清零 +
    /// wdth 可变轴中和（防系统按压缩宽度缩放英文 pitch，云端黏连）+
    /// 英文/数字字宽放宽到墨迹占宽 0.80（治贴紧）。本地字体走同一套。
    static func patchSFUI(_ input: Data) -> Data? {
        guard tag(input, 0) != "ttcf", let face = faces(input)?.first else { return nil }
        var data = zeroTrak(input) ?? input
        var touched: [(entry: Int, offset: Int, length: Int)] = []
        // wdth 轴中和：fvar min/max 收拢到 default，实例坐标改 default，
        // avar 对应轴映射输出全置 0。
        if let fvar = face.tables["fvar"] {
            let axesOff = fvar.offset + u16(data, fvar.offset + 4)
            let axisCount = u16(data, fvar.offset + 8)
            let axisSize = u16(data, fvar.offset + 10)
            let instCount = u16(data, fvar.offset + 12)
            let instSize = u16(data, fvar.offset + 14)
            for a in 0..<axisCount {
                let rec = axesOff + a * axisSize
                guard tag(data, rec) == "wdth" else { continue }
                let def = u32(data, rec + 8)
                putU32(&data, rec + 4, UInt32(def))
                putU32(&data, rec + 12, UInt32(def))
                let instBase = axesOff + axisCount * axisSize
                for i in 0..<instCount {
                    let coord = instBase + i * instSize + 4 + a * 4
                    if coord + 4 <= fvar.offset + fvar.length { putU32(&data, coord, UInt32(def)) }
                }
                if let avar = face.tables["avar"] {
                    var p = avar.offset + 8
                    for ax in 0..<axisCount {
                        let pairs = u16(data, p); p += 2
                        for _ in 0..<pairs {
                            if ax == a { putU16(&data, p + 2, 0) }
                            p += 4
                        }
                    }
                    touched.append(avar)
                }
                touched.append(fvar)
                laramgr.shared.logmsg("[font-conv] wdth 轴中和")
            }
        }
        // 英文/数字放宽 + 空格保底
        if let hmtx = face.tables["hmtx"], let hhea = face.tables["hhea"],
           let maxp = face.tables["maxp"], let head = face.tables["head"],
           let glyf = face.tables["glyf"], let loca = face.tables["loca"],
           let cmap = parseCmap(data, face) {
            let upm = max(1, u16(data, head.offset + 18))
            let numGlyphs = u16(data, maxp.offset + 4)
            let nH = max(1, u16(data, hhea.offset + 34))
            let locaFormat = i16(data, head.offset + 50)
            func bboxW(_ gid: Int) -> Int? {
                guard gid >= 0, gid < numGlyphs else { return nil }
                let start: Int, end: Int
                if locaFormat == 0 {
                    start = u16(data, loca.offset + gid * 2) * 2
                    end = u16(data, loca.offset + (gid + 1) * 2) * 2
                } else {
                    start = u32(data, loca.offset + gid * 4)
                    end = u32(data, loca.offset + (gid + 1) * 4)
                }
                guard end > start, start + 10 <= glyf.length else { return nil }
                let g = glyf.offset + start
                let w = i16(data, g + 6) - i16(data, g + 2)
                return w > 0 ? w : nil
            }
            func bboxXMax(_ gid: Int) -> Int? {
                guard gid >= 0, gid < numGlyphs else { return nil }
                let start: Int, end: Int
                if locaFormat == 0 {
                    start = u16(data, loca.offset + gid * 2) * 2
                    end = u16(data, loca.offset + (gid + 1) * 2) * 2
                } else {
                    start = u32(data, loca.offset + gid * 4)
                    end = u32(data, loca.offset + (gid + 1) * 4)
                }
                guard end > start, start + 10 <= glyf.length else { return nil }
                return i16(data, glyf.offset + start + 6)
            }
            var entryValue: [Int: Int] = [:]
            for (cp, gid) in cmap where (0x20...0x24F).contains(cp) {
                let old = u16(data, hmtx.offset + min(gid, nH - 1) * 4)
                guard old > 0 else { continue }
                var new = old
                if cp == 0x20 {
                    new = max(old, Int(Double(upm) * 0.28))
                } else if let w = bboxW(gid) {
                    let desired = Double(w) / 0.80
                    if desired > Double(old) {
                        new = Int(min(desired, Double(old) * 1.5).rounded())
                    }
                }
                if new > old {
                    let off = hmtx.offset + min(gid, nH - 1) * 4
                    entryValue[off] = max(entryValue[off] ?? 0, new)
                }
            }
            for (off, v) in entryValue { putU16(&data, off, v) }
            // CJK 标点在 SFUI 槽也收紧占位：系统排标点可能走 SFUI 槽，
            // 只改苹方槽标点 pitch 不变、后面空一大截（1.2.7 实测）。
            // 目标 pitch = 墨迹右缘 + 0.08em，下限 0.45em 上限原宽，
            // 不减半（SFUI 槽不放大）。与汉字共用 hmtx 条目的跳过防串位。
            var hanEntries = Set<Int>()
            for (cp, gid) in cmap where glyphClass(cp) == .han || glyphClass(cp) == .kana {
                hanEntries.insert(hmtx.offset + min(gid, nH - 1) * 4)
            }
            var punctCount = 0
            for (cp, gid) in cmap where glyphClass(cp) == .punct && gid < nH {
                let off = hmtx.offset + gid * 4
                guard !hanEntries.contains(off) else { continue }
                let old = u16(data, off)
                guard old > 0, let w = bboxW(gid) else { continue }
                // 墨迹已在重建时左移到 0.06em，字宽按墨迹宽+0.12em 收
                let target = min(old, max(Int(Double(upm) * 0.30),
                                          w + Int(Double(upm) * 0.12)))
                if target < old {
                    putU16(&data, off, target)
                    punctCount += 1
                }
            }
            if !entryValue.isEmpty || punctCount > 0 { touched.append(hmtx) }
            laramgr.shared.logmsg("[font-conv] SFUI 英文放宽条目 \(entryValue.count) 标点收紧 \(punctCount)")
        }
        var done = Set<Int>()
        for t in touched where !done.contains(t.entry) {
            done.insert(t.entry)
            putU32(&data, t.entry + 4, checksum(data, t.offset, t.length))
        }
        return data == input ? nil : data
    }

    static func zeroTrak(_ input: Data) -> Data? {
        guard tag(input, 0) != "ttcf",
              let face = faces(input)?.first,
              let trak = face.tables["trak"] else { return nil }
        var data = input
        var zeroed = 0
        // trak 头：version(4) format(2) horizOffset(2) vertOffset(2)
        for trackDataOffset in [u16(data, trak.offset + 6), u16(data, trak.offset + 8)] where trackDataOffset > 0 {
            let base = trak.offset + trackDataOffset
            guard base + 8 <= trak.offset + trak.length else { continue }
            let nTracks = u16(data, base), nSizes = u16(data, base + 2)
            guard nTracks < 64, nSizes < 256 else { continue }
            for i in 0..<nTracks {
                let rec = base + 8 + i * 8
                guard rec + 8 <= trak.offset + trak.length else { continue }
                // TrackTableEntry: track(Fixed) nameIndex offset
                let values = trak.offset + u16(data, rec + 6)
                for s in 0..<nSizes where values + s * 2 + 2 <= trak.offset + trak.length {
                    if u16(data, values + s * 2) != 0 { zeroed += 1 }
                    putU16(&data, values + s * 2, 0)
                }
            }
        }
        guard zeroed > 0 else { return nil }
        putU32(&data, trak.entry + 4, checksum(data, trak.offset, trak.length))
        laramgr.shared.logmsg("[font-conv] trak tracking 清零 \(zeroed) 个值")
        return data
    }

    private static var cacheDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ConvertedFonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func isFresh(_ cache: URL, than source: URL) -> Bool {
        let fm = FileManager.default
        guard let c = try? fm.attributesOfItem(atPath: cache.path),
              let s = try? fm.attributesOfItem(atPath: source.path),
              let cDate = c[.modificationDate] as? Date,
              let sDate = s[.modificationDate] as? Date,
              let cSize = c[.size] as? NSNumber, cSize.intValue > 0
        else { return false }
        return cDate >= sDate
    }

    private static func cachedGeneratedPingFang(from sfui: URL) -> URL? {
        let base = sfui.deletingPathExtension().lastPathComponent
        let cache = cacheDir.appendingPathComponent("\(base)-PingFangUI-conv18.ttc")
        if isFresh(cache, than: sfui) { return cache }
        guard let data = try? Data(contentsOf: sfui),
              let generated = makePingFangTTC(from: data) else {
            laramgr.shared.logmsg("[font-conv] 苹方槽生成失败（可能是 CFF/OTF 字体），中文可能不生效")
            return nil
        }
        let ttc = patchWidths(generated) ?? generated
        do {
            try ttc.write(to: cache, options: .atomic)
            laramgr.shared.logmsg("[font-conv] 苹方槽已生成 \(cache.lastPathComponent) \(ttc.count)字节")
            return cache
        } catch {
            laramgr.shared.logmsg("[font-conv] 苹方槽缓存写入失败: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - 字节工具（大端）

    private static func u16(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 2 <= d.count else { return 0 }
        return Int(d[o]) << 8 | Int(d[o + 1])
    }
    private static func i16(_ d: Data, _ o: Int) -> Int {
        let v = u16(d, o); return v >= 0x8000 ? v - 0x10000 : v
    }
    private static func u32(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 4 <= d.count else { return 0 }
        return Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3])
    }
    private static func putU16(_ d: inout Data, _ o: Int, _ v: Int) {
        guard o >= 0, o + 2 <= d.count else { return }
        d[o] = UInt8((v >> 8) & 0xFF); d[o + 1] = UInt8(v & 0xFF)
    }
    private static func putU32(_ d: inout Data, _ o: Int, _ v: UInt32) {
        guard o >= 0, o + 4 <= d.count else { return }
        d[o] = UInt8((v >> 24) & 0xFF); d[o + 1] = UInt8((v >> 16) & 0xFF)
        d[o + 2] = UInt8((v >> 8) & 0xFF); d[o + 3] = UInt8(v & 0xFF)
    }
    private static func tag(_ d: Data, _ o: Int) -> String {
        guard o >= 0, o + 4 <= d.count else { return "" }
        return String(bytes: d[o..<(o + 4)], encoding: .ascii) ?? ""
    }
    private static func checksum(_ d: Data, _ offset: Int, _ length: Int) -> UInt32 {
        var sum: UInt32 = 0
        var i = 0
        while i < length {
            var word: UInt32 = 0
            for k in 0..<4 {
                word <<= 8
                if i + k < length, offset + i + k < d.count {
                    word |= UInt32(d[offset + i + k])
                }
            }
            sum = sum &+ word
            i += 4
        }
        return sum
    }

    private struct Face {
        let dirOffset: Int
        var tables: [String: (entry: Int, offset: Int, length: Int)] = [:]
    }

    private static func faces(_ d: Data) -> [Face]? {
        var offsets: [Int] = []
        if tag(d, 0) == "ttcf" {
            let n = u32(d, 8)
            guard n > 0, n < 1024 else { return nil }
            for i in 0..<n { offsets.append(u32(d, 12 + i * 4)) }
        } else {
            offsets = [0]
        }
        var result: [Face] = []
        for off in offsets {
            guard off + 12 <= d.count else { return nil }
            var face = Face(dirOffset: off)
            let numTables = u16(d, off + 4)
            for i in 0..<numTables {
                let entry = off + 12 + i * 16
                guard entry + 16 <= d.count else { return nil }
                face.tables[tag(d, entry)] = (entry, u32(d, entry + 8), u32(d, entry + 12))
            }
            result.append(face)
        }
        return result
    }

    /// cmap 解析：优先 format12，其次 format4。返回 codepoint -> glyphID。
    private static func parseCmap(_ d: Data, _ face: Face) -> [Int: Int]? {
        guard let cmap = face.tables["cmap"] else { return nil }
        let base = cmap.offset
        let num = u16(d, base + 2)
        var best: (score: Int, offset: Int) = (-1, 0)
        for i in 0..<num {
            let rec = base + 4 + i * 8
            let platform = u16(d, rec), encoding = u16(d, rec + 2)
            let sub = base + u32(d, rec + 4)
            let format = u16(d, sub)
            var score = -1
            if format == 12 { score = platform == 3 && encoding == 10 ? 40 : 30 }
            if format == 4 { score = platform == 3 && encoding == 1 ? 20 : 10 }
            if score > best.score { best = (score, sub) }
        }
        guard best.score >= 0 else { return nil }
        var map: [Int: Int] = [:]
        let sub = best.offset
        if u16(d, sub) == 12 {
            let groups = u32(d, sub + 12)
            for g in 0..<groups {
                let rec = sub + 16 + g * 12
                let start = u32(d, rec), end = u32(d, rec + 4), gid = u32(d, rec + 8)
                guard end >= start, end - start < 0x30000 else { continue }
                for cp in start...end { map[cp] = gid + (cp - start) }
            }
        } else {
            let segCount = u16(d, sub + 6) / 2
            let endBase = sub + 14
            let startBase = endBase + segCount * 2 + 2
            let deltaBase = startBase + segCount * 2
            let rangeBase = deltaBase + segCount * 2
            for s in 0..<segCount {
                let end = u16(d, endBase + s * 2), start = u16(d, startBase + s * 2)
                let delta = i16(d, deltaBase + s * 2), rangeOff = u16(d, rangeBase + s * 2)
                guard end >= start else { continue }
                for cp in start...end where cp != 0xFFFF {
                    var gid = 0
                    if rangeOff == 0 {
                        gid = (cp + delta) & 0xFFFF
                    } else {
                        let glyphIndexOffset = rangeBase + s * 2 + rangeOff + (cp - start) * 2
                        let g = u16(d, glyphIndexOffset)
                        if g != 0 { gid = (g + delta) & 0xFFFF }
                    }
                    if gid != 0 { map[cp] = gid }
                }
            }
        }
        return map.isEmpty ? nil : map
    }

    // 字形分类：汉字/假名/谚文是全宽字母，苹方槽 advance 被系统
    // 放大约 2 倍，要减半补偿；CJK 标点括号（「」【】（），。等）
    // 系统不放大、还会做标点挤压，跟着减半就会黏成一团（1.2.4
    // 实测投诉），必须拆出来保持原设计字宽。
    private enum GlyphClass: Int {
        case other = 0, punct = 1, kana = 2, han = 3
    }
    private static func glyphClass(_ cp: Int) -> GlyphClass {
        if (0x3400...0x9FFF).contains(cp) || (0xF900...0xFAFF).contains(cp) || cp >= 0x20000 {
            return .han
        }
        if (0x3040...0x30FF).contains(cp) || (0xAC00...0xD7AF).contains(cp) {
            return .kana
        }
        if (0x3000...0x303F).contains(cp) || (0xFF00...0xFF60).contains(cp) {
            return .punct
        }
        return .other
    }
    /// gid -> 分类（同一 gid 被多个码位映射时取优先级最高者，
    /// 按码位排序遍历保证结果确定，不靠字典顺序碰运气）。
    private static func classifyGlyphs(_ cmap: [Int: Int]) -> [Int: GlyphClass] {
        var result: [Int: GlyphClass] = [:]
        for cp in cmap.keys.sorted() {
            guard let gid = cmap[cp] else { continue }
            let cls = glyphClass(cp)
            if let existing = result[gid], existing.rawValue >= cls.rawValue { continue }
            result[gid] = cls
        }
        return result
    }

    // MARK: - 字宽修正

    static func patchWidths(_ input: Data) -> Data? {
        // 只处理苹方 TTC；SFUI 走 zeroTrak 单独清零。
        guard tag(input, 0) == "ttcf",
              var faceList = faces(input), !faceList.isEmpty else { return nil }
        var data = input
        let isTTC = true
        // 共享 hmtx 条目串位检查：nH 很小的字体（如方正系 nH=97）
        // 汉字和标点括号共用最后一个条目，一个条目写不了两个字宽。
        // 冲突时把 hmtx 展开成每字形一条（新表追加到文件尾，更新
        // 各 face 目录指向），汉字减半、标点原宽才能各写各的。
        var expandedHmtx: [Int: (offset: Int, length: Int)] = [:]
        var expandedCount = 0
        for i in faceList.indices {
            let face = faceList[i]
            guard let hmtx = face.tables["hmtx"],
                  let hhea = face.tables["hhea"],
                  let maxp = face.tables["maxp"],
                  let cmap = parseCmap(data, face)
            else { continue }
            let numGlyphs = u16(data, maxp.offset + 4)
            let nH = max(1, u16(data, hhea.offset + 34))
            guard numGlyphs > nH else { continue }
            var entryClasses: [Int: Set<GlyphClass>] = [:]
            for (gid, cls) in classifyGlyphs(cmap) {
                entryClasses[min(gid, nH - 1), default: []].insert(cls)
            }
            let conflict = entryClasses.values.contains {
                ($0.contains(.han) || $0.contains(.kana)) && $0.contains(.punct)
            }
            guard conflict else { continue }
            let newTable: (offset: Int, length: Int)
            if let existing = expandedHmtx[hmtx.offset] {
                newTable = existing
            } else {
                while data.count % 4 != 0 { data.append(0) }
                let newOffset = data.count
                var table = Data(count: numGlyphs * 4)
                for gid in 0..<numGlyphs {
                    let adv = u16(data, hmtx.offset + min(gid, nH - 1) * 4)
                    let lsb = gid < nH
                        ? i16(data, hmtx.offset + gid * 4 + 2)
                        : i16(data, hmtx.offset + nH * 4 + (gid - nH) * 2)
                    putU16(&table, gid * 4, adv)
                    putU16(&table, gid * 4 + 2, lsb & 0xFFFF)
                }
                data.append(table)
                newTable = (newOffset, table.count)
                expandedHmtx[hmtx.offset] = newTable
                expandedCount += 1
            }
            putU32(&data, hmtx.entry + 8, UInt32(newTable.offset))
            putU32(&data, hmtx.entry + 12, UInt32(newTable.length))
            putU16(&data, hhea.offset + 34, numGlyphs)
            faceList[i].tables["hmtx"] = (hmtx.entry, newTable.offset, newTable.length)
        }
        if expandedCount > 0 {
            laramgr.shared.logmsg("[font-conv] hmtx 展开 \(expandedCount) 张表拆汉字/标点共享条目")
        }
        // hmtx 条目偏移 -> (优先级, 新字宽)。只写中文收紧+减半。
        var patchedEntries: [Int: (priority: Int, value: Int)] = [:]
        var touchedTables: [(entry: Int, offset: Int, length: Int)] = []

        for face in faceList {
            guard let cmapTable = face.tables["cmap"],
                  let hmtx = face.tables["hmtx"],
                  let hhea = face.tables["hhea"],
                  let maxp = face.tables["maxp"],
                  let head = face.tables["head"],
                  let glyf = face.tables["glyf"],
                  let loca = face.tables["loca"],
                  let cmap = parseCmap(data, face)
            else { continue }
            _ = cmapTable
            let numGlyphs = u16(data, maxp.offset + 4)
            let nH = max(1, u16(data, hhea.offset + 34))
            let locaFormat = i16(data, head.offset + 50)
            func glyphBBoxWidth(_ gid: Int) -> Int? {
                guard gid >= 0, gid < numGlyphs else { return nil }
                let start: Int, end: Int
                if locaFormat == 0 {
                    start = u16(data, loca.offset + gid * 2) * 2
                    end = u16(data, loca.offset + (gid + 1) * 2) * 2
                } else {
                    start = u32(data, loca.offset + gid * 4)
                    end = u32(data, loca.offset + (gid + 1) * 4)
                }
                guard end > start, start + 10 <= glyf.length else { return nil }
                let g = glyf.offset + start
                let xMin = i16(data, g + 2), xMax = i16(data, g + 6)
                return xMax > xMin ? xMax - xMin : nil
            }
            func advance(_ gid: Int) -> Int {
                u16(data, hmtx.offset + min(gid, nH - 1) * 4)
            }
            // 中文统一字距系数：全字体只用一个系数，绝不逐字算字宽。
            // CJK 原设计就是等宽 advance（实测整表统一值），墨迹宽窄
            // 是字体自己的节奏；逐字按 bbox 宽收紧会把窄字 pitch 压小、
            // 宽字 pitch 拉大，排出来忽粘忽散（1.2.2 实测投诉）。
            // 系数按墨迹占宽中位数对齐目标 0.92：中位数已接近目标的
            // 字体系数≈1，基本保持原设计字距；墨迹偏窄的字体整体
            // 收紧一点，偏宽的整体放宽一点，幅度封顶防跑偏。
            var ratios: [Double] = []
            var seen = Set<Int>()
            for (cp, gid) in cmap where (0x4E00...0x9FFF).contains(cp) && !seen.contains(gid) {
                seen.insert(gid)
                if let w = glyphBBoxWidth(gid), advance(gid) > 0 {
                    ratios.append(Double(w) / Double(advance(gid)))
                }
            }
            var factor = 1.0
            if ratios.count >= 100 {
                let sorted = ratios.sorted()
                let median = sorted[sorted.count / 2]
                factor = min(1.12, max(0.88, median / 0.88))
            }
            var maxAdvance = 0
            let gidClasses = classifyGlyphs(cmap)
            var latinGlyphs = Set<Int>()
            for (cp, gid) in cmap where (0x21...0x24F).contains(cp) {
                latinGlyphs.insert(gid)
            }
            for gid in gidClasses.keys.sorted() {
                guard let cls = gidClasses[gid] else { continue }
                let old = advance(gid)
                guard old > 0 else { continue }
                var new: Int? = nil
                var priority = 1
                if cls == .han || cls == .kana {
                    priority = cls == .han ? 4 : 3
                    // 所有汉字一律同一个系数（共享槽/独立条目同公式）：
                    // 保持等宽节奏，不逐字收紧，免得忽粘忽散。
                    new = max(1, Int((Double(old) * factor).rounded()))
                    // 实机量测（1.1.5 截图）：苹方槽中文 pitch≈2×字形宽，
                    // 而 hmtx advance≈1.02×字形宽，即系统把苹方 CJK
                    // advance 放大约 2 倍。TTC 汉字 advance 减半补偿，
                    // pitch 回到原设计字距（系数≈1 时即原 advance）。
                    if let n = new {
                        new = max(1, Int((Double(n) * 0.5).rounded()))
                    }
                } else if cls == .punct {
                    // 标点占位按墨迹右缘收：原 advance 全宽 1em，
                    // 墨迹只占一部分，后面空一大截（实测投诉）。
                    // 新宽 = xMax + 0.08em，下限 0.45em 上限原宽；
                    // 左括号墨迹靠右，xMax 大自然留够、不黏后字，
                    // 前字侧靠汉字系数放宽拉开。占住条目防串位。
                    priority = 2
                    let upm = max(1, u16(data, head.offset + 18))
                    if let w = glyphBBoxWidth(gid) {
                        // 墨迹已在生成苹方槽时左移到 0.06em，目标 pitch
                        // 按墨迹宽+0.12em 收；系统对苹方槽 advance 放大
                        // 约 2 倍，先算 pitch 再减半写 advance。
                        let pitch = min(old, max(Int(Double(upm) * 0.30),
                                                 w + Int(Double(upm) * 0.12)))
                        new = max(1, Int((Double(pitch) * 0.5).rounded()))
                    } else {
                        new = max(1, Int((Double(old) * 0.5).rounded()))
                    }
                } else if latinGlyphs.contains(gid), gid < nH,
                          let w = glyphBBoxWidth(gid) {
                    // 英文/数字：字形占宽超过 0.86 的放宽到 0.86，
                    // 上限原字宽 1.35 倍，避免贴在一起；原本够宽的不动。
                    let desired = Double(w) / 0.80
                    let pitch = desired > Double(old)
                        ? min(desired, Double(old) * 1.5) : Double(old)
                    new = max(1, Int((pitch * 0.5).rounded()))
                }
                if let new, new != old || priority >= 2 {
                    let entryOffset = hmtx.offset + min(gid, nH - 1) * 4
                    if let existing = patchedEntries[entryOffset] {
                        if priority > existing.priority {
                            patchedEntries[entryOffset] = (priority, new)
                        }
                    } else {
                        patchedEntries[entryOffset] = (priority, new)
                    }
                    maxAdvance = max(maxAdvance, new)
                } else {
                    maxAdvance = max(maxAdvance, old)
                }
            }
            if maxAdvance > 0 {
                putU16(&data, hhea.offset + 10, maxAdvance)
            }
            touchedTables.append(hmtx)
            touchedTables.append(hhea)
        }
        for (offset, patch) in patchedEntries { putU16(&data, offset, patch.value) }
        // 更新被改表的目录校验和（共享表多 face 目录都更新）
        var done = Set<Int>()
        for t in touchedTables where !done.contains(t.entry) {
            done.insert(t.entry)
            putU32(&data, t.entry + 4, checksum(data, t.offset, t.length))
        }
        laramgr.shared.logmsg("[font-conv] patchWidths 条目\(patchedEntries.count) isTTC=\(isTTC)")
        return data
    }


    // MARK: - 生成苹方 TTC

    private static let weights: [(name: String, weightClass: Int)] = [
        ("Ultralight", 100), ("Thin", 200), ("Light", 300), ("Regular", 400),
        ("Medium", 500), ("Semibold", 600), ("Bold", 700),
    ]
    private static let regions: [(code: String, zh: String)] = [
        ("SC", "苹方-简"), ("TC", "苹方-繁"), ("HK", "苹方-港"), ("MO", "苹方-澳"),
    ]

    private static func nameTable(family: String, zhFamily: String, weight: String, psName: String) -> Data {
        // (platform, encoding, language, nameID, string)
        let full = "\(family) \(weight)"
        let records: [(Int, Int, Int, Int, String)] = [
            (3, 1, 0x409, 1, family), (3, 1, 0x409, 2, weight),
            (3, 1, 0x409, 3, psName), (3, 1, 0x409, 4, full),
            (3, 1, 0x409, 6, psName), (3, 1, 0x409, 16, family),
            (3, 1, 0x409, 17, weight), (3, 1, 0x804, 1, zhFamily),
            (3, 1, 0x804, 4, "\(zhFamily) \(weight)"),
        ]
        var storage = Data()
        var entries = Data()
        for (platform, encoding, language, nameID, string) in records {
            let utf16 = Array(string.utf16)
            var bytes = Data()
            for unit in utf16 { bytes.append(UInt8(unit >> 8)); bytes.append(UInt8(unit & 0xFF)) }
            for v in [platform, encoding, language, nameID, bytes.count, storage.count] {
                entries.append(UInt8((v >> 8) & 0xFF)); entries.append(UInt8(v & 0xFF))
            }
            storage.append(bytes)
        }
        var table = Data()
        let header: [Int] = [0, records.count, 6 + records.count * 12]
        for v in header { table.append(UInt8((v >> 8) & 0xFF)); table.append(UInt8(v & 0xFF)) }
        table.append(entries)
        table.append(storage)
        return table
    }


    // MARK: - UPM 规范化到 2048
    // 旧版云端现成苹方包 UPM 一律 2048 且中文正常；1.2.6 改本地
    // 从主字体生成后，包图小白体（UPM 256）中文整串重叠、字形
    // 横向压扁，马善政（UPM 2048）正常。苹方槽按 2048 规范化
    // 生成：缩放 glyf 坐标/hmtx/hhea/head/OS2/post，丢 hinting。
    private static func scaled(_ v: Int, _ scale: Double) -> Int {
        Int((Double(v) * scale).rounded())
    }
    private static func scaleFields(_ data: Data, _ scale: Double,
                                    i16Fields: [Int], u16Fields: [Int] = []) -> Data {
        var d = data
        for o in i16Fields where o + 2 <= d.count {
            putU16(&d, o, scaled(i16(d, o), scale) & 0xFFFF)
        }
        for o in u16Fields where o + 2 <= d.count {
            putU16(&d, o, min(0xFFFF, scaled(u16(d, o), scale)))
        }
        return d
    }
    /// 标点墨迹左移量（输出坐标系）：CJK 标点墨迹在原字体里居中
    /// （如马善政「，」xMin=0.45em、包图 0.40em），只收字宽治不了
    /// 标点前的左空。把墨迹平移到 xMin=0.06em，字宽再按墨迹宽收，
    /// 前后空才一起消失（1.2.8 实测问题依旧的根因）。
    private static func punctTranslations(_ input: Data, _ src: Face,
                                          scale: Double, targetUPM: Int) -> [Int: Int] {
        guard let glyf = src.tables["glyf"], let loca = src.tables["loca"],
              let maxp = src.tables["maxp"], let head = src.tables["head"],
              let cmap = parseCmap(input, src) else { return [:] }
        let numGlyphs = u16(input, maxp.offset + 4)
        let locaFormat = i16(input, head.offset + 50)
        var result: [Int: Int] = [:]
        for (cp, gid) in cmap where glyphClass(cp) == .punct && gid < numGlyphs {
            let start: Int, end: Int
            if locaFormat == 0 {
                start = u16(input, loca.offset + gid * 2) * 2
                end = u16(input, loca.offset + (gid + 1) * 2) * 2
            } else {
                start = u32(input, loca.offset + gid * 4)
                end = u32(input, loca.offset + (gid + 1) * 4)
            }
            guard end > start, start + 10 <= glyf.length else { continue }
            let g = glyf.offset + start
            let xMin = i16(input, g + 2), xMax = i16(input, g + 6)
            guard xMax > xMin else { continue }
            // 开括号（「『【（《〈“‘）墨迹靠右、闭合/句读靠左；
            // pitch=墨迹宽+0.12em 时两侧各留 0.06em，公式对称，
            // 写明分类防以后改 pitch 时把开括号黏到前字上。
            let opening: Set<Int> = [0x3008, 0x300A, 0x300C, 0x300E, 0x3010,
                                     0x3014, 0x3016, 0x3018, 0x301A,
                                     0xFF08, 0xFF3B, 0xFF5B, 0x2018, 0x201C]
            let inkW = scaled(xMax, scale) - scaled(xMin, scale)
            let pitch = max(Int(Double(targetUPM) * 0.30),
                            inkW + Int(Double(targetUPM) * 0.12))
            let targetXMin = opening.contains(cp)
                ? pitch - inkW - Int((Double(targetUPM) * 0.06).rounded())
                : Int((Double(targetUPM) * 0.06).rounded())
            let dx = targetXMin - scaled(xMin, scale)
            if dx != 0 { result[gid] = dx }
        }
        return result
    }

    /// 重建 glyf+loca（长格式）：简单字形坐标缩放重编码（紧凑 delta
    /// 编码，丢 hinting 指令），复合字形缩放组件偏移；punctDX 里的
    /// 字形整体横向平移（标点墨迹左移）。
    private static func scaledGlyfLoca(_ input: Data, _ src: Face,
                                       _ scale: Double,
                                       punctDX: [Int: Int] = [:]) -> (glyf: Data, loca: Data)? {
        guard let glyf = src.tables["glyf"], let loca = src.tables["loca"],
              let maxp = src.tables["maxp"], let head = src.tables["head"]
        else { return nil }
        let numGlyphs = u16(input, maxp.offset + 4)
        let locaFormat = i16(input, head.offset + 50)
        func glyphRange(_ gid: Int) -> (Int, Int) {
            if locaFormat == 0 {
                return (u16(input, loca.offset + gid * 2) * 2,
                        u16(input, loca.offset + (gid + 1) * 2) * 2)
            }
            return (u32(input, loca.offset + gid * 4),
                    u32(input, loca.offset + (gid + 1) * 4))
        }
        var newGlyf = Data()
        var newLoca = Data()
        func appendU32(_ d: inout Data, _ v: Int) {
            d.append(UInt8((v >> 24) & 0xFF)); d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF)); d.append(UInt8(v & 0xFF))
        }
        func appendI16(_ d: inout Data, _ v: Int) {
            let c = max(-32768, min(32767, v))
            d.append(UInt8((c >> 8) & 0xFF)); d.append(UInt8(c & 0xFF))
        }
        for gid in 0..<numGlyphs {
            appendU32(&newLoca, newGlyf.count)
            let (start, end) = glyphRange(gid)
            guard end > start, start + 10 <= glyf.length else { continue }
            let dx = punctDX[gid] ?? 0
            let g = glyf.offset + start
            let numContours = i16(input, g)
            var out = Data()
            appendI16(&out, numContours)
            appendI16(&out, scaled(i16(input, g + 2), scale) + dx)
            appendI16(&out, scaled(i16(input, g + 4), scale))
            appendI16(&out, scaled(i16(input, g + 6), scale) + dx)
            appendI16(&out, scaled(i16(input, g + 8), scale))
            if numContours > 0 {
                guard 10 + numContours * 2 + 2 <= end - start else { continue }
                var p = g + 10
                var endPts: [Int] = []
                for _ in 0..<numContours { endPts.append(u16(input, p)); p += 2 }
                let instrLen = u16(input, p); p += 2 + instrLen
                let pointCount = (endPts.last ?? -1) + 1
                var flags: [Int] = []
                while flags.count < pointCount, p < glyf.offset + end {
                    let f = Int(input[p]); p += 1
                    flags.append(f)
                    if f & 0x08 != 0, p < glyf.offset + end {
                        let rep = Int(input[p]); p += 1
                        for _ in 0..<rep { flags.append(f) }
                    }
                }
                guard flags.count >= pointCount else { continue }
                var need = 0
                for i in 0..<pointCount {
                    let f = flags[i]
                    if f & 0x02 != 0 { need += 1 } else if f & 0x10 == 0 { need += 2 }
                    if f & 0x04 != 0 { need += 1 } else if f & 0x20 == 0 { need += 2 }
                }
                guard p + need <= glyf.offset + end else { continue }
                var xs: [Int] = []; var x = 0
                for i in 0..<pointCount {
                    let f = flags[i]
                    if f & 0x02 != 0 {
                        let d = Int(input[p]); p += 1
                        x += f & 0x10 != 0 ? d : -d
                    } else if f & 0x10 == 0 {
                        x += i16(input, p); p += 2
                    }
                    xs.append(scaled(x, scale) + dx)
                }
                var ys: [Int] = []; var y = 0
                for i in 0..<pointCount {
                    let f = flags[i]
                    if f & 0x04 != 0 {
                        let d = Int(input[p]); p += 1
                        y += f & 0x20 != 0 ? d : -d
                    } else if f & 0x20 == 0 {
                        y += i16(input, p); p += 2
                    }
                    ys.append(scaled(y, scale))
                }
                for e in endPts { appendI16(&out, e) }
                appendI16(&out, 0) // 无 hinting 指令
                // 紧凑 delta 编码（与原字体同级体积，防重建后超大小）
                var newFlags: [Int] = []
                var xBytes = Data(), yBytes = Data()
                var px = 0, py = 0
                for i in 0..<pointCount {
                    var f = flags[i] & 0x01
                    let ddx = xs[i] - px; px = xs[i]
                    if ddx == 0 { f |= 0x10 }
                    else if ddx > 0, ddx <= 255 { f |= 0x12; xBytes.append(UInt8(ddx)) }
                    else if ddx < 0, ddx >= -255 { f |= 0x02; xBytes.append(UInt8(-ddx)) }
                    else { appendI16(&xBytes, ddx) }
                    let ddy = ys[i] - py; py = ys[i]
                    if ddy == 0 { f |= 0x20 }
                    else if ddy > 0, ddy <= 255 { f |= 0x24; yBytes.append(UInt8(ddy)) }
                    else if ddy < 0, ddy >= -255 { f |= 0x04; yBytes.append(UInt8(-ddy)) }
                    else { appendI16(&yBytes, ddy) }
                    newFlags.append(f)
                }
                var fi = 0
                while fi < newFlags.count {
                    var run = 1
                    while fi + run < newFlags.count, newFlags[fi + run] == newFlags[fi], run < 256 {
                        run += 1
                    }
                    if run > 1 {
                        out.append(UInt8(newFlags[fi] | 0x08))
                        out.append(UInt8(run - 1))
                    } else {
                        out.append(UInt8(newFlags[fi]))
                    }
                    fi += run
                }
                out.append(xBytes); out.append(yBytes)
            } else if numContours < 0 {
                var p = g + 10
                var more = true
                var compGuard = 0
                while more, p + 6 <= glyf.offset + end {
                    compGuard += 1
                    guard compGuard <= 64 else { break }
                    var compFlags = u16(input, p)
                    let compGid = u16(input, p + 2); p += 4
                    compFlags &= ~0x0100 // 丢指令标记
                    let isXY = compFlags & 0x0002 != 0
                    var a1: Int, a2: Int
                    if compFlags & 0x0001 != 0 {
                        a1 = i16(input, p); a2 = i16(input, p + 2); p += 4
                    } else {
                        let b1 = Int(input[p]), b2 = Int(input[p + 1]); p += 2
                        a1 = b1 >= 128 ? b1 - 256 : b1
                        a2 = b2 >= 128 ? b2 - 256 : b2
                    }
                    if isXY {
                        a1 = scaled(a1, scale) + dx
                        a2 = scaled(a2, scale)
                        // 平移/缩放后统一用 word 参数，防字节偏移溢出
                        compFlags |= 0x0001
                    }
                    appendI16(&out, compFlags)
                    appendI16(&out, compGid)
                    if compFlags & 0x0001 != 0 {
                        appendI16(&out, a1); appendI16(&out, a2)
                    } else {
                        out.append(UInt8(a1 & 0xFF)); out.append(UInt8(a2 & 0xFF))
                    }
                    let extra = compFlags & 0x0008 != 0 ? 2
                        : compFlags & 0x0040 != 0 ? 4
                        : compFlags & 0x0080 != 0 ? 8 : 0
                    for _ in 0..<extra { out.append(input[p]); p += 1 }
                    more = compFlags & 0x0020 != 0
                }
            }
            newGlyf.append(out)
            while newGlyf.count % 4 != 0 { newGlyf.append(0) }
        }
        appendU32(&newLoca, newGlyf.count)
        return (newGlyf, newLoca)
    }

    /// 重建 SFUI：glyf 重编码（标点墨迹左移）+ hmtx 展开到每字形
    /// 一条。15/35 款云端字体标点 gid 超出 hmtx 条目数（包图
    /// nH=7475、标点 gid=7485），原地 patch 直接跳过标点收紧，
    /// 这是 1.2.8 云端标点大空依旧的另一半根因。其余表原样保留
    /// （fvar/gvar 点数不变仍有效），目录重排+校验和重算。
    static func rebuildSFUI(_ input: Data) -> Data? {
        guard tag(input, 0) != "ttcf", tag(input, 0) != "OTTO",
              let face = faces(input)?.first,
              let head = face.tables["head"], let hhea = face.tables["hhea"],
              let maxp = face.tables["maxp"], let hmtx = face.tables["hmtx"]
        else { return nil }
        let upm = max(1, u16(input, head.offset + 18))
        let numGlyphs = u16(input, maxp.offset + 4)
        let nH = max(1, u16(input, hhea.offset + 34))
        let dxMap = punctTranslations(input, face, scale: 1, targetUPM: upm)
        guard let rebuilt = scaledGlyfLoca(input, face, 1, punctDX: dxMap)
        else { return nil }
        // hmtx 展开：每字形一条，标点 lsb 跟墨迹左移后的 xMin
        var newHmtx = Data(count: numGlyphs * 4)
        for gid in 0..<numGlyphs {
            let adv = u16(input, hmtx.offset + min(gid, nH - 1) * 4)
            var lsb = gid < nH
                ? i16(input, hmtx.offset + gid * 4 + 2)
                : i16(input, hmtx.offset + nH * 4 + (gid - nH) * 2)
            if let dx = dxMap[gid] { lsb += dx }
            putU16(&newHmtx, gid * 4, adv)
            putU16(&newHmtx, gid * 4 + 2, lsb & 0xFFFF)
        }
        var tables: [(tag: String, data: Data)] = []
        for (t, info) in face.tables {
            guard info.offset + info.length <= input.count else { return nil }
            var d = Data(input[info.offset..<(info.offset + info.length)])
            switch t {
            case "glyf": d = rebuilt.glyf
            case "loca": d = rebuilt.loca
            case "hmtx": d = newHmtx
            case "head":
                putU32(&d, 8, 0) // checkSumAdjustment 最后回填
                putU16(&d, 50, 1) // loca 长格式
            case "hhea":
                putU16(&d, 34, numGlyphs)
            default: break
            }
            tables.append((t, d))
        }
        tables.sort { $0.tag < $1.tag }
        let tableCount = tables.count
        var pow2 = 1, entrySelector = 0
        while pow2 * 2 <= tableCount { pow2 *= 2; entrySelector += 1 }
        let dirSize = 12 + tableCount * 16
        var cursor = dirSize
        var offsets: [Int] = []
        for t in tables {
            cursor = (cursor + 3) & ~3
            offsets.append(cursor)
            cursor += t.data.count
        }
        var out = Data(count: cursor)
        out.replaceSubrange(0..<4, with: Array(input[0..<4]))
        putU16(&out, 4, tableCount)
        putU16(&out, 6, pow2 * 16)
        putU16(&out, 8, entrySelector)
        putU16(&out, 10, tableCount * 16 - pow2 * 16)
        var headOffset = 0
        for (i, t) in tables.enumerated() {
            out.replaceSubrange(offsets[i]..<(offsets[i] + t.data.count), with: t.data)
            let entry = 12 + i * 16
            out.replaceSubrange(entry..<(entry + 4), with: Array(t.tag.utf8))
            putU32(&out, entry + 4, checksum(out, offsets[i], t.data.count))
            putU32(&out, entry + 8, UInt32(offsets[i]))
            putU32(&out, entry + 12, UInt32(t.data.count))
            if t.tag == "head" { headOffset = offsets[i] }
        }
        // 等长填充（同类开源配方）：覆写目标 SFUI.ttf 是定长文件，
        // 重建后变小可能被系统校验拒收，补零到与源文件等长。
        if out.count < input.count {
            out.append(Data(count: input.count - out.count))
        }
        let adjustment = 0xB1B0AFBA &- checksum(out, 0, out.count)
        putU32(&out, headOffset + 8, adjustment)
        laramgr.shared.logmsg("[font-conv] SFUI 重建 \(out.count)字节 标点平移\(dxMap.count)个")
        return out
    }

    static func makePingFangTTC(from input: Data) -> Data? {
        guard tag(input, 0) != "ttcf", tag(input, 0) != "OTTO",
              let faceList = faces(input), let src = faceList.first,
              src.tables["glyf"] != nil, src.tables["loca"] != nil,
              src.tables["cmap"] != nil, src.tables["hmtx"] != nil,
              let srcHead = src.tables["head"], let srcOS2 = src.tables["OS/2"]
        else { return nil }

        // prep/fpgm/cvt/gasp/vhea/vmtx 不带：UPM 规范化后 hinting
        // 指令与原 UPM 绑定，带过去会错位；旧版现成苹方包也没有。
        let sharedTags = ["cmap", "glyf", "loca", "hmtx", "hhea", "maxp", "post"]
        var shared: [(tag: String, data: Data)] = []
        for t in sharedTags {
            if let table = src.tables[t], table.offset + table.length <= input.count {
                // 必须 Data(...) 拷贝重基下标：Data 切片保留原文件下标，
                // 后面 UPM 规范化按 0 起下标改 hmtx/hhea/post 会越界闪退
                // （1.2.7 云端字体转换闪退根因，UPM≠2048 的 30 款全中招，
                // 本地马善政 UPM=2048 不走规范化所以没事）。
                shared.append((t, Data(input[table.offset..<(table.offset + table.length)])))
            }
        }
        guard shared.count >= 6 else { return nil }
        var headData = Data(input[srcHead.offset..<(srcHead.offset + srcHead.length)])
        var os2Data = Data(input[srcOS2.offset..<(srcOS2.offset + srcOS2.length)])
        // UPM 规范化到 2048（见 scaledGlyfLoca 注释）
        let srcUPM = max(1, u16(input, srcHead.offset + 18))
        // glyf 一律重建：UPM 规范化 + 标点墨迹左移（UPM 已是 2048
        // 的本地字体也要平移标点，不能只在规范化时才重建）
        let pfScale = 2048.0 / Double(srcUPM)
        let pfDX = punctTranslations(input, src, scale: pfScale, targetUPM: 2048)
        if true {
            let scale = pfScale
            guard let rebuilt = scaledGlyfLoca(input, src, scale, punctDX: pfDX) else {
                laramgr.shared.logmsg("[font-conv] UPM 规范化失败 UPM=\(srcUPM)")
                return nil
            }
            for i in shared.indices {
                switch shared[i].tag {
                case "glyf": shared[i].data = rebuilt.glyf
                case "loca": shared[i].data = rebuilt.loca
                case "hmtx":
                    var d = shared[i].data
                    let nH = src.tables["hhea"].map { max(1, u16(input, $0.offset + 34)) } ?? 0
                    let numGlyphs = src.tables["maxp"].map { u16(input, $0.offset + 4) } ?? 0
                    for gid in 0..<min(nH, numGlyphs) {
                        putU16(&d, gid * 4, min(0xFFFF, scaled(u16(d, gid * 4), scale)))
                        putU16(&d, gid * 4 + 2, scaled(i16(d, gid * 4 + 2), scale) & 0xFFFF)
                    }
                    for gid in nH..<max(nH, numGlyphs) {
                        let o = nH * 4 + (gid - nH) * 2
                        if o + 2 <= d.count {
                            putU16(&d, o, scaled(i16(d, o), scale) & 0xFFFF)
                        }
                    }
                    for (gid, dx) in pfDX {
                        if gid < nH {
                            putU16(&d, gid * 4 + 2, (i16(d, gid * 4 + 2) + dx) & 0xFFFF)
                        } else {
                            let o = nH * 4 + (gid - nH) * 2
                            if o + 2 <= d.count {
                                putU16(&d, o, (i16(d, o) + dx) & 0xFFFF)
                            }
                        }
                    }
                    shared[i].data = d
                case "hhea":
                    shared[i].data = scaleFields(shared[i].data, scale,
                        i16Fields: [4, 6, 8, 12, 14, 16, 22], u16Fields: [10])
                case "post":
                    shared[i].data = scaleFields(shared[i].data, scale, i16Fields: [8, 10])
                default: break
                }
            }
            headData = scaleFields(headData, scale, i16Fields: [36, 38, 40, 42])
            putU16(&headData, 18, 2048)
            putU16(&headData, 50, 1) // loca 长格式
            os2Data = scaleFields(os2Data, scale,
                i16Fields: [2, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 68, 70, 72, 86, 88],
                u16Fields: [74, 76])
            laramgr.shared.logmsg("[font-conv] 苹方槽 UPM \(srcUPM) 规范化到 2048")
        }

        struct FaceSpec { let family: String; let zh: String; let psPrefix: String }
        var specs: [FaceSpec] = []
        for r in regions { specs.append(FaceSpec(family: "PingFang \(r.code)", zh: r.zh, psPrefix: "PingFang\(r.code)")) }
        for r in regions { specs.append(FaceSpec(family: ".PingFangUIText\(r.code)", zh: r.zh, psPrefix: ".PingFangUIText\(r.code)")) }
        for r in regions { specs.append(FaceSpec(family: ".PingFangUIDisplay\(r.code)", zh: r.zh, psPrefix: ".PingFangUIDisplay\(r.code)")) }
        for r in regions { specs.append(FaceSpec(family: ".PingFang\(r.code)", zh: r.zh, psPrefix: ".PingFang\(r.code)")) }

        let faceCount = specs.count * weights.count
        let tableCount = shared.count + 3 // + head, OS/2, name
        var pow2 = 1, entrySelector = 0
        while pow2 * 2 <= tableCount { pow2 *= 2; entrySelector += 1 }
        let searchRange = pow2 * 16
        let rangeShift = tableCount * 16 - searchRange
        let dirSize = 12 + tableCount * 16
        let headerSize = 12 + faceCount * 4
        let dirsEnd = headerSize + faceCount * dirSize

        // 布局：共享表在前（各一份），然后每 face 的 head/OS2/name
        var sharedOffsets: [String: (offset: Int, length: Int, checksum: UInt32)] = [:]
        var cursor = dirsEnd
        func align4(_ v: Int) -> Int { (v + 3) & ~3 }
        for item in shared {
            cursor = align4(cursor)
            sharedOffsets[item.tag] = (cursor, item.data.count, 0)
            cursor += item.data.count
        }
        struct FaceTables { var head: Data; var os2: Data; var name: Data
                            var headOffset = 0; var os2Offset = 0; var nameOffset = 0 }
        var faceTables: [FaceTables] = []
        for spec in specs {
            for w in weights {
                var head = Data(headData)
                putU32(&head, 8, 0) // checkSumAdjustment
                var macStyle = u16(head, 44)
                if w.name == "Bold" { macStyle |= 1 } else { macStyle &= ~1 }
                putU16(&head, 44, macStyle)
                var os2 = Data(os2Data)
                if os2.count > 64 {
                    putU16(&os2, 4, w.weightClass)
                    var fsSelection = u16(os2, 62)
                    if w.name == "Bold" { fsSelection |= 0x20 } else { fsSelection &= ~0x20 }
                    putU16(&os2, 62, fsSelection)
                    // ulUnicodeRange2 置 CJK 位（bit59 -> range2 bit27）
                    let range2 = u32(os2, 46) | (1 << 27)
                    putU32(&os2, 46, UInt32(range2))
                }
                let name = nameTable(family: spec.family, zhFamily: spec.zh,
                                     weight: w.name, psName: "\(spec.psPrefix)-\(w.name)")
                faceTables.append(FaceTables(head: head, os2: os2, name: name))
            }
        }
        for i in faceTables.indices {
            cursor = align4(cursor); faceTables[i].headOffset = cursor; cursor += faceTables[i].head.count
            cursor = align4(cursor); faceTables[i].os2Offset = cursor; cursor += faceTables[i].os2.count
            cursor = align4(cursor); faceTables[i].nameOffset = cursor; cursor += faceTables[i].name.count
        }

        var out = Data(count: cursor)
        out.replaceSubrange(0..<4, with: Array("ttcf".utf8))
        putU32(&out, 4, 0x00010000)
        putU32(&out, 8, UInt32(faceCount))
        for i in 0..<faceCount {
            putU32(&out, 12 + i * 4, UInt32(headerSize + i * dirSize))
        }
        // 共享表数据
        for item in shared {
            let info = sharedOffsets[item.tag]!
            out.replaceSubrange(info.offset..<(info.offset + item.data.count), with: item.data)
            sharedOffsets[item.tag] = (info.offset, info.length, checksum(out, info.offset, info.length))
        }
        // 每 face 目录 + 专有表
        for i in 0..<faceCount {
            let dir = headerSize + i * dirSize
            putU32(&out, dir, 0x00010000)
            putU16(&out, dir + 4, tableCount)
            putU16(&out, dir + 6, searchRange)
            putU16(&out, dir + 8, entrySelector)
            putU16(&out, dir + 10, rangeShift)
            var entries: [(String, Int, Int, UInt32)] = shared.map {
                let info = sharedOffsets[$0.tag]!
                return ($0.tag, info.offset, info.length, info.checksum)
            }
            let ft = faceTables[i]
            out.replaceSubrange(ft.headOffset..<(ft.headOffset + ft.head.count), with: ft.head)
            out.replaceSubrange(ft.os2Offset..<(ft.os2Offset + ft.os2.count), with: ft.os2)
            out.replaceSubrange(ft.nameOffset..<(ft.nameOffset + ft.name.count), with: ft.name)
            entries.append(("head", ft.headOffset, ft.head.count, checksum(out, ft.headOffset, ft.head.count)))
            entries.append(("OS/2", ft.os2Offset, ft.os2.count, checksum(out, ft.os2Offset, ft.os2.count)))
            entries.append(("name", ft.nameOffset, ft.name.count, checksum(out, ft.nameOffset, ft.name.count)))
            entries.sort { $0.0 < $1.0 }
            for (j, e) in entries.enumerated() {
                let entry = dir + 12 + j * 16
                out.replaceSubrange(entry..<(entry + 4), with: Array(e.0.utf8))
                putU32(&out, entry + 4, e.3)
                putU32(&out, entry + 8, UInt32(e.1))
                putU32(&out, entry + 12, UInt32(e.2))
            }
        }
        return out
    }
}
