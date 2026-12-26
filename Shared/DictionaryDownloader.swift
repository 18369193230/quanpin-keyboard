import Compression
import CryptoKit
import Foundation

/// Resumable dictionary-pack downloader, chunked.
///
/// Why chunked Range requests instead of one background
/// download task + resumeData (the 1.0.37 design, which
/// lost progress on device): resumeData only exists after
/// a pause or an error -- a download killed mid-flight
/// (force-quit, system reclaim) produced none, and the
/// partial bytes lived in the system's private store,
/// unreachable. Worse, the packs are served through
/// nginx gzip_static (Content-Encoding: gzip), and
/// resume/Range against a gzip-encoded representation
/// is unreliable: validators and ranges describe the
/// compressed bytes while the delivered file is the
/// decompressed stream.
///
/// This design keeps every completed byte in our own
/// shared container:
/// - The transfer file is the plain `.gz` sibling of the
///   manifest URL (served as an ordinary file, no
///   Content-Encoding), fetched in 4MB Range chunks,
///   each chunk one background-session download task.
///   Falls back to the manifest URL itself (identity
///   encoding) when no `.gz` sibling exists.
/// - Completed chunks append to dicts/downloads/<key>.part
///   immediately. Kill the app at any moment and at most
///   the in-flight chunk is lost; the part file's size IS
///   the progress, persisted by construction.
/// - Chunk completion while the app is gone relaunches
///   it (background session), the delegate appends the
///   chunk and starts the next one, so the chain keeps
///   running in the background. On a normal launch,
///   reattach() re-adopts system tasks and restarts
///   chains that died with the app -- no user tap needed.
/// - Assembly gunzips the part file (streaming, bounded
///   memory) into <key>.payload; the caller verifies
///   sha256 of the decompressed payload exactly as
///   before. Manifest semantics unchanged.
///
/// Keyboard extension: extensions cannot use background
/// sessions, so the pending channel keeps a foreground
/// default session; the same part-file state means a
/// later run (keyboard or app) continues the transfer.
final class DictionaryDownloader: NSObject,
    URLSessionDownloadDelegate {
    static let shared = DictionaryDownloader()

    typealias Progress = (_ fraction: Double,
                          _ received: Int64,
                          _ total: Int64) -> Void

    /// 4MB: small enough that a kill loses little, large
    /// enough that a 66MB pack is ~17 tasks, not hundreds.
    static let chunkBytes: Int64 = 4 * 1_048_576

    struct JobMeta: Codable {
        var url: String
        /// Manifest-declared (decompressed) size.
        var expectedBytes: Int64
        /// Transfer bytes safely in the part file.
        var receivedBytes: Int64
        var paused: Bool
        /// Transfer-file size once a Content-Range or
        /// Content-Length told us; 0 = unknown yet.
        var totalBytes: Int64 = 0
        /// Fetching the `.gz` sibling (vs the raw URL).
        var compressed: Bool = true
        /// `.gz` sibling probed and missing: raw URL only.
        var compressedUnavailable: Bool = false

        init(url: String, expectedBytes: Int64,
             receivedBytes: Int64, paused: Bool) {
            self.url = url
            self.expectedBytes = expectedBytes
            self.receivedBytes = receivedBytes
            self.paused = paused
        }

        // Tolerant decode: metas written by 1.0.37 lack
        // the chunked fields and must still load (their
        // receivedBytes described a system-held partial
        // we cannot recover, so the part file -- absent
        // -- resets progress to 0, but the job itself
        // and its paused state survive).
        init(from decoder: Decoder) throws {
            let c = try decoder.container(
                keyedBy: CodingKeys.self)
            url = try c.decode(String.self, forKey: .url)
            expectedBytes = try c.decodeIfPresent(
                Int64.self, forKey: .expectedBytes) ?? 0
            receivedBytes = try c.decodeIfPresent(
                Int64.self, forKey: .receivedBytes) ?? 0
            paused = try c.decodeIfPresent(
                Bool.self, forKey: .paused) ?? false
            totalBytes = try c.decodeIfPresent(
                Int64.self, forKey: .totalBytes) ?? 0
            compressed = try c.decodeIfPresent(
                Bool.self, forKey: .compressed) ?? true
            compressedUnavailable = try c.decodeIfPresent(
                Bool.self,
                forKey: .compressedUnavailable) ?? false
        }
    }

    /// Fired when a download finishes with no in-memory
    /// completion attached (app relaunched by the system
    /// after being killed). Engine re-runs the persisted
    /// pending import, which then hits the payload cache.
    var onOrphanedFinish: (() -> Void)?
    /// Progress observer for downloads this process did
    /// not start (reattached chains), so the UI can show
    /// live progress after a relaunch. Main queue.
    var onProgress: Progress?
    /// Stored by AppDelegate handleEvents; called from
    /// urlSessionDidFinishEvents on the main queue.
    var backgroundCompletionHandler: (() -> Void)?

    private let lock = NSLock()
    private var session: URLSession?
    private var jobs: [String: Job] = [:]
    private var retryCounts: [String: Int] = [:]

    private final class Job {
        let key: String
        var meta: JobMeta
        var task: URLSessionDownloadTask?
        /// Offset the in-flight chunk started at.
        var chunkOffset: Int64 = 0
        var progress: Progress?
        var completion: ((Result<URL, Error>) -> Void)?
        var lastPercent = -1
        /// One clean re-download after a corrupt
        /// assembly, so a bad part never wedges updates.
        var assemblyRetried = false
        var userPaused = false
        init(key: String, meta: JobMeta) {
            self.key = key
            self.meta = meta
            self.userPaused = meta.paused
        }
    }

    private var downloadsURL: URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("downloads",
                                    isDirectory: true)
    }

    static func key(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func metaURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).json")
    }
    private func partURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).part")
    }
    private func payloadURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).payload")
    }
    private func legacyResumeURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).resume")
    }

    private func partSize(_ key: String) -> Int64 {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: partURL(key).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func ensureSession() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let session { return session }
        let config: URLSessionConfiguration
        if SharedContainer.isKeyboardProcess {
            config = .default
        } else {
            config = .background(
                withIdentifier:
                    "com.bianyuan.shuangpin.dict-download")
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
        }
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7 * 24 * 3600
        let created = URLSession(configuration: config,
                                 delegate: self,
                                 delegateQueue: nil)
        session = created
        return created
    }

    /// Reattach on launch / background wake: adopt chunk
    /// tasks the system kept, and restart chains whose
    /// app died between chunks (part file + meta are on
    /// disk, so this is just "start the next chunk").
    /// Paused jobs stay paused. Completion fires after
    /// adoption so Engine can then drive the pending
    /// import, whose download() call dedupes onto the
    /// adopted job instead of starting a second chain.
    func reattach(completion: (() -> Void)? = nil) {
        let session = ensureSession()
        session.getAllTasks { [weak self] tasks in
            guard let self else { completion?(); return }
            var liveKeys: Set<String> = []
            for case let task as URLSessionDownloadTask
                in tasks {
                guard let key = task.taskDescription,
                      let meta = self.loadMeta(key)
                else { continue }
                liveKeys.insert(key)
                self.lock.lock()
                if self.jobs[key] == nil {
                    let job = Job(key: key, meta: meta)
                    job.task = task
                    job.chunkOffset =
                        self.partSize(key)
                    self.jobs[key] = job
                }
                self.lock.unlock()
            }
            // Chains with no live task: app was killed
            // between chunks (or force-quit cancelled the
            // task). Restart from the part file unless
            // the user paused.
            for meta in self.allMetas() {
                let key = Self.key(
                    for: URL(string: meta.url)
                        ?? URL(fileURLWithPath: "/"))
                guard !liveKeys.contains(key),
                      !meta.paused else { continue }
                self.lock.lock()
                let known = self.jobs[key] != nil
                self.lock.unlock()
                guard !known else { continue }
                let job = Job(key: key, meta: meta)
                self.lock.lock()
                self.jobs[key] = job
                self.lock.unlock()
                self.startChunk(job: job)
            }
            completion?()
        }
    }

    func download(request: URLRequest,
                  expectedBytes: Int64,
                  progress: Progress?,
                  completion: @escaping
                      (Result<URL, Error>) -> Void) {
        guard let url = request.url else {
            completion(.failure(URLError(.badURL)))
            return
        }
        let key = Self.key(for: url)
        try? FileManager.default.createDirectory(
            at: downloadsURL, withIntermediateDirectories: true)
        // Payload cache: a previous (possibly background,
        // app-killed) run already fetched it. Caller
        // verifies sha256, so a stale/corrupt cache file
        // fails verification there, never silently used.
        let payload = payloadURL(key)
        if FileManager.default.fileExists(
            atPath: payload.path) {
            let target = FileManager.default
                .temporaryDirectory
                .appendingPathComponent(
                    "dict-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(
                    at: payload, to: target)
                clearState(key)
                completion(.success(target))
                return
            } catch {
                try? FileManager.default.removeItem(at: payload)
            }
        }
        // A chain for this URL is already running (started
        // before a kill, adopted by reattach): attach to
        // it instead of starting a competing chain that
        // would append the same chunk twice.
        lock.lock()
        if let existing = jobs[key],
           existing.completion == nil {
            existing.progress = progress
            existing.completion = completion
            existing.meta.expectedBytes = expectedBytes
            let paused = existing.userPaused
            lock.unlock()
            saveMeta(key, existing.meta)
            reportProgress(existing)
            if paused {
                // Explicit user-driven download call
                // overrides a stale pause.
                existing.userPaused = false
                existing.meta.paused = false
                saveMeta(key, existing.meta)
                startChunk(job: existing)
            }
            return
        }
        lock.unlock()
        var meta = loadMeta(key) ?? JobMeta(
            url: url.absoluteString,
            expectedBytes: expectedBytes,
            receivedBytes: 0, paused: false)
        meta.url = url.absoluteString
        meta.expectedBytes = expectedBytes
        meta.paused = false
        meta.receivedBytes = partSize(key)
        saveMeta(key, meta)
        let job = Job(key: key, meta: meta)
        job.progress = progress
        job.completion = completion
        lock.lock()
        jobs[key] = job
        retryCounts[key] = 0
        lock.unlock()
        reportProgress(job)
        startChunk(job: job)
    }

    private func transferURL(_ job: Job) -> URL? {
        guard let base = URL(string: job.meta.url)
        else { return nil }
        if job.meta.compressed,
           !job.meta.compressedUnavailable {
            return URL(string: base.absoluteString + ".gz")
        }
        return base
    }

    private func startChunk(job: Job) {
        guard !job.userPaused else { return }
        let offset = partSize(job.key)
        job.meta.receivedBytes = offset
        if job.meta.totalBytes > 0,
           offset >= job.meta.totalBytes {
            assemble(job: job)
            return
        }
        guard let url = transferURL(job) else {
            finish(job.key, .failure(URLError(.badURL)))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Identity: the .gz sibling is already the
        // compressed bytes; a Content-Encoding layer on
        // top would break Range accounting again.
        request.setValue("identity",
                         forHTTPHeaderField: "Accept-Encoding")
        let end = offset + Self.chunkBytes - 1
        request.setValue("bytes=\(offset)-\(end)",
                         forHTTPHeaderField: "Range")
        let task = ensureSession()
            .downloadTask(with: request)
        task.taskDescription = job.key
        lock.lock()
        job.task = task
        job.chunkOffset = offset
        lock.unlock()
        saveMeta(job.key, job.meta)
        task.resume()
    }

    /// Pause the (single, serial-import) active download.
    /// The part file is the resume state; nothing else
    /// needs saving, so pause survives a kill.
    func pauseActive() {
        lock.lock()
        let active = jobs.values.first {
            $0.task?.state == .running
        } ?? jobs.values.first
        lock.unlock()
        guard let active else { return }
        active.userPaused = true
        active.meta.paused = true
        active.meta.receivedBytes = partSize(active.key)
        saveMeta(active.key, active.meta)
        active.task?.cancel()
    }

    func resumeActive() {
        lock.lock()
        let paused = jobs.values.first { $0.userPaused }
        lock.unlock()
        if let paused {
            paused.userPaused = false
            paused.meta.paused = false
            saveMeta(paused.key, paused.meta)
            startChunk(job: paused)
            return
        }
        // No in-memory job (app was killed while paused):
        // rebuild from disk and continue the chain.
        for meta in allMetas() where meta.paused {
            let key = Self.key(
                for: URL(string: meta.url)
                    ?? URL(fileURLWithPath: "/"))
            var resumed = meta
            resumed.paused = false
            saveMeta(key, resumed)
            let job = Job(key: key, meta: resumed)
            lock.lock()
            jobs[key] = job
            lock.unlock()
            startChunk(job: job)
            return
        }
    }

    func hasCachedPayload(for url: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: payloadURL(Self.key(for: url)).path)
    }

    var isPaused: Bool {
        lock.lock()
        let inMemory = jobs.values.contains {
            $0.userPaused
        }
        lock.unlock()
        if inMemory { return true }
        return allMetas().contains { $0.paused }
    }

    /// Persisted unfinished download, for UI after
    /// relaunch. Received is the part file's real size,
    /// so progress is truthful even if the last meta
    /// write never happened.
    func pendingInfo() -> (received: Int64, total: Int64,
                           paused: Bool)? {
        pendingInfos().first.map {
            ($0.received, $0.total, $0.paused)
        }
    }

    /// Every persisted unfinished download with its URL,
    /// so the settings page can attach progress to the
    /// right pack row instead of one global line.
    func pendingInfos()
        -> [(url: String, received: Int64, total: Int64,
             paused: Bool)] {
        allMetas().map { meta in
            let key = Self.key(
                for: URL(string: meta.url)
                    ?? URL(fileURLWithPath: "/"))
            return (meta.url, partSize(key),
                    Self.transferTotal(meta), meta.paused)
        }
    }

    // MARK: - State files

    private func allMetas() -> [JobMeta] {
        let files = (try? FileManager.default
            .contentsOfDirectory(at: downloadsURL,
                                 includingPropertiesForKeys: nil))
            ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap {
                loadMeta($0.deletingPathExtension()
                    .lastPathComponent)
            }
    }

    private func loadMeta(_ key: String) -> JobMeta? {
        guard let data = try? Data(contentsOf: metaURL(key))
        else { return nil }
        return try? JSONDecoder().decode(JobMeta.self,
                                         from: data)
    }

    private func saveMeta(_ key: String, _ meta: JobMeta) {
        try? FileManager.default.createDirectory(
            at: downloadsURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: metaURL(key), options: .atomic)
        }
    }

    private func clearState(_ key: String) {
        try? FileManager.default.removeItem(at: metaURL(key))
        try? FileManager.default.removeItem(at: partURL(key))
        try? FileManager.default.removeItem(
            at: legacyResumeURL(key))
    }

    /// Progress denominator in transfer bytes. While
    /// the .gz size is still unknown (before the first
    /// chunk response) report 0 rather than the
    /// manifest's decompressed size: mixing gz received
    /// with a 142.9MB decompressed total made progress
    /// lie for the whole first chunk and beyond.
    static func transferTotal(_ meta: JobMeta) -> Int64 {
        if meta.totalBytes > 0 { return meta.totalBytes }
        return meta.compressed && !meta.compressedUnavailable
            ? 0 : meta.expectedBytes
    }

    /// Drop every persisted byte for a URL (part, meta,
    /// cached payload): verification failed upstream,
    /// so the next attempt must start from zero, never
    /// resume into the same corrupt state.
    func discard(for url: URL) {
        let key = Self.key(for: url)
        clearState(key)
        try? FileManager.default.removeItem(
            at: payloadURL(key))
    }

    /// Put a verified payload back into the cache:
    /// import failed downstream (not a corrupt
    /// download), so a retry must reuse these bytes
    /// instead of re-downloading tens of MB. The
    /// next download() hits the payload cache above.
    func cachePayload(_ payload: URL, for url: URL) {
        let key = Self.key(for: url)
        try? FileManager.default.createDirectory(
            at: downloadsURL,
            withIntermediateDirectories: true)
        try? FileManager.default.removeItem(
            at: payloadURL(key))
        try? FileManager.default.moveItem(
            at: payload, to: payloadURL(key))
    }

    private func reportProgress(_ job: Job) {
        let received = partSize(job.key)
        let total = Self.transferTotal(job.meta)
        guard total > 0 else {
            let handler = job.progress ?? onProgress
            DispatchQueue.main.async {
                handler?(0, received, 0)
            }
            return
        }
        let fraction = min(
            0.999, Double(received) / Double(total))
        let handler = job.progress ?? onProgress
        DispatchQueue.main.async {
            handler?(fraction, received, total)
        }
    }

    // MARK: - Assembly

    /// All transfer bytes are in the part file: produce
    /// the payload (gunzip when needed) and settle.
    private func assemble(job: Job) {
        let payload = payloadURL(job.key)
        try? FileManager.default.removeItem(at: payload)
        do {
            if job.meta.compressed,
               !job.meta.compressedUnavailable {
                try GzipFile.decompress(
                    from: partURL(job.key), to: payload)
            } else {
                try FileManager.default.moveItem(
                    at: partURL(job.key), to: payload)
            }
        } catch {
            // Corrupt transfer (bad gzip): drop the part
            // and re-download clean once, automatically,
            // instead of surfacing a verification failure
            // the user can only retry into the same state.
            clearState(job.key)
            if !job.assemblyRetried, !job.userPaused {
                job.assemblyRetried = true
                job.meta.totalBytes = 0
                job.meta.receivedBytes = 0
                saveMeta(job.key, job.meta)
                startChunk(job: job)
            } else {
                finish(job.key, .failure(error))
            }
            return
        }
        lock.lock()
        let hasCompletion = job.completion != nil
        lock.unlock()
        if hasCompletion {
            let target = FileManager.default
                .temporaryDirectory
                .appendingPathComponent(
                    "dict-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(
                    at: payload, to: target)
                clearState(job.key)
                reportDone(job)
                finish(job.key, .success(target))
            } catch {
                finish(job.key, .failure(error))
            }
        } else {
            // Relaunched by the system: payload stays
            // cached, Engine re-runs the pending import
            // which consumes it via download() cache hit.
            clearState(job.key)
            lock.lock()
            jobs[job.key] = nil
            lock.unlock()
            reportDone(job)
            onOrphanedFinish?()
        }
    }

    private func reportDone(_ job: Job) {
        let total = Self.transferTotal(job.meta)
        let handler = job.progress ?? onProgress
        DispatchQueue.main.async {
            handler?(1, total, total)
        }
    }

    // MARK: - Delegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let key = downloadTask.taskDescription
        else { return }
        lock.lock()
        let job = jobs[key]
        lock.unlock()
        guard let job else { return }
        // Live progress = persisted part + in-flight
        // chunk bytes. Meta is only rewritten at chunk
        // boundaries; the part file is the truth.
        let received = job.chunkOffset + totalBytesWritten
        let total = Self.transferTotal(job.meta)
        guard total > 0 else { return }
        let fraction = min(
            0.999, Double(received) / Double(total))
        let percent = Int(fraction * 100)
        guard percent != job.lastPercent else { return }
        job.lastPercent = percent
        let handler = job.progress ?? onProgress
        DispatchQueue.main.async {
            handler?(fraction, received, total)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let key = downloadTask.taskDescription
        else { return }
        lock.lock()
        var job = jobs[key]
        lock.unlock()
        if job == nil {
            // Task adopted implicitly (delegate fired
            // before reattach rebuilt the job).
            guard let meta = loadMeta(key) else { return }
            let rebuilt = Job(key: key, meta: meta)
            rebuilt.chunkOffset = partSize(key)
            lock.lock()
            jobs[key] = rebuilt
            lock.unlock()
            job = rebuilt
        }
        guard let job else { return }
        let http = downloadTask.response
            as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        // No .gz sibling on the server: fall back to the
        // raw URL (identity encoding, still chunked).
        if status == 404, job.meta.compressed,
           !job.meta.compressedUnavailable,
           partSize(key) == 0 {
            job.meta.compressedUnavailable = true
            job.meta.totalBytes = 0
            saveMeta(key, job.meta)
            startChunk(job: job)
            return
        }
        if status == 416 {
            // Range past end: part already complete, or
            // stale part from a different file version.
            if job.meta.totalBytes > 0,
               partSize(key) >= job.meta.totalBytes {
                assemble(job: job)
            } else {
                try? FileManager.default.removeItem(
                    at: partURL(key))
                job.meta.totalBytes = 0
                saveMeta(key, job.meta)
                startChunk(job: job)
            }
            return
        }
        guard status == 200 || status == 206 else {
            finish(key, .failure(URLError(
                .badServerResponse)))
            return
        }
        let range = http?.value(
            forHTTPHeaderField: "Content-Range")
            .flatMap(Self.contentRange)
        if let range {
            job.meta.totalBytes = range.total
        } else if status == 200,
                  let length = http?.value(
                      forHTTPHeaderField: "Content-Length"),
                  let total = Int64(length) {
            job.meta.totalBytes = total
        }
        let downloaded = (try? FileManager.default
            .attributesOfItem(atPath: location.path))
            .flatMap { ($0[.size] as? NSNumber)?.int64Value }
            ?? -1
        switch Self.chunkVerdict(
            status: status, range: range,
            fileSize: downloaded,
            chunkOffset: job.chunkOffset,
            partSize: partSize(key)) {
        case .ignoreDuplicate:
            // Already appended in a previous life; just
            // continue the chain from the part's end.
            if job.meta.totalBytes > 0,
               partSize(key) >= job.meta.totalBytes {
                assemble(job: job)
            } else if !job.userPaused {
                startChunk(job: job)
            }
            return
        case .retry:
            // Wrong splice point or short chunk: drop
            // only this chunk, keep the good part, and
            // re-request from its end (bounded, so a
            // persistently rewriting proxy fails visibly
            // instead of looping forever).
            lock.lock()
            let retries = (retryCounts[key] ?? 0) + 1
            retryCounts[key] = retries
            lock.unlock()
            if retries <= 5, !job.userPaused {
                startChunk(job: job)
            } else {
                finish(key, .failure(URLError(
                    .badServerResponse)))
            }
            return
        case .append, .replaceWhole:
            break
        }
        do {
            if status == 200, job.chunkOffset > 0 {
                // Server ignored Range and sent the whole
                // file: it replaces the part wholesale.
                try? FileManager.default.removeItem(
                    at: partURL(key))
                try FileManager.default.moveItem(
                    at: location, to: partURL(key))
            } else {
                try Self.appendFile(location,
                                    to: partURL(key))
            }
        } catch {
            finish(key, .failure(error))
            return
        }
        job.meta.receivedBytes = partSize(key)
        saveMeta(key, job.meta)
        lock.lock()
        retryCounts[key] = 0
        lock.unlock()
        reportProgress(job)
        if job.userPaused { return }
        if job.meta.totalBytes > 0,
           job.meta.receivedBytes >= job.meta.totalBytes {
            assemble(job: job)
        } else if status == 200 {
            // Whole file in one response.
            assemble(job: job)
        } else {
            startChunk(job: job)
        }
    }

    /// "bytes 0-4194303/66393230" -> 66393230.
    static func contentRangeTotal(
        _ value: String
    ) -> Int64? {
        contentRange(value)?.total
    }

    /// "bytes 4194304-8388607/66393230"
    /// -> (4194304, 8388607, 66393230).
    static func contentRange(
        _ value: String
    ) -> (start: Int64, end: Int64, total: Int64)? {
        let parts = value.split(separator: " ")
        guard parts.count == 2, parts[0] == "bytes"
        else { return nil }
        let rangeTotal = parts[1].split(separator: "/")
        guard rangeTotal.count == 2,
              let total = Int64(rangeTotal[1])
        else { return nil }
        let bounds = rangeTotal[0].split(separator: "-")
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]), end >= start
        else { return nil }
        return (start, end, total)
    }

    enum ChunkVerdict: Equatable {
        case append, replaceWhole, ignoreDuplicate, retry
    }

    /// A chunk may only splice into the part file when
    /// the server's Content-Range starts exactly where
    /// the part ends and the delivered byte count
    /// matches the range. Anything else (duplicate
    /// delegate delivery after a relaunch, a second
    /// chain racing the same part, a proxy rewriting
    /// ranges) must never append: that splice is how a
    /// 66MB pack ends up failing sha256 after an
    /// overnight download.
    static func chunkVerdict(
        status: Int, range: (start: Int64, end: Int64,
                             total: Int64)?,
        fileSize: Int64, chunkOffset: Int64,
        partSize: Int64
    ) -> ChunkVerdict {
        if status == 200 {
            if let range, fileSize != range.total {
                return .retry
            }
            return .replaceWhole
        }
        guard status == 206, let range else { return .retry }
        if partSize > chunkOffset,
           range.start == chunkOffset,
           partSize >= range.end + 1 {
            return .ignoreDuplicate
        }
        guard range.start == chunkOffset,
              partSize == chunkOffset,
              fileSize == range.end - range.start + 1
        else { return .retry }
        return .append
    }

    private static func appendFile(
        _ source: URL, to destination: URL
    ) throws {
        if !FileManager.default.fileExists(
            atPath: destination.path) {
            try FileManager.default.moveItem(
                at: source, to: destination)
            return
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(
            forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        while true {
            let chunk = try autoreleasepool {
                try input.read(upToCount: 262_144)
            }
            guard let chunk, !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
        }
        try output.synchronize()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error,
              let key = task.taskDescription else { return }
        lock.lock()
        let job = jobs[key]
        lock.unlock()
        guard let job, !job.userPaused else { return }
        // Chunk failed: completed chunks are safe in the
        // part file, so retry is just the next chunk
        // request from the same offset.
        lock.lock()
        let retries = (retryCounts[key] ?? 0) + 1
        retryCounts[key] = retries
        lock.unlock()
        let transient: Set<URLError.Code> = [
            .timedOut, .cannotConnectToHost,
            .networkConnectionLost, .notConnectedToInternet,
            .cannotFindHost, .dnsLookupFailed,
            .cancelled,
        ]
        if retries <= 5,
           let urlError = error as? URLError,
           transient.contains(urlError.code) {
            let delay = min(60.0, pow(2.0, Double(retries)))
            DispatchQueue.global().asyncAfter(
                deadline: .now() + delay) { [weak self] in
                guard let self, !job.userPaused else { return }
                self.startChunk(job: job)
            }
            return
        }
        finish(key, .failure(error))
    }

    func urlSessionDidFinishEvents(
        forBackgroundURLSession session: URLSession
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }

    private func finish(_ key: String,
                        _ result: Result<URL, Error>) {
        lock.lock()
        let job = jobs[key]
        jobs[key] = nil
        retryCounts[key] = nil
        lock.unlock()
        if let completion = job?.completion {
            completion(result)
        } else if case .failure = result {
            // Orphan chain failed for good: clear meta so
            // UI does not show a zombie progress forever.
            // Part file stays for a future manual retry.
            if let job {
                var meta = job.meta
                meta.paused = true
                meta.receivedBytes = partSize(key)
                saveMeta(key, meta)
            }
        }
    }
}

/// Streaming gzip decompression with bounded memory:
/// parse the gzip header, raw-inflate the body through
/// the Compression framework in 256KB slices, verify
/// the ISIZE trailer. The 66MB pack expands to 150MB;
/// neither side is ever held whole in memory (the
/// whole-buffer autoreleasepool lesson applies here
/// too: per-slice pools).
enum GzipFile {
    static func decompress(from source: URL,
                           to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let header = try input.read(upToCount: 65_536)
            ?? Data()
        let bodyOffset = try gzipHeaderLength(header)
        // Trailer: CRC32 + ISIZE, last 8 bytes.
        let fileSize = try input.seekToEnd()
        guard fileSize > UInt64(bodyOffset + 8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try input.seek(toOffset: fileSize - 8)
        let trailer = try input.read(upToCount: 8) ?? Data()
        guard trailer.count == 8 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // ISIZE (decompressed size mod 2^32) is trailer
        // bytes 4-7; CRC32 in 0-3 is not re-verified --
        // the caller sha256-checks the whole payload.
        let expectedSize: UInt32 = trailer.withUnsafeBytes { buf in
            let b0 = UInt32(buf[4])
            let b1 = UInt32(buf[5]) << 8
            let b2 = UInt32(buf[6]) << 16
            let b3 = UInt32(buf[7]) << 24
            return b0 | b1 | b2 | b3
        }
        try input.seek(toOffset: UInt64(bodyOffset))
        FileManager.default.createFile(
            atPath: destination.path, contents: nil)
        let output = try FileHandle(
            forWritingTo: destination)
        defer { try? output.close() }

        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(
                bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0, state: nil)
        guard compression_stream_init(
            &stream, COMPRESSION_STREAM_DECODE,
            COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw CocoaError(.fileReadCorruptFile) }
        defer { compression_stream_destroy(&stream) }

        let bodyBytes = fileSize - 8 - UInt64(bodyOffset)
        var consumed: UInt64 = 0
        var produced: UInt64 = 0
        var outBuffer = [UInt8](
            repeating: 0, count: 262_144)
        var status = COMPRESSION_STATUS_OK
        while status == COMPRESSION_STATUS_OK {
            let want = min(
                UInt64(262_144), bodyBytes - consumed)
            let chunk: Data? = want > 0
                ? try autoreleasepool {
                    try input.read(upToCount: Int(want))
                }
                : nil
            guard let chunk, !chunk.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            consumed += UInt64(chunk.count)
            let isFinal = consumed >= bodyBytes
            let flags = isFinal
                ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                : 0
            var chunkBytes = [UInt8](chunk)
            // Feed this slice, draining output until the
            // decoder has consumed it all (dst may fill
            // several times per input slice; src_ptr /
            // src_size are advanced by the framework and
            // must not be reset mid-slice).
            try chunkBytes.withUnsafeMutableBufferPointer {
                src in
                stream.src_ptr = UnsafePointer(src.baseAddress!)
                stream.src_size = src.count
                while stream.src_size > 0
                    || status == COMPRESSION_STATUS_OK
                        && isFinal {
                    status = outBuffer
                        .withUnsafeMutableBufferPointer { dst in
                            stream.dst_ptr = dst.baseAddress!
                            stream.dst_size = dst.count
                            return compression_stream_process(
                                &stream, flags)
                        }
                    let written = outBuffer.count
                        - stream.dst_size
                    if written > 0 {
                        try output.write(contentsOf: Data(
                            outBuffer.prefix(written)))
                        produced += UInt64(written)
                    }
                    if status != COMPRESSION_STATUS_OK {
                        break
                    }
                    if !isFinal, stream.src_size == 0,
                       stream.dst_size > 0 {
                        break
                    }
                }
            }
            if isFinal { break }
        }
        guard status == COMPRESSION_STATUS_END,
              produced % 4_294_967_296
                  == UInt64(expectedSize)
        else { throw CocoaError(.fileReadCorruptFile) }
        try output.synchronize()
    }

    /// Length of the gzip header (RFC 1952): 10 fixed
    /// bytes plus optional extra field / filename /
    /// comment / header CRC per the FLG byte.
    static func gzipHeaderLength(
        _ data: Data
    ) throws -> Int {
        guard data.count >= 18,
              data[0] == 0x1f, data[1] == 0x8b,
              data[2] == 8
        else { throw CocoaError(.fileReadCorruptFile) }
        let flags = data[3]
        var offset = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard data.count >= offset + 2 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let xlen = Int(data[offset])
                | Int(data[offset + 1]) << 8
            offset += 2 + xlen
        }
        if flags & 0x08 != 0 {  // FNAME
            while offset < data.count, data[offset] != 0 {
                offset += 1
            }
            offset += 1
        }
        if flags & 0x10 != 0 {  // FCOMMENT
            while offset < data.count, data[offset] != 0 {
                offset += 1
            }
            offset += 1
        }
        if flags & 0x02 != 0 {  // FHCRC
            offset += 2
        }
        guard offset < data.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return offset
    }
}
