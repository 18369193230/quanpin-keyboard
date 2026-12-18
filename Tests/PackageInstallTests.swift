import XCTest
@testable import Shuangpin

final class PackageInstallTests: XCTestCase {
    func testSHA256KnownVectors() throws {
        // FIPS 180-4 "abc" vector.
        let expected =
            "ba7816bf8f01cfea414140de5dae2223"
            + "b00361a396177a9cb410ff61f20015ad"
        XCTAssertEqual(
            PackageInstall.sha256Hex(of: Data("abc".utf8)),
            expected)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pkginstall-\(UUID().uuidString).bin")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            try PackageInstall.sha256Hex(ofFileAt: url),
            expected)
    }

    func testAtomicReplaceNewAndExisting() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pkginstall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("pack.txt")
        let staging = dir.appendingPathComponent("staging.txt")
        try Data("one".utf8).write(to: staging)
        try PackageInstall.atomicReplace(
            staging: staging, destination: dest)
        XCTAssertEqual(
            try String(contentsOf: dest, encoding: .utf8),
            "one")
        try Data("two".utf8).write(to: staging)
        try PackageInstall.atomicReplace(
            staging: staging, destination: dest)
        XCTAssertEqual(
            try String(contentsOf: dest, encoding: .utf8),
            "two")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: staging.path))
    }

    func testInstallGateRejectsConcurrentRun() {
        let gate = InstallGate(label: "test.gate")
        let started = expectation(description: "started")
        let release = DispatchSemaphore(value: 0)
        let done = expectation(description: "done")
        gate.run(progress: { value in
            if case .done = value { done.fulfill() }
        }) { _ in
            started.fulfill()
            release.wait()
        }
        wait(for: [started], timeout: 5)
        let rejected = expectation(description: "rejected")
        gate.run(progress: { value in
            if case .failed = value { rejected.fulfill() }
        }) { _ in
            XCTFail("concurrent work must not run")
        }
        wait(for: [rejected], timeout: 5)
        release.signal()
        wait(for: [done], timeout: 5)
    }
}
