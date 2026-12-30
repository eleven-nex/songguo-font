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
//  2) 苹方双槽位：没有现成苹方文件时（如本地导入），从主字体
//     现场生成 112 face 的 PingFangUI.ttc（公开名 + 系统私有
//     .PingFangUIText/.PingFangUIDisplay 名），中文才能生效。
//
//  转换结果缓存到 Documents/ConvertedFonts，源文件没变就复用。
//  转换失败时回退用原文件，不挡应用。
//

import Foundation

enum FontConverter {

    // MARK: - 对外入口

    /// SFUI 只清零 trak（治英文/数字黏连）；苹方文件中文减半，
    /// pingfang 为 nil 时现场生成苹方槽文件。
    static func convert(sfui: URL, pingfang: URL?) -> (sfui: URL, pingfang: URL?) {
        let fixedSFUI = cachedTrakZeroed(sfui) ?? sfui
        if let pingfang {
            return (fixedSFUI, cachedConverted(pingfang) ?? pingfang)
        }
        return (fixedSFUI, cachedGeneratedPingFang(from: sfui))
    }

    /// SFUI trak tracking 清零（原地改数值，不改名不删表，
    /// 目录顺序和其余表一律不动）。无 trak 或失败返回 nil 用原文件。
    private static func cachedTrakZeroed(_ source: URL) -> URL? {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? "ttf" : source.pathExtension
        let cache = cacheDir.appendingPathComponent("\(base)-SFUI-conv13.\(ext)")
        if isFresh(cache, than: source) { return cache }
        guard let data = try? Data(contentsOf: source),
              let patched = zeroTrak(data) else { return nil }
        do {
            try patched.write(to: cache, options: .atomic)
            laramgr.shared.logmsg("[font-conv] SFUI trak 已清零 \(source.lastPathComponent) -> \(cache.lastPathComponent)")
            return cache
        } catch {
            laramgr.shared.logmsg("[font-conv] SFUI 转换缓存写入失败: \(error.localizedDescription)")
            return nil
        }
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

    private static func cachedConverted(_ source: URL) -> URL? {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? "ttf" : source.pathExtension
        let cache = cacheDir.appendingPathComponent("\(base)-conv13.\(ext)")
        if isFresh(cache, than: source) { return cache }
        guard let data = try? Data(contentsOf: source),
              let patched = patchWidths(data) else {
            laramgr.shared.logmsg("[font-conv] 字宽转换失败，用原文件 \(source.lastPathComponent)")
            return nil
        }
        do {
            try patched.write(to: cache, options: .atomic)
            laramgr.shared.logmsg("[font-conv] 字宽已转换 \(source.lastPathComponent) -> \(cache.lastPathComponent) \(patched.count)字节")
            return cache
        } catch {
            laramgr.shared.logmsg("[font-conv] 转换缓存写入失败: \(error.localizedDescription)")
            return nil
        }
    }

    private static func cachedGeneratedPingFang(from sfui: URL) -> URL? {
        let base = sfui.deletingPathExtension().lastPathComponent
        let cache = cacheDir.appendingPathComponent("\(base)-PingFangUI-conv13.ttc")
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
                factor = min(1.05, max(0.85, median / 0.92))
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
                    // 标点括号不减半、不乘系数，保持原设计字宽；
                    // 即使与原值相等也要占住条目，防共享条目被别的
                    // 分类改写串位（冲突字体已在上面展开 hmtx）。
                    priority = 2
                    new = old
                } else if latinGlyphs.contains(gid), gid < nH,
                          let w = glyphBBoxWidth(gid) {
                    // 英文/数字：字形占宽超过 0.86 的放宽到 0.86，
                    // 上限原字宽 1.35 倍，避免贴在一起；原本够宽的不动。
                    let desired = Double(w) / 0.86
                    if desired > Double(old) {
                        new = max(1, Int(min(desired, Double(old) * 1.35).rounded()))
                    }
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

    static func makePingFangTTC(from input: Data) -> Data? {
        guard tag(input, 0) != "ttcf", tag(input, 0) != "OTTO",
              let faceList = faces(input), let src = faceList.first,
              src.tables["glyf"] != nil, src.tables["loca"] != nil,
              src.tables["cmap"] != nil, src.tables["hmtx"] != nil,
              let srcHead = src.tables["head"], let srcOS2 = src.tables["OS/2"]
        else { return nil }

        let sharedTags = ["cmap", "glyf", "loca", "hmtx", "hhea", "maxp", "post",
                          "prep", "fpgm", "cvt ", "gasp", "vhea", "vmtx"]
        var shared: [(tag: String, data: Data)] = []
        for t in sharedTags {
            if let table = src.tables[t], table.offset + table.length <= input.count {
                shared.append((t, input[table.offset..<(table.offset + table.length)]))
            }
        }
        guard shared.count >= 6 else { return nil }
        let headData = input[srcHead.offset..<(srcHead.offset + srcHead.length)]
        let os2Data = input[srcOS2.offset..<(srcOS2.offset + srcOS2.length)]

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
