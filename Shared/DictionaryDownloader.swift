import CryptoKit
import Foundation

/// Resumable dictionary-pack downloader.
///
/// Host app: background URLSession (fixed identifier), so
/// downloads keep running after the app is backgrounded or
/// killed; the system relaunches the app on completion
/// (AppDelegate handleEvents -> Engine). Pause produces
/// resumeData persisted in the shared container, so a
/// paused/interrupted download continues where it stopped
/// instead of restarting -- the merged base pack is a
/// 66MB compressed / 150MB payload download, restarting
/// from zero on every network hiccup was the complaint.
///
/// Keyboard extension: app extensions cannot use
/// background sessions, so the pending-request channel
/// keeps a foreground default session; resumeData still
/// persists, so a later run (keyboard or app) continues
/// the same transfer via Range/resume data.
///
/// Completed payloads land in dicts/downloads/<key>.payload
/// and are handed to the caller as a file it owns (moved
/// out); metadata + resume data live beside it. Network
/// errors with resume data auto-retry with backoff.
final class DictionaryDownloader: NSObject,
    URLSessionDownloadDelegate {
    static let shared = DictionaryDownloader()

    typealias Progress = (_ fraction: Double,
                          _ received: Int64,
                          _ total: Int64) -> Void

    struct JobMeta: Codable {
        var url: String
        var expectedBytes: Int64
        var receivedBytes: Int64
        var paused: Bool
    }

    /// Fired when a download finishes with no in-memory
    /// completion attached (app relaunched by the system
    /// after being killed). Engine re-runs the persisted
    /// pending import, which then hits the payload cache.
    var onOrphanedFinish: (() -> Void)?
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
        var progress: Progress?
        var completion: ((Result<URL, Error>) -> Void)?
        var lastPercent = -1
        var userPaused = false
        init(key: String, meta: JobMeta) {
            self.key = key
            self.meta = meta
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
    private func resumeURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).resume")
    }
    private func payloadURL(_ key: String) -> URL {
        downloadsURL.appendingPathComponent("\(key).payload")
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

    /// Reattach to tasks the system kept running while the
    /// app was gone. Call on launch (and from
    /// handleEventsForBackgroundURLSession).
    func reattach() {
        let session = ensureSession()
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            for case let task as URLSessionDownloadTask
                in tasks {
                guard let key = task.taskDescription,
                      let meta = self.loadMeta(key)
                else { continue }
                self.lock.lock()
                if self.jobs[key] == nil {
                    let job = Job(key: key, meta: meta)
                    job.task = task
                    self.jobs[key] = job
                }
                self.lock.unlock()
            }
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
        let meta = JobMeta(url: url.absoluteString,
                           expectedBytes: expectedBytes,
                           receivedBytes: loadMeta(key)?
                               .receivedBytes ?? 0,
                           paused: false)
        saveMeta(key, meta)
        let job = Job(key: key, meta: meta)
        job.progress = progress
        job.completion = completion
        lock.lock()
        jobs[key] = job
        retryCounts[key] = 0
        lock.unlock()
        startTask(job: job, request: request)
    }

    private func startTask(job: Job, request: URLRequest) {
        let session = ensureSession()
        let task: URLSessionDownloadTask
        if let resume = try? Data(
            contentsOf: resumeURL(job.key)),
           !resume.isEmpty {
            task = session.downloadTask(
                withResumeData: resume)
        } else {
            task = session.downloadTask(with: request)
        }
        task.taskDescription = job.key
        lock.lock()
        job.task = task
        lock.unlock()
        task.resume()
    }

    /// Pause the (single, serial-import) active download.
    /// Resume data persists, so continue works after the
    /// app is killed too.
    func pauseActive() {
        lock.lock()
        let active = jobs.values.first {
            $0.task?.state == .running
        }
        lock.unlock()
        guard let active, let task = active.task else {
            return
        }
        active.userPaused = true
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self else { return }
            if let data {
                try? data.write(to: self.resumeURL(active.key),
                                options: .atomic)
            }
            active.meta.paused = true
            self.saveMeta(active.key, active.meta)
        })
    }

    func resumeActive() {
        lock.lock()
        let paused = jobs.values.first { $0.userPaused }
        lock.unlock()
        guard let paused,
              let url = URL(string: paused.meta.url)
        else { return }
        paused.userPaused = false
        paused.meta.paused = false
        saveMeta(paused.key, paused.meta)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        startTask(job: paused, request: request)
    }

    func hasCachedPayload(for url: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: payloadURL(Self.key(for: url)).path)
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return jobs.values.contains { $0.userPaused }
    }

    /// Persisted unfinished download, for UI after relaunch
    /// (paused or interrupted while the app was gone).
    func pendingInfo() -> (received: Int64, total: Int64,
                           paused: Bool)? {
        let files = (try? FileManager.default
            .contentsOfDirectory(at: downloadsURL,
                                 includingPropertiesForKeys: nil))
            ?? []
        for file in files where file.pathExtension == "json" {
            let key = file.deletingPathExtension()
                .lastPathComponent
            if let meta = loadMeta(key) {
                return (meta.receivedBytes,
                        meta.expectedBytes, meta.paused)
            }
        }
        return nil
    }

    // MARK: - State files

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
        try? FileManager.default.removeItem(
            at: resumeURL(key))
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
        let total = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : job.meta.expectedBytes
        job.meta.receivedBytes = totalBytesWritten
        guard total > 0, let progress = job.progress
        else { return }
        let fraction = min(
            1, Double(totalBytesWritten) / Double(total))
        let percent = Int(fraction * 100)
        guard percent != job.lastPercent else { return }
        job.lastPercent = percent
        saveMeta(key, job.meta)
        DispatchQueue.main.async {
            progress(fraction, totalBytesWritten, total)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let key = downloadTask.taskDescription
        else { return }
        try? FileManager.default.createDirectory(
            at: downloadsURL, withIntermediateDirectories: true)
        let payload = payloadURL(key)
        try? FileManager.default.removeItem(at: payload)
        do {
            try FileManager.default.moveItem(at: location,
                                             to: payload)
        } catch {
            finish(key, .failure(error))
            return
        }
        lock.lock()
        let job = jobs[key]
        lock.unlock()
        if let job, job.completion != nil {
            // Hand the payload over as a caller-owned temp
            // file, same contract as before.
            let target = FileManager.default
                .temporaryDirectory
                .appendingPathComponent(
                    "dict-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(
                    at: payload, to: target)
                clearState(key)
                finish(key, .success(target))
            } catch {
                finish(key, .failure(error))
            }
        } else {
            // Relaunched by the system: payload stays
            // cached, Engine re-runs the pending import
            // which consumes it via download() cache hit.
            clearState(key)
            lock.lock()
            jobs[key] = nil
            lock.unlock()
            onOrphanedFinish?()
        }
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
        guard let job else { return }
        if job.userPaused { return } // resume data saved
        let nsError = error as NSError
        if let resume = nsError.userInfo[
            NSURLSessionDownloadTaskResumeData] as? Data {
            try? resume.write(to: resumeURL(key),
                              options: .atomic)
        }
        // Auto-retry transient network failures with
        // backoff, continuing from resume data.
        lock.lock()
        let retries = (retryCounts[key] ?? 0) + 1
        retryCounts[key] = retries
        lock.unlock()
        let transient: Set<URLError.Code> = [
            .timedOut, .cannotConnectToHost,
            .networkConnectionLost, .notConnectedToInternet,
            .cannotFindHost, .dnsLookupFailed,
        ]
        if retries <= 5,
           let urlError = error as? URLError,
           transient.contains(urlError.code),
           let url = URL(string: job.meta.url) {
            let delay = min(60.0, pow(2.0, Double(retries)))
            DispatchQueue.global().asyncAfter(
                deadline: .now() + delay) { [weak self] in
                guard let self, !job.userPaused else { return }
                var request = URLRequest(url: url)
                request.cachePolicy =
                    .reloadIgnoringLocalCacheData
                self.startTask(job: job, request: request)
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
        job?.completion?(result)
    }
}
