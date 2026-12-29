import XCTest
@testable import Shuangpin

final class PersonalLearningTests: XCTestCase {
    func testExtract_committedCountsWhole() {
        XCTAssertEqual(
            PersonalLearning.extract(
                from: "廖永忠", committed: true),
            ["廖永忠"])
        XCTAssertEqual(
            PersonalLearning.extract(
                from: "三载相赴", committed: true),
            ["三载相赴"])
    }

    func testExtract_clipboardSegmentedNoFragments() {
        // Screenshot regression: n-gram fragments
        // 上角进活 / 主界 must never be extracted
        // from pasted instructions.
        let words = PersonalLearning.extract(
            from: "点右上角进活动页面，主界面下拉")
        XCTAssertFalse(words.contains("上角进活"))
        XCTAssertFalse(words.contains("上角进"))
        XCTAssertFalse(words.contains("主界"))
        XCTAssertFalse(words.contains("进活动页"))
        XCTAssertTrue(words.contains("活动")
            || words.contains("页面"))
        XCTAssertEqual(words.count, Set(words).count)
    }

    func testExtract_stopwordsSkipped() {
        let words = PersonalLearning.extract(
            from: "因为这个可以")
        XCTAssertFalse(words.contains("因为"))
        XCTAssertFalse(words.contains("这个"))
        XCTAssertFalse(words.contains("可以"))
    }

    func testExtract_sensitiveLinesDropped() {
        XCTAssertTrue(PersonalLearning.extract(
            from: "验证码是123456").isEmpty)
        XCTAssertTrue(PersonalLearning.extract(
            from: "密码：廖永忠").isEmpty)
        XCTAssertTrue(PersonalLearning.extract(
            from: "看 https://example.com 廖永忠")
            .isEmpty)
        XCTAssertTrue(PersonalLearning.extract(
            from: "电话13800138000找廖永忠").isEmpty)
        XCTAssertTrue(PersonalLearning.extract(
            from: "邮箱a@b.com廖永忠").isEmpty)
    }

    func testExtract_longRunSegmentedOncePerEvent() {
        let words = PersonalLearning.extract(
            from: "个人学习越用越顺手个人学习越用越顺手")
        XCTAssertTrue(words.contains("个人")
            || words.contains("学习"))
        XCTAssertFalse(words.contains("人学习越"))
        XCTAssertEqual(words.count, Set(words).count)
    }

    func testExtract_singleCharAndDigitsSkipped() {
        XCTAssertTrue(
            PersonalLearning.extract(from: "好").isEmpty)
        XCTAssertTrue(
            PersonalLearning.extract(from: "123").isEmpty)
    }

    func testSyllables_readingPerChar() {
        XCTAssertEqual(
            PersonalLearning.syllables(for: "廖永忠"),
            ["liao", "yong", "zhong"])
        XCTAssertEqual(
            PersonalLearning.syllables(for: "母子"),
            ["mu", "zi"])
    }

    func testRecord_thresholdThreePromotes() {
        PersonalLearning.clear()
        Settings.personalLearning = true
        XCTAssertTrue(PersonalLearning.record(
            "测试词甲", committed: true).isEmpty)
        XCTAssertTrue(PersonalLearning.record(
            "测试词甲", committed: true).isEmpty)
        XCTAssertEqual(PersonalLearning.record(
            "测试词甲", committed: true), ["测试词甲"])
        PersonalLearning.markPromoted(["测试词甲"])
        XCTAssertTrue(
            PersonalLearning.pendingPromotions()
                .isEmpty)
        PersonalLearning.clear()
    }

    func testRecord_personalWordsGaugeNotCumulative() {
        PersonalLearning.clear()
        Settings.personalLearning = true
        _ = PersonalLearning.record(
            "测试词丙", committed: true)
        _ = PersonalLearning.record(
            "测试词丙", committed: true)
        XCTAssertEqual(
            PerfLog.counters["personalWords"], 1)
        PersonalLearning.clear()
    }

    func testRecord_switchOffRecordsNothing() {
        PersonalLearning.clear()
        Settings.personalLearning = false
        XCTAssertTrue(PersonalLearning.record(
            "测试词乙").isEmpty)
        XCTAssertTrue(
            PersonalLearning.entries().isEmpty)
        Settings.personalLearning = true
        PersonalLearning.clear()
    }
}
