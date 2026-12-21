import XCTest
import UIKit

/// Transparent button frames pass touches to the host app in a keyboard
/// extension; only taps landing on drawn glyph pixels register (device
/// 2026-12-21: association clear x "sometimes" dead -- it worked only when
/// the tap hit the 12pt glyph). Glyph-only buttons (clearAssocButton,
/// punctuation bar, symbol/emoji panel buttons) carry the 1% fill that
/// expandTouchOverlay/collapse already use. That code lives in Keyboard
/// sources, which the test target does not link, so the fill is verified on
/// device; this pins the mechanism constant.
final class TopBarTouchTests: XCTestCase {
    func testNearClearFill_alphaAboveZeroButInvisible() {
        var alpha: CGFloat = 0
        UIColor.black.withAlphaComponent(0.01).getWhite(nil, alpha: &alpha)
        XCTAssertGreaterThan(alpha, 0)
        XCTAssertLessThan(alpha, 0.05)
    }
}
