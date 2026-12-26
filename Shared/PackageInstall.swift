import CryptoKit
import Foundation

/// One implementation for every downloadable package
/// (VimeML model, wanxiang gram, dictionary text packs):
/// progress reporting, the blocking download bridge,
/// SHA-256 verification and atomic file swap used to be
/// copy-pasted per package (ModelInstaller and the
/// retired gram installer
/// each carried a DownloadDelegate + sha256Hex, Engine a
/// third sha256 and four replace-or-move blocks).
/// Package-specific install steps (unzip/compile, index
/// build, DB merge) stay with their owners; only the
/// shared mechanics live here.

/// Install progress, fired on the main queue.
enum InstallProgress {
    case downloading(Double)
    case installing
    case done
    case failed(String)
}

/// One-at-a-time install gate: busy lock + serial
/// queue + main-queue progress + done/failed. Model
/// and gram installers each carried a copy.
final class InstallGate {
    private let queue: DispatchQueue
    private var installing = false
    private let lock = NSLock()

    init(label: String) {
        queue = DispatchQueue(
            label: label, qos: .userInitiated,
            autoreleaseFrequency: .workItem)
    }

    func run(
        progress: @escaping (InstallProgress) -> Void,
        work: @escaping (
            @escaping (InstallProgress) -> Void
        ) throws -> Void
    ) {
        lock.lock()
        let busy = installing
        if !busy { installing = true }
        lock.unlock()
        guard !busy else {
            DispatchQueue.main.async {
                progress(.failed("正在下载中，请稍候"))
            }
            return
        }
        let report: (InstallProgress) -> Void = { value in
            DispatchQueue.main.async { progress(value) }
        }
        queue.async { [self] in
            defer {
                lock.lock()
                installing = false
                lock.unlock()
            }
            do {
                try work(report)
                report(.done)
            } catch {
                report(.failed(String(describing: error)))
            }
        }
    }
}

enum PackageInstall {
    /// Blocking download on the caller's queue, bridging
    /// URLSession delegate callbacks (progress + the
    /// move-out-of-temp-location requirement). The file
    /// lands in `directory` under `filename`; caller
    /// deletes it. Bounded wait: a stuck download must
    /// not block the installer queue (and every later
    /// retry) forever.
    static func download(
        _ url: URL, to directory: URL, filename: String,
        resourceTimeout: TimeInterval,
        report: @escaping (InstallProgress) -> Void
    ) throws -> URL {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<URL, Error>?
        let delegate = DownloadDelegate(
            directory: directory, filename: filename,
            report: report
        ) { outcome in
            result = outcome
            semaphore.signal()
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = resourceTimeout
        let session = URLSession(
            configuration: config, delegate: delegate,
            delegateQueue: nil)
        let task = session.downloadTask(with: url)
        task.resume()
        if semaphore.wait(
            timeout: .now() + resourceTimeout + 10)
            == .timedOut {
            task.cancel()
            session.invalidateAndCancel()
            throw CocoaError(.fileReadUnknown)
        }
        session.invalidateAndCancel()
        return try result!.get()
    }

    private final class DownloadDelegate: NSObject,
        URLSessionDownloadDelegate {
        private let directory: URL
        private let filename: String
        private let report: (InstallProgress) -> Void
        private let finish: (Result<URL, Error>) -> Void
        private var finished = false
        private let lock = NSLock()

        init(directory: URL, filename: String,
             report: @escaping (InstallProgress) -> Void,
             finish: @escaping (Result<URL, Error>) -> Void) {
            self.directory = directory
            self.filename = filename
            self.report = report
            self.finish = finish
        }

        private func complete(_ result: Result<URL, Error>) {
            lock.lock()
            let already = finished
            finished = true
            lock.unlock()
            if !already { finish(result) }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            report(.downloading(
                Double(totalBytesWritten)
                    / Double(totalBytesExpectedToWrite)))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            // The system deletes `location` when this
            // returns; move it into place synchronously.
            // Never read the whole package into memory.
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true)
                let target = directory
                    .appendingPathComponent(filename)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(
                    at: location, to: target)
                complete(.success(target))
            } catch {
                complete(.failure(error))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error { complete(.failure(error)) }
        }
    }

    /// SHA-256 hex of a file in 1MB chunks, never
    /// whole-file (the 106MB poetry pack held in heap
    /// when chunks piled up in the caller's pool).
    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            var done = false
            autoreleasepool {
                let chunk = handle.readData(ofLength: 1 << 20)
                if chunk.isEmpty { done = true; return }
                hasher.update(data: chunk)
            }
            if done { break }
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// (path, size, mtime) identity of a pack file, for
    /// reload-if-changed checks (poetry/English loaders
    /// each carried a copy). nil when missing.
    static func fileStamp(of url: URL) -> String? {
        guard let attrs = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }
        return url.path + "|" + size.stringValue + "|"
            + String(mtime.timeIntervalSince1970)
    }

    /// Atomic swap: readers mmap-ing `destination` see
    /// the whole old file or the whole new one, never a
    /// partial write. `staging` must be on the same
    /// volume (same directory in every caller).
    static func atomicReplace(
        staging: URL, destination: URL
    ) throws {
        if FileManager.default.fileExists(
            atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(
                destination, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(
                at: staging, to: destination)
        }
    }
}
