import Compression
import CoreML
import CryptoKit
import Foundation

/// VimeML model package installation, owned by the host
/// app: download the zip, verify SHA-256, extract, compile
/// with MLModel.compileModel, and swap the compiled
/// .mlmodelc + vocab into the App Group shared container
/// (SharedContainer.modelDirectory()). The keyboard only
/// loads the compiled product from there; the download /
/// unzip / compile memory peak no longer happens inside
/// the extension.
///
/// Cross-process note: a .mlmodelc is a directory of
/// compiled artifacts; compiling it in the app process and
/// loading it with MLModel(contentsOf:) in the keyboard
/// process is the standard App Group sharing pattern.
/// Still unverified on device in this build -- if loading
/// a model compiled by another process misbehaves, the
/// reranker fails closed (candidates untouched) and the
/// fallback is compiling in the keyboard from a shared
/// .mlpackage.
enum ModelInstaller {
    /// Bump when the package/interface changes: devices
    /// with an older model on disk must re-download instead
    /// of loading it with the new interface. Recorded in
    /// the shared suite so the keyboard can tell.
    /// v4 adds step functions to the ANE package; the
    /// step function is no longer loaded (local model
    /// association off, 2026-12-17), the package is
    /// kept as-is for score/prefix rerank. v3 ANE
    /// packages still rerank, so isInstalled accepts
    /// >= 3.
    static let modelVersion = 4

    static var installedVersion: Int {
        Settings.defaults.integer(
            forKey: "vimeml_model_version")
    }

    static var modelDirectory: URL {
        SharedContainer.modelDirectory()
    }

    /// ANE package (v3, fixed-shape int8c) lives beside
    /// the legacy CPU package (v2 kvbatch-v4): installing
    /// v3 never deletes v2, so the keyboard can fall back
    /// if the ANE package fails to load on device.
    static var hasANEFiles: Bool {
        let dir = modelDirectory
        return FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "model-ane.mlmodelc").path)
            && FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(
                    "vimeml-vocab.txt").path)
    }

    static var hasLegacyFiles: Bool {
        let dir = modelDirectory
        return FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "model.mlmodelc").path)
            && FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(
                    "vimeml-vocab.txt").path)
    }

    static var hasModelFiles: Bool {
        hasANEFiles || hasLegacyFiles
    }

    /// Usable for reranking: ANE package recorded, or the
    /// legacy package still on disk (pre-v3 installs keep
    /// working until the user downloads the ANE package).
    static var isInstalled: Bool {
        (hasANEFiles && installedVersion >= 3)
            || hasLegacyFiles
    }

    /// ANE package installed and recorded; the app button
    /// shows "update" until this is true.
    static var isANEInstalled: Bool {
        hasANEFiles && installedVersion == modelVersion
    }

    /// ANE package usable for reranking (v3+). Gating
    /// rerank on == modelVersion silently dropped v3
    /// installs to the legacy CPU package after the v4
    /// bump (loadMs legacy on device).
    static var hasANEModel: Bool {
        hasANEFiles && installedVersion >= 3
    }

    enum Progress {
        case downloading(Double)
        case installing
        case done
        case failed(String)
    }

    private static let packageURL = URL(
        string: "https://model.jtcdm.xyz/vimeml-zh-v2-ane-step-int8c.zip")!
    private static let packageSHA256 =
        "26c0b049281545b460b675b9de867a7c6865070cbb22307dbb336ca63296aa02"

    private static let queue = DispatchQueue(
        label: "shuangpin.model-installer", qos: .userInitiated,
        autoreleaseFrequency: .workItem)
    private static var installing = false
    private static let installingLock = NSLock()

    /// Download + install into the shared container.
    /// Progress fires on the main queue. One install at a
    /// time; a second call while busy reports failure
    /// instead of queueing a duplicate 23MB download.
    static func install(
        progress: @escaping (Progress) -> Void
    ) {
        installingLock.lock()
        let busy = installing
        if !busy { installing = true }
        installingLock.unlock()
        guard !busy else {
            DispatchQueue.main.async {
                progress(.failed("正在下载中，请稍候"))
            }
            return
        }
        let report: (Progress) -> Void = { value in
            DispatchQueue.main.async { progress(value) }
        }
        queue.async {
            defer {
                installingLock.lock()
                installing = false
                installingLock.unlock()
            }
            do {
                try downloadAndInstall(report: report)
                report(.done)
            } catch {
                report(.failed(String(describing: error)))
            }
        }
    }

    private static func downloadAndInstall(
        report: @escaping (Progress) -> Void
    ) throws {
        let dir = modelDirectory
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        report(.downloading(0))
        let zipURL = try download(report: report)
        defer { try? FileManager.default.removeItem(at: zipURL) }
        report(.installing)
        guard try sha256Hex(ofFileAt: zipURL)
                == packageSHA256 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let staging = dir.appendingPathComponent("staging")
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try ZipArchive.extract(zipURL, to: staging)
        let package = staging.appendingPathComponent(
            "model.mlpackage")
        let compiled = try MLModel.compileModel(at: package)
        // Swap only after the new package compiled: keep
        // the old model as backup until the new one is in
        // place, so a failed update never leaves no model.
        // The keyboard may hold the old .mlmodelc loaded;
        // moving it aside does not disturb the loaded model,
        // and it picks the new one up on next appear when
        // the recorded version changes.
        let target = dir.appendingPathComponent("model-ane.mlmodelc")
        let backup = dir.appendingPathComponent(
            "model-ane.mlmodelc.bak")
        try? FileManager.default.removeItem(at: backup)
        let hadOld = FileManager.default.fileExists(
            atPath: target.path)
        if hadOld {
            try FileManager.default.moveItem(
                at: target, to: backup)
        }
        do {
            try FileManager.default.moveItem(
                at: compiled, to: target)
        } catch {
            if hadOld {
                try? FileManager.default.moveItem(
                    at: backup, to: target)
            }
            throw error
        }
        try? FileManager.default.removeItem(at: backup)
        let vocabSource = staging.appendingPathComponent(
            "vimeml-vocab.txt")
        let vocabTarget = dir.appendingPathComponent(
            "vimeml-vocab.txt")
        let vocabStaging = dir.appendingPathComponent(
            ".migrating-vimeml-vocab.txt")
        try? FileManager.default.removeItem(at: vocabStaging)
        try FileManager.default.copyItem(
            at: vocabSource, to: vocabStaging)
        try? FileManager.default.removeItem(at: vocabTarget)
        try FileManager.default.moveItem(
            at: vocabStaging, to: vocabTarget)
        // Record the version last: the keyboard treats a
        // version change as "new model ready" and reloads.
        Settings.defaults.set(
            modelVersion, forKey: "vimeml_model_version")
    }

    /// Blocking download on the installer queue, bridging
    /// URLSession delegate callbacks (progress + the
    /// move-out-of-temp-location requirement).
    private static func download(
        report: @escaping (Progress) -> Void
    ) throws -> URL {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<URL, Error>?
        let delegate = DownloadDelegate(
            directory: modelDirectory, report: report
        ) { outcome in
            result = outcome
            semaphore.signal()
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 120
        let session = URLSession(
            configuration: config, delegate: delegate,
            delegateQueue: nil)
        let task = session.downloadTask(with: packageURL)
        task.resume()
        // Bounded wait: a stuck download must not block the
        // installer queue (and every later retry) forever.
        if semaphore.wait(timeout: .now() + 130) == .timedOut {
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
        private let report: (Progress) -> Void
        private let finish: (Result<URL, Error>) -> Void
        private var finished = false
        private let lock = NSLock()

        init(directory: URL,
             report: @escaping (Progress) -> Void,
             finish: @escaping (Result<URL, Error>) -> Void) {
            self.directory = directory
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
            // returns; move it into the model directory
            // synchronously. Never read the whole 23MB
            // package into memory.
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(
                    "package.zip")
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

    /// SHA-256 of a file in 1MB chunks, never whole-file.
    private static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // Per-chunk pool: readData chunks are
            // autoreleased and otherwise pile up for the
            // whole file in the caller's pool.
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
}

/// Minimal read-only ZIP extractor for the model package,
/// so no third-party dependency is needed. The package is
/// stored uncompressed (the weights do not compress), so
/// only stored entries are supported; anything else is
/// rejected.
enum ZipArchive {
    static func extract(_ zipURL: URL, to directory: URL) throws {
        let data = try Data(contentsOf: zipURL,
                            options: .alwaysMapped)
        var offset = 0
        while offset + 30 <= data.count {
            let signature = data.readUInt32(at: offset)
            if signature == 0x0201_4b50 || signature == 0x0605_4b50 {
                break  // central directory / end record
            }
            guard signature == 0x0403_4b50 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let method = data.readUInt16(at: offset + 8)
            let size = Int(data.readUInt32(at: offset + 18))
            let rawSize = Int(data.readUInt32(at: offset + 22))
            let nameLength = Int(data.readUInt16(at: offset + 26))
            let extraLength = Int(data.readUInt16(at: offset + 28))
            let nameStart = offset + 30
            let name = String(
                decoding: data[nameStart..<(nameStart + nameLength)],
                as: UTF8.self)
            let bodyStart = nameStart + nameLength + extraLength
            let body = data[bodyStart..<(bodyStart + size)]
            offset = bodyStart + size
            // Reject path traversal; our package has none.
            guard !name.contains(".."), !name.hasPrefix("/") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if name.hasSuffix("/") { continue }
            let payload: Data
            if method == 0 {
                payload = Data(body)
            } else if method == 8 {
                payload = try inflate(Data(body), rawSize: rawSize)
            } else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let target = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try payload.write(to: target)
        }
    }
    private static func inflate(_ data: Data, rawSize: Int) throws -> Data {
        var output = Data(count: rawSize)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    rawSize,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == rawSize else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return output
    }
}

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }
    func readUInt32(at offset: Int) -> UInt32 {
        UInt32(readUInt16(at: offset))
            | UInt32(readUInt16(at: offset + 2)) << 16
    }
}
