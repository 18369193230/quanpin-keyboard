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

    func testResultPart_recalculationSeed() {
        XCTAssertEqual(
            Calculator.resultPart(of: "123+456=579"),
            "579")
        XCTAssertEqual(
            Calculator.resultPart(of: "579"), "579")
        // Result as next left operand.
        XCTAssertEqual(
            Calculator.candidates(
                expression: Calculator.resultPart(
                    of: "123+456=579") + "+21"),
            ["579+21=600", "600"])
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
