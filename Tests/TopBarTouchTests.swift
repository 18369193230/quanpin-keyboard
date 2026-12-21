import XCTest
@testable import Shuangpin

/// Transparent button frames pass touches to the host app in a
/// keyboard extension; only taps landing on drawn glyph pixels
/// register (device 2026-12-21: association clear x "sometimes"
/// dead -- it worked only when the tap hit the 12pt glyph).
/// Every glyph-only top-bar button must carry the 1% fill that
/// expandTouchOverlay/collapse already use.
final class TopBarTouchTests: XCTestCase {
    private func alpha(of view: UIView) -> CGFloat {
        var alpha: CGFloat = 0
        view.backgroundColor?.getWhite(nil, alpha: &alpha)
        return alpha
    }

    func testClearAssocButton_hasTouchFill() {
        let vc = KeyboardViewController()
        vc.loadViewIfNeeded()
        vc.setupTopBar()
        XCTAssertGreaterThan(alpha(of: vc.clearAssocButton), 0)
    }

    func testNumberPunctuationButtons_haveTouchFill() {
        let vc = KeyboardViewController()
        vc.loadViewIfNeeded()
        vc.setupTopBar()
        let buttons = vc.numberPunctuationStack.arrangedSubviews
        XCTAssertFalse(buttons.isEmpty)
        for button in buttons {
            XCTAssertGreaterThan(alpha(of: button), 0)
        }
    }
}
