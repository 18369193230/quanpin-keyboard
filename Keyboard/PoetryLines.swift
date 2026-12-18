import Foundation

/// Poetry next-line association （白日依山尽 -> 黄河入海流）.
/// poetry_lines.txt (built by tools/build_poetry_lines.py from
/// chinese-poetry/chinese-poetry, MIT License, plus 乐府/北朝
/// 民歌 from zh.wikisource.org, public domain) holds one
/// "anchor<TAB>next" pair per line sorted by anchor. Anchors
/// are every >=3-char suffix of a poem segment, so the whole
/// line or its tail both match, plus strictly admitted
/// 2-char prefix completions （春眠 -> 不觉晓，). Next lines
/// carry punctuation: ， mid-poem, 。 on the final segment.
///
/// Delivery rides the dictionary-pack channel only (catalog
/// kind "poetry", Engine.importPoetry): the app downloads the
/// full-collection pack (~106MB, 2.66M anchors) into the
/// shared container dicts/poetry_lines.txt on 检查更新. No
/// poetry data is bundled; before the first download poetry
/// offers nothing.
///
/// Memory shape (2026-12-18 device log: mem 40.2,
/// external 131 after the full pack landed): the pack is
/// mmap'd, never heap-loaded, but a plain byte-offset binary
/// search over 106MB probes ~27 scattered pages per anchor
/// length, and nextLines tries up to 13 lengths -- one
/// association miss touched ~49 16K pages offline, and every
/// unique committed context faults in a new set of clean
/// pages that stay resident as external. So lookup goes
/// through a sparse sidecar index (poetry_lines.txt.idx,
/// one entry per 1024 lines, ~76KB, also mmap'd): binary
/// search the index (a handful of pages, resident after
/// first use), then scan at most one 1024-line block
/// (~40KB sequential) in the pack. Offline that is ~8 pack
/// pages per miss instead of ~49. A small result cache
/// (hits and misses, keyed by the context tail) keeps
/// repeated commits off the mmap entirely. The index is
/// built by the same streaming pass that validates a
/// download (no whole-pack Data.split: 2.66M slices was
/// the other half of that log's arena step); a pack that
/// arrived before the index existed gets one built in the
/// background by streaming read, which does not fault the
/// mmap in.
enum PoetryLines {
    private struct Loaded {
        let data: Data?
        let index: Data?
    }
    /// Shared-container pack file (dictionary channel).
    static var sharedURL: URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("poetry_lines.txt")
    }
    /// Sparse index beside a pack file.
    static func indexURL(for packURL: URL) -> URL {
        URL(fileURLWithPath: packURL.path + ".idx")
    }
    /// Lines per index block.
    static let indexStride = 1024

    /// Test-only pack location (small fixture under Tests/);
    /// nil in production, where only the downloaded pack in
    /// the shared container is read.
    static var overrideURL: URL? {
        get { lock.lock(); defer { lock.unlock() }
              return overrideURLStorage }
        set { lock.lock(); overrideURLStorage = newValue
              loadedCache = nil; loadedStamp = nil
              resultCache.removeAll()
              lock.unlock() }
    }
    private static var overrideURLStorage: URL?

    private static let lock = NSLock()
    private static var loadedCache: Loaded?
    /// (path, size, mtime) of pack+index `loadedCache`
    /// mapped, so reloadIfChanged() is stat calls on appear.
    private static var loadedStamp: String?
    /// nextLines memo keyed by the Han tail, misses
    /// included: association runs per commit and the same
    /// tail recurs (chain picks, repeated words). Bounded;
    /// cleared whole at the cap and whenever the pack
    /// changes. Values are <=4 short strings.
    private static var resultCache: [String: [String]] = [:]
    private static let resultCacheLimit = 256
    /// Stamp of the pack an index build is already running
    /// for, so appear/lookup cannot stack builds.
    private static var indexBuildingStamp: String?

    private static func stamp(of url: URL) -> String? {
        guard let attrs = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }
        return url.path + "|" + size.stringValue + "|"
            + String(mtime.timeIntervalSince1970)
    }

    private static func combinedStamp(pack: URL) -> String? {
        guard let packStamp = stamp(of: pack) else { return nil }
        return packStamp + "||"
            + (stamp(of: indexURL(for: pack)) ?? "noidx")
    }

    /// The one pack file read: test fixture when injected,
    /// otherwise the downloaded pack. Never a bundled copy.
    private static func packURL() -> URL {
        lock.lock(); defer { lock.unlock() }
        return overrideURLStorage ?? sharedURL
    }

    /// Drop the mapped copy when the pack (or its index)
    /// changed under us. Called on keyboard appear next to
    /// the dictionary reload check; never on the per-key
    /// path. A missing/unreadable pack means no poetry
    /// offers, never a crash.
    static func reloadIfChanged() {
        let stamp = combinedStamp(pack: packURL())
        lock.lock()
        if stamp != loadedStamp {
            loadedCache = nil
            loadedStamp = stamp
            resultCache.removeAll()
        }
        lock.unlock()
    }

    private static var loaded: Loaded {
        // Resolve the URL before taking the lock: packURL()
        // locks too and NSLock is not recursive.
        let url = packURL()
        lock.lock()
        if let loadedCache {
            lock.unlock()
            return loadedCache
        }
        lock.unlock()
        let built = load(from: url)
        lock.lock()
        // Another thread may have loaded (or the pack may
        // have been swapped) while we mapped; keep the
        // first consistent copy for this stamp.
        if let loadedCache {
            lock.unlock()
            return loadedCache
        }
        loadedCache = built
        lock.unlock()
        return built
    }

    private static func load(from url: URL) -> Loaded {
        guard let mapped = try? Data(
                contentsOf: url, options: .alwaysMapped),
              !mapped.isEmpty else {
            return Loaded(data: nil, index: nil)
        }
        var index: Data?
        let idxURL = indexURL(for: url)
        if let idx = try? Data(contentsOf: idxURL,
                               options: .alwaysMapped),
           indexIsCurrent(idx, packBytes: mapped.count,
                          packURL: url, indexURL: idxURL) {
            index = idx
        } else {
            // Pack predates the index (or index is stale):
            // heal in the background by streaming read.
            // Lookups keep working through the plain binary
            // search until the index lands. Test fixtures
            // never trigger a build beside the bundle.
            lock.lock()
            let isOverride = overrideURLStorage != nil
            lock.unlock()
            if !isOverride { scheduleIndexBuild(pack: url) }
        }
        PerfLog.recordAllocStep("poetryLoad")
        return Loaded(data: mapped, index: index)
    }

    /// Index header "#<packBytes>\n" must name this pack,
    /// and the index must not predate the pack file (a
    /// replaced pack with a same-size stale index is the
    /// only silent-wrong-answer shape; import replaces
    /// pack+index together, heal rebuilds otherwise).
    private static func indexIsCurrent(
        _ index: Data, packBytes: Int,
        packURL: URL, indexURL: URL
    ) -> Bool {
        guard index.count > 2, index[0] == 35 else { return false }
        var end = 1
        while end < index.count, index[end] != 10 { end += 1 }
        guard end < index.count,
              let named = Int(String(
                decoding: index[1..<end], as: UTF8.self)),
              named == packBytes else { return false }
        let fm = FileManager.default
        guard let packDate = (try? fm.attributesOfItem(
                atPath: packURL.path))?[.modificationDate]
                as? Date,
              let indexDate = (try? fm.attributesOfItem(
                atPath: indexURL.path))?[.modificationDate]
                as? Date else { return false }
        return indexDate >= packDate.addingTimeInterval(-2)
    }

    private static func scheduleIndexBuild(pack url: URL) {
        guard let stamp = stamp(of: url) else { return }
        lock.lock()
        if indexBuildingStamp == stamp {
            lock.unlock()
            return
        }
        indexBuildingStamp = stamp
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let staging = URL(fileURLWithPath:
                indexURL(for: url).path + ".staging")
            let ok = buildIndex(from: url, to: staging)
            if ok {
                let destination = indexURL(for: url)
                if FileManager.default.fileExists(
                        atPath: destination.path) {
                    _ = try? FileManager.default.replaceItemAt(
                        destination, withItemAt: staging)
                } else {
                    try? FileManager.default.moveItem(
                        at: staging, to: destination)
                }
                reloadIfChanged()
            } else {
                try? FileManager.default.removeItem(at: staging)
            }
            lock.lock()
            if indexBuildingStamp == stamp {
                indexBuildingStamp = nil
            }
            lock.unlock()
            PerfLog.recordAllocStep("poetryIdx")
            ArenaRelief.boundary()
        }
    }

    // MARK: - Streaming validation + index build

    /// Validate a pack file (anchor<TAB>next lines, anchors
    /// non-decreasing in UTF-8 byte order, at least one
    /// line) in one streaming pass: 256KB read chunks, one
    /// anchor buffer (capped), no per-line allocation. The
    /// old Data.split built 2.66M Data slices plus a copied
    /// anchor per line -- in whichever process ran the
    /// import (app, or the keyboard via pending requests)
    /// that transient pinned malloc arena segments long
    /// after it died.
    static func validatePack(at url: URL) -> Bool {
        scanPack(at: url, indexURL: nil)
    }

    /// Validate and write the sparse index in the same
    /// streaming pass. Returns false (and leaves no index
    /// the caller should keep) for an invalid pack.
    @discardableResult
    static func buildIndex(from packURL: URL,
                           to indexURL: URL) -> Bool {
        scanPack(at: packURL, indexURL: indexURL)
    }

    private static func scanPack(at url: URL,
                                 indexURL: URL?) -> Bool {
        guard let handle = try? FileHandle(
                forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var indexHandle: FileHandle?
        var indexBuffer = Data()
        if let indexURL {
            let packBytes = (try? FileManager.default
                .attributesOfItem(atPath: url.path))?[.size]
                as? NSNumber
            guard let packBytes else { return false }
            FileManager.default.createFile(
                atPath: indexURL.path, contents: nil)
            guard let out = try? FileHandle(
                    forWritingTo: indexURL) else { return false }
            indexHandle = out
            indexBuffer.append(Data(
                "#\(packBytes.int64Value)\n".utf8))
        }
        defer { try? indexHandle?.close() }

        var previousAnchor: [UInt8] = []
        var anchor: [UInt8] = []
        anchor.reserveCapacity(64)
        var inNext = false
        var nextLength = 0
        var lineStart: Int64 = 0
        var offset: Int64 = 0
        var lineIndex = 0
        var lines = 0

        // One line finished at its newline (or EOF).
        // Returns false when the pack is invalid.
        func finishLine() -> Bool {
            if !inNext {
                // Blank line (old split ignored empties);
                // anything else without a tab is invalid.
                return anchor.isEmpty
            }
            guard nextLength >= 1 else { return false }
            lines += 1
            lineIndex += 1
            anchor.removeAll(keepingCapacity: true)
            inNext = false
            nextLength = 0
            return true
        }

        while true {
            // readData chunks are autoreleased: without a
            // per-chunk pool they pile up in the caller's
            // pool for the whole pass -- device log
            // 2026-12-18, background index heal held the
            // full 106MB pack in heap (allocated 68->168,
            // inUse 121) until the block ended. Drain per
            // chunk so peak stays one chunk.
            var chunkCount = 0
            var valid = true
            autoreleasepool {
            let chunk = handle.readData(ofLength: 1 << 18)
            chunkCount = chunk.count
            if chunk.isEmpty { return }
            valid = true
            chunk.withUnsafeBytes {
                (raw: UnsafeRawBufferPointer) in
                for i in 0..<raw.count {
                    let byte = raw[i]
                    if byte == 10 {
                        if !finishLine() { valid = false; return }
                        lineStart = offset + Int64(i) + 1
                    } else if !inNext {
                        if byte == 9 {
                            // Anchor complete: non-empty and
                            // not below the previous anchor.
                            guard !anchor.isEmpty,
                                  !anchor.lexicographicallyPrecedes(
                                    previousAnchor)
                            else { valid = false; return }
                            if indexHandle != nil,
                               lineIndex % indexStride == 0 {
                                indexBuffer.append(
                                    contentsOf: anchor)
                                indexBuffer.append(9)
                                indexBuffer.append(Data(
                                    "\(lineStart)\n".utf8))
                                if indexBuffer.count >= 1 << 16 {
                                    indexHandle?.write(indexBuffer)
                                    indexBuffer.removeAll(
                                        keepingCapacity: true)
                                }
                            }
                            previousAnchor = anchor
                            inNext = true
                            nextLength = 0
                        } else {
                            // Anchors are <=14 Han chars by
                            // construction; a runaway anchor
                            // is a corrupt/wrong file, and
                            // capping it keeps this pass at
                            // zero large allocation.
                            guard anchor.count < 128
                            else { valid = false; return }
                            anchor.append(byte)
                        }
                    } else {
                        nextLength += 1
                    }
                }
            }
            }
            if chunkCount == 0 { break }
            guard valid else { return false }
            offset += Int64(chunkCount)
        }
        // Final line without a trailing newline.
        if inNext || !anchor.isEmpty {
            guard finishLine() else { return false }
        }
        guard lines > 0 else { return false }
        if let indexHandle {
            if !indexBuffer.isEmpty {
                indexHandle.write(indexBuffer)
            }
            try? indexHandle.close()
        }
        return true
    }

    private static func isHan(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value
        else { return false }
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }

    /// Next lines for the poem segment the committed text
    /// ends with, longest anchor first （白日依山尽 beats
    /// 日依山尽）. Trailing punctuation is ignored, so
    /// 白日依山尽， still matches; text after the line
    /// （白日依山尽，黄河） does not. Empty when no segment
    /// matches -- no guessing.
    static func nextLines(afterContext context: String) -> [String] {
        // Han run at the tail, ignoring trailing punctuation.
        var run: [Character] = []
        for character in context.reversed() {
            if isHan(character) {
                run.append(character)
                if run.count == 14 { break }
            } else if !run.isEmpty {
                break
            }
        }
        guard run.count >= 2 else { return [] }
        let tail = Array(run.reversed())
        let cacheKey = String(tail)
        lock.lock()
        let cached = resultCache[cacheKey]
        lock.unlock()
        if let cached { return cached }
        var result: [String] = []
        for length in stride(from: tail.count, through: 2, by: -1) {
            let anchor = String(tail.suffix(length))
            let hits = lookup(anchor)
            if !hits.isEmpty { result = hits; break }
        }
        lock.lock()
        if resultCache.count >= resultCacheLimit {
            resultCache.removeAll()
        }
        resultCache[cacheKey] = result
        lock.unlock()
        return result
    }

    /// All next lines stored for one exact anchor, in file
    /// (whole-segment first, then source priority) order, at
    /// most 4 by construction (2 for 3-char anchors, 1 for
    /// 2-char prefix completions).
    private static func lookup(_ anchor: String) -> [String] {
        let current = loaded
        guard let data = current.data, !data.isEmpty
        else { return [] }
        let key = Array(anchor.utf8)
        let limit = anchor.count == 2 ? 1
            : anchor.count == 3 ? 2 : 4
        return data.withUnsafeBytes {
            (raw: UnsafeRawBufferPointer) -> [String] in
            func lineEnd(_ start: Int) -> Int {
                var end = start
                while end < raw.count, raw[end] != 10 { end += 1 }
                return end
            }
            // Compare a line's anchor field (before the tab)
            // with the key. UTF-8 byte order matches the
            // file's sort.
            func compare(_ start: Int, _ end: Int) -> Int {
                var tab = start
                while tab < end, raw[tab] != 9 { tab += 1 }
                let anchorLength = tab - start
                let shared = min(anchorLength, key.count)
                for i in 0..<shared where raw[start + i] != key[i] {
                    return raw[start + i] < key[i] ? -1 : 1
                }
                if anchorLength == key.count { return 0 }
                return anchorLength < key.count ? -1 : 1
            }
            // Scan forward from a line start at or before the
            // key's block, collecting exact-anchor rows.
            // Bounded: one index block plus duplicate rows.
            func collect(from startOffset: Int) -> [String] {
                var result: [String] = []
                var start = startOffset
                var scanned = 0
                while start < raw.count,
                      scanned <= indexStride + 64 {
                    let end = lineEnd(start)
                    let order = compare(start, end)
                    if order > 0 { break }
                    if order == 0 {
                        var tab = start
                        while tab < end, raw[tab] != 9 { tab += 1 }
                        if tab + 1 < end {
                            result.append(String(
                                decoding: raw[(tab + 1)..<end],
                                as: UTF8.self))
                            if result.count >= limit { break }
                        }
                    }
                    start = end + 1
                    scanned += 1
                }
                return result
            }
            if let index = current.index,
               let blockStart = indexBlockStart(
                    index: index, key: key),
               blockStart < raw.count {
                return collect(from: blockStart)
            }
            // No index yet (pack predates it, heal running):
            // byte-offset binary search for the first line
            // whose anchor is >= key. Correct, but probes
            // ~27 scattered pages per anchor length, which
            // is exactly what the index exists to avoid.
            func lineStart(_ pos: Int) -> Int {
                var start = pos
                while start > 0, raw[start - 1] != 10 {
                    start -= 1
                }
                return start
            }
            var low = 0
            var high = raw.count
            while low < high {
                let mid = low + (high - low) / 2
                let start = lineStart(mid)
                let end = lineEnd(start)
                if compare(start, end) < 0 {
                    low = end + 1
                } else {
                    high = start
                }
            }
            return collect(from: low)
        }
    }

    /// Pack offset of the index block that may contain
    /// `key`: the last index entry whose anchor is <= key
    /// (first entry when the key sorts before it). The
    /// index is ~76KB mmap'd; its binary search touches a
    /// few pages that then stay resident, instead of ~27
    /// scattered pack pages per probe.
    private static func indexBlockStart(
        index: Data, key: [UInt8]
    ) -> Int? {
        index.withUnsafeBytes {
            (raw: UnsafeRawBufferPointer) -> Int? in
            func lineEnd(_ start: Int) -> Int {
                var end = start
                while end < raw.count, raw[end] != 10 { end += 1 }
                return end
            }
            func lineStart(_ pos: Int) -> Int {
                var start = pos
                while start > 0, raw[start - 1] != 10 {
                    start -= 1
                }
                return start
            }
            // Skip the "#<packBytes>" header line.
            var bodyStart = lineEnd(0) + 1
            if bodyStart > raw.count { bodyStart = raw.count }
            guard bodyStart < raw.count else { return nil }
            func compare(_ start: Int, _ end: Int) -> Int {
                var tab = start
                while tab < end, raw[tab] != 9 { tab += 1 }
                let anchorLength = tab - start
                let shared = min(anchorLength, key.count)
                for i in 0..<shared where raw[start + i] != key[i] {
                    return raw[start + i] < key[i] ? -1 : 1
                }
                if anchorLength == key.count { return 0 }
                return anchorLength < key.count ? -1 : 1
            }
            // First index line with anchor > key; the block
            // we want is the line before it.
            var low = bodyStart
            var high = raw.count
            while low < high {
                let mid = low + (high - low) / 2
                let start = lineStart(max(mid, bodyStart))
                let end = lineEnd(start)
                if compare(start, end) <= 0 {
                    low = end + 1
                } else {
                    high = start
                }
            }
            var entryStart = bodyStart
            if low > bodyStart {
                // Step back over the previous line.
                var pos = min(low, raw.count) - 1
                if pos > bodyStart, raw[pos] == 10 { pos -= 1 }
                entryStart = lineStart(pos)
                if entryStart < bodyStart {
                    entryStart = bodyStart
                }
            }
            let end = lineEnd(entryStart)
            var tab = entryStart
            while tab < end, raw[tab] != 9 { tab += 1 }
            guard tab + 1 < end else { return nil }
            var offset = 0
            for i in (tab + 1)..<end {
                guard raw[i] >= 48, raw[i] <= 57 else { return nil }
                offset = offset * 10 + Int(raw[i] - 48)
            }
            return offset
        }
    }
}
