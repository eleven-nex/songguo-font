//
//  FontConverter.swift
//  松果字体：应用前自动转换字体
//
//  1) 字宽修正：中文按字形实际宽度收紧字距（治中文分太开），
//     英文/数字按字形宽度放宽字距（治英文数字贴一块）。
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

    /// 转换主字体（+ 已有苹方文件）；pingfang 为 nil 时现场生成苹方槽文件。
    static func convert(sfui: URL, pingfang: URL?) -> (sfui: URL, pingfang: URL?) {
        let convertedSFUI = cachedConverted(sfui) ?? sfui
        if let pingfang {
            return (convertedSFUI, cachedConverted(pingfang) ?? pingfang)
        }
        return (convertedSFUI, cachedGeneratedPingFang(from: sfui))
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
        let cache = cacheDir.appendingPathComponent("\(base)-conv8.\(ext)")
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
        let cache = cacheDir.appendingPathComponent("\(base)-PingFangUI-conv8.ttc")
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

    private static func isCJK(_ cp: Int) -> Bool {
        (0x3000...0x30FF).contains(cp) || (0x3400...0x9FFF).contains(cp)
            || (0xAC00...0xD7AF).contains(cp) || (0xF900...0xFAFF).contains(cp)
            || (0xFF00...0xFF60).contains(cp) || cp >= 0x20000
    }

    // MARK: - 字宽修正

    static func patchWidths(_ input: Data) -> Data? {
        guard let faceList = faces(input), !faceList.isEmpty else { return nil }
        var data = input
        let isTTC = tag(input, 0) == "ttcf"
        // hmtx 条目偏移 -> (优先级, 新字宽)。共享条目（gid>=nH 共用
        // 最后一个条目）只能写一个值：SFUI 英文优先（英文槽，中文走
        // 苹方槽），苹方 TTC 中文优先（减半补偿不能被英文放宽占掉）。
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
            // 中文收紧系数：字形宽/字宽中位数 -> 目标 1.02（1.1.3 的 0.92 太保守，实机间距仍大）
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
                factor = min(0.92, max(0.60, median / 1.02))
            }
            // 数字等宽：统一放到能容纳最宽数字
            var digitAdvance: Int? = nil
            let digitGids = (0x30...0x39).compactMap { cmap[$0] }
            if !digitGids.isEmpty {
                let desired = digitGids.compactMap { glyphBBoxWidth($0) }.map { Double($0) / 0.78 }.max() ?? 0
                let oldMax = digitGids.map { advance($0) }.max() ?? 0
                if desired > Double(oldMax), oldMax > 0 {
                    digitAdvance = Int(min(desired, Double(oldMax) * 1.8).rounded())
                }
            }
            var maxAdvance = 0
            var seenGlyph = Set<Int>()
            for (cp, gid) in cmap where !seenGlyph.contains(gid) {
                seenGlyph.insert(gid)
                let old = advance(gid)
                guard old > 0 else { continue }
                var new: Int? = nil
                var priority = 1
                if isCJK(cp) {
                    priority = isTTC ? 2 : 1
                    if !isTTC, gid >= nH {
                        // SFUI 共享条目不做中文收紧：该条目可能同时是
                        // 英文/数字的字宽，收紧会让英文重叠；SFUI 中文
                        // 本就走苹方槽，这里跳过不影响中文显示。
                        new = nil
                    } else if gid < nH, let w = glyphBBoxWidth(gid) {
                        // 独立条目按字形宽逐字收紧：目标字形占字宽 0.98
                        let desired = Double(w) / 0.98
                        new = max(1, Int(min(max(desired, Double(old) * 0.60), Double(old) * 0.92).rounded()))
                    } else if factor < 0.999 {
                        new = max(1, Int((Double(old) * factor).rounded()))
                    }
                    // 实机量测（1.1.5 截图）：苹方槽中文 pitch≈2×字形宽，
                    // 而 hmtx advance≈1.02×字形宽，即系统把苹方 CJK
                    // advance 放大约 2 倍。TTC 中文 advance 减半补偿，
                    // pitch 回到字形宽/0.98。SFUI 单字体不补偿（英文槽）。
                    if isTTC, let n = new {
                        new = max(1, Int((Double(n) * 0.5).rounded()))
                    }
                } else if (0x21...0x24F).contains(cp), isTTC ? gid < nH : true {
                    // SFUI 英文优先，包括共享条目上的英文/数字；
                    // TTC 里英文不占共享条目，避免冲掉中文减半。
                    priority = isTTC ? 1 : 2
                    if (0x30...0x39).contains(cp), let digitAdvance {
                        new = digitAdvance
                    } else if let w = glyphBBoxWidth(gid) {
                        let desired = Double(w) / 0.78
                        if desired > Double(old) {
                            new = Int(min(desired, Double(old) * 1.8).rounded())
                        }
                    }
                }
                if let new, new != old {
                    let entryOffset = hmtx.offset + min(gid, nH - 1) * 4
                    // 共享条目按优先级写：SFUI 英文(2)压中文(1)，
                    // 苹方 TTC 中文(2)压英文(1)。同优先级英文取最大值，
                    // 保证共享同一条目的英文都不重叠。
                    if let existing = patchedEntries[entryOffset] {
                        if priority > existing.priority
                            || (priority == existing.priority && priority == 2 && !isTTC && new > existing.value) {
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
        // SFUI 残留原 SF 的可变字体表：wdth 轴 30–150，系统若按
        // 压缩宽度实例化，字距会被缩放导致英文数字重叠（1.1.8 实机
        // 仍重叠，共享条目已排除）。不删表、不改目录顺序，原地中和：
        // fvar 里 wdth 的 min/max 收拢到 default、所有命名实例的
        // wdth 坐标改成 default；avar 里 wdth 的映射输出全置 0
        // （归一化坐标恒为 0，gvar/HVAR 不再产生字宽增量）。
        if !isTTC, let face = faceList.first, let fvar = face.tables["fvar"] {
            let axesOffset = u16(data, fvar.offset + 4)
            let axisCount = u16(data, fvar.offset + 8)
            let axisSize = u16(data, fvar.offset + 10)
            let instanceCount = u16(data, fvar.offset + 12)
            let instanceSize = u16(data, fvar.offset + 14)
            if axisCount > 0, axisCount < 32, axisSize >= 20,
               fvar.offset + axesOffset + axisCount * axisSize <= fvar.offset + fvar.length {
                for axisIndex in 0..<axisCount {
                    let axis = fvar.offset + axesOffset + axisIndex * axisSize
                    guard tag(data, axis) == "wdth" else { continue }
                    var def = u32(data, axis + 8)
                    if def == 0 { def = 100 << 16; putU32(&data, axis + 8, UInt32(def)) }
                    let oldMin = u32(data, axis + 4), oldMax = u32(data, axis + 12)
                    putU32(&data, axis + 4, UInt32(def))
                    putU32(&data, axis + 12, UInt32(def))
                    // 命名实例坐标：subfamilyNameID(2)+flags(2)+坐标数组
                    let instances = fvar.offset + axesOffset + axisCount * axisSize
                    if instanceSize >= 4 + axisCount * 4,
                       instances + instanceCount * instanceSize <= fvar.offset + fvar.length {
                        for i in 0..<instanceCount {
                            putU32(&data, instances + i * instanceSize + 4 + axisIndex * 4, UInt32(def))
                        }
                    }
                    touchedTables.append(fvar)
                    // avar：major/minor/reserved/axisCount，随后每轴
                    // segmentCount + (from,to) F2DOT14 对。wdth 输出置 0。
                    if let avar = face.tables["avar"], u16(data, avar.offset + 6) == axisCount {
                        var cursor = avar.offset + 8
                        for a in 0..<axisCount {
                            guard cursor + 2 <= avar.offset + avar.length else { break }
                            let segments = u16(data, cursor)
                            if a == axisIndex {
                                for s in 0..<segments {
                                    putU16(&data, cursor + 2 + s * 4 + 2, 0)
                                }
                                touchedTables.append(avar)
                            }
                            cursor += 2 + segments * 4
                        }
                    }
                    laramgr.shared.logmsg("[font-conv] wdth 轴中和 \(oldMin >> 16)–\(oldMax >> 16) -> \(def >> 16)，实例\(instanceCount)个")
                }
            }
        }
        // SFUI 不删表：1.1.6 正规重建删可变表仍被 CoreText 拒，
        // 英文数字回退原字体。只改 hmtx 字宽，表结构原样保留
        // （1.1.4 英文有效就是这个状态）。
        // trak 是英文数字重叠的真凶（1.2.0 本地逐字节模拟确认
        // hmtx 写入无误：包图小白 P advance 119->142/256em）：
        // trak 值是原 SF 在 UPM 2048 下的 tracking（17pt 时
        // track0=-52，约 -0.025em），文件 UPM 已改成 256/1000
        // 但 trak 值没缩放，系统按 -52/256≈-0.2em 叠加，
        // pitch 被压到字形宽以下造成重叠。1.1.7 起改名禁用
        // trak 实机仍重叠，故数值清零 + 改名双保险：清零后
        // 无论系统是否还认这张表，tracking 都为 0。
        if !isTTC, let face = faceList.first, let trak = face.tables["trak"] {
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
            touchedTables.append(trak)
            let numTables = u16(data, face.dirOffset + 4)
            let idx = (trak.entry - face.dirOffset - 12) / 16
            let prev = idx > 0 ? tag(data, trak.entry - 16) : nil
            let next = idx + 1 < numTables ? tag(data, trak.entry + 16) : nil
            for cand in ["traK", "trz", "tzz", "zztr"] {
                if (prev == nil || prev! < cand) && (next == nil || cand < next!) {
                    data.replaceSubrange(trak.entry..<(trak.entry + 4), with: Array(cand.utf8))
                    break
                }
            }
            laramgr.shared.logmsg("[font-conv] trak tracking 清零 \(zeroed) 个值并改名禁用")
        }
        // 更新被改表的目录校验和（共享表多 face 目录都更新）
        var done = Set<Int>()
        for t in touchedTables where !done.contains(t.entry) {
            done.insert(t.entry)
            putU32(&data, t.entry + 4, checksum(data, t.offset, t.length))
        }
        // 单字体文件重算 head checkSumAdjustment
        if !isTTC, let face = faceList.first, let head = face.tables["head"] {
            putU32(&data, head.offset + 8, 0)
            let total = checksum(data, 0, data.count)
            putU32(&data, head.offset + 8, 0xB1B0AFBA &- total)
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
