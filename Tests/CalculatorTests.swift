import XCTest
@testable import Shuangpin

final class CalculatorTests: XCTestCase {
    func testCandidates_explicitOperator_resultTitles() {
        XCTAssertEqual(
            Calculator.candidates(expression: "123+456"),
            ["123+456=579", "579"])
        XCTAssertEqual(
            Calculator.candidates(expression: "3*7"),
            ["3*7=21", "21"])
        XCTAssertEqual(
            Calculator.candidates(expression: "100/4"),
            ["100/4=25", "25"])
        XCTAssertEqual(
            Calculator.candidates(expression: "(3+4)×2"),
            ["(3+4)×2=14", "14"])
    }

    func testCandidates_noOperatorOrIncomplete_none() {
        XCTAssertEqual(
            Calculator.candidates(expression: "123"), [])
        XCTAssertEqual(
            Calculator.candidates(expression: "123+"), [])
        XCTAssertEqual(
            Calculator.candidates(expression: "1/0"), [])
        XCTAssertEqual(
            Calculator.candidates(expression: "abc+1"), [])
    }

    func testFormat_integerAndFraction() {
        XCTAssertEqual(Calculator.format(25), "25")
        XCTAssertEqual(
            Calculator.candidates(expression: "1/3"),
            ["1/3=0.3333333333", "0.3333333333"])
        XCTAssertEqual(
            Calculator.candidates(expression: "10%3"),
            ["10%3=1", "1"])
    }

    func testCandidates_chainedTitle_keepsExpression() {
        // Continuing after a selected title keeps
        // the whole expression; only the segment
        // after the last "=" is evaluated.
        XCTAssertEqual(
            Calculator.candidates(
                expression: "1365+1365=2730+365"),
            ["1365+1365=2730+365=3095", "3095"])
        // Chaining again from the new title.
        XCTAssertEqual(
            Calculator.candidates(
                expression:
                    "1365+1365=2730+365=3095+5"),
            ["1365+1365=2730+365=3095+5=3100",
             "3100"])
        // Bare-result title continues as before.
        XCTAssertEqual(
            Calculator.candidates(
                expression: "579+21"),
            ["579+21=600", "600"])
        // No continuation yet: nothing to offer.
        XCTAssertEqual(
            Calculator.candidates(
                expression: "1365+1365=2730"), [])
        // Incomplete or malformed chain: nothing.
        XCTAssertEqual(
            Calculator.candidates(
                expression: "1365+1365=2730+"), [])
        XCTAssertEqual(
            Calculator.candidates(
                expression: "abc=2730+365"), [])
    }

    func testTrailingExpression_fieldNumberOperand() {
        XCTAssertEqual(
            Calculator.trailingExpression(in: "价格123"),
            "123")
        XCTAssertEqual(
            Calculator.trailingExpression(in: "共(3+4)"),
            "(3+4)")
        XCTAssertEqual(
            Calculator.trailingExpression(in: "hello"),
            nil)
        XCTAssertEqual(
            Calculator.trailingExpression(in: "价格"),
            nil)
    }
}
