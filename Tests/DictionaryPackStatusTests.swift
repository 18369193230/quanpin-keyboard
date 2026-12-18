import XCTest
@testable import Shuangpin

final class DictionaryPackStatusTests: XCTestCase {
    private func resolve(
        installed: String?, latest: String = "2026.12.18.1",
        isAddon: Bool = false, hasBase: Bool = true,
        pending: (paused: Bool, fraction: Double)? = nil,
        override: String? = nil
    ) -> String {
        DictionaryPackStatus.resolve(
            installedVersion: installed,
            latestVersion: latest, isAddon: isAddon,
            hasBaseDictionary: hasBase,
            pending: pending, override: override)
    }

    func testInstalledStates() {
        XCTAssertEqual(resolve(installed: "2026.12.18.1"),
                       "已是最新")
        XCTAssertEqual(resolve(installed: "2026.12.16.1"),
                       "可更新")
        XCTAssertEqual(resolve(installed: nil), "未安装")
        XCTAssertEqual(
            resolve(installed: nil, isAddon: true,
                    hasBase: false),
            "待基础库")
    }

    func testPendingWinsOverInstalled() {
        XCTAssertEqual(
            resolve(installed: "2026.12.16.1",
                    pending: (false, 0.42)),
            "下载中 42%")
        XCTAssertEqual(
            resolve(installed: nil,
                    pending: (true, 0.0)),
            "已暂停 0%")
    }

    func testOverrideWinsOverPending() {
        XCTAssertEqual(
            resolve(installed: nil,
                    pending: (false, 1.0),
                    override: "导入中…"),
            "导入中…")
        XCTAssertEqual(
            resolve(installed: nil, override: ""),
            "未安装")
    }
}
