import XCTest
@testable import Shuangpin

final class PersonalLearningTests: XCTestCase {
    func testExtract_chineseRunWholeWord() {
        XCTAssertEqual(
            PersonalLearning.extract(from: "廖永忠"),
            ["廖永忠"])
        XCTAssertEqual(
            PersonalLearning.extract(
                from: "今天去廖永忠家，带上软词库"),
            ["今天去廖永忠家", "带上软词库"])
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

    func testExtract_longRunNgramsOncePerEvent() {
        let words = PersonalLearning.extract(
            from: "个人学习越用越顺手个人学习越用越顺手")
        XCTAssertTrue(words.contains("个人"))
        XCTAssertTrue(words.contains("学习"))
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
            "测试词甲").isEmpty)
        XCTAssertTrue(PersonalLearning.record(
            "测试词甲").isEmpty)
        XCTAssertEqual(PersonalLearning.record(
            "测试词甲"), ["测试词甲"])
        PersonalLearning.markPromoted(["测试词甲"])
        XCTAssertTrue(
            PersonalLearning.pendingPromotions()
                .isEmpty)
        PersonalLearning.clear()
    }

    func testRecord_personalWordsGaugeNotCumulative() {
        PersonalLearning.clear()
        Settings.personalLearning = true
        _ = PersonalLearning.record("测试词丙")
        _ = PersonalLearning.record("测试词丙")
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
