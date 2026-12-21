import XCTest
@testable import Shuangpin

/// Cat arm stack order per facing (user 2026-12-17:
/// back-facing arms must be inside the cat -- behind
/// the body, occluded -- not drawn over it; and the
/// rest paws below the body silhouette must not show
/// at all once turned, so back-facing arms are also
/// clipped at the body-bottom line).
final class CatPawTests: XCTestCase {
    private func stackIndices(
        _ cat: CatPawView
    ) -> (arm: Int, body: Int, head: Int)? {
        guard let sublayers = cat.layer.sublayers,
              let arm = sublayers.firstIndex(
                  of: cat.armContainer),
              let body = sublayers.firstIndex(
                  of: cat.bodyClipView.layer),
              let head = sublayers.firstIndex(
                  of: cat.headClipView.layer)
        else { return nil }
        return (arm, body, head)
    }

    func testCatPaw_frontFacing_armsBetweenBodyAndHead() {
        let cat = CatPawView(
            frame: CGRect(x: 0, y: 0, width: 390,
                          height: 260))
        cat.start(style: .orange)
        defer { cat.stop() }
        let order = stackIndices(cat)
        XCTAssertNotNil(order)
        guard let order else { return }
        XCTAssertLessThan(order.body, order.arm)
        XCTAssertLessThan(order.arm, order.head)
        // Front-facing: no arm clip, rest/pat paws
        // below the body line stay visible.
        XCTAssertNil(cat.armContainer.mask)
    }

    func testCatPaw_backFacing_armsBehindBody() {
        let cat = CatPawView(
            frame: CGRect(x: 0, y: 0, width: 390,
                          height: 260))
        cat.start(style: .orange)
        defer { cat.stop() }
        // Top-row press turns the cat around; the
        // artwork swap lands at the squash midpoint
        // (~0.08s), restacking the arms behind the
        // body.
        cat.pat(keyFrame: CGRect(x: 180, y: 60,
                                 width: 36, height: 44))
        let turned = expectation(
            description: "turn swap landed")
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.25) {
            turned.fulfill()
        }
        wait(for: [turned], timeout: 2)
        let order = stackIndices(cat)
        XCTAssertNotNil(order)
        guard let order else { return }
        XCTAssertLessThan(order.arm, order.body)
        XCTAssertLessThan(order.body, order.head)
        // Back-facing: arms clipped at the
        // body-bottom line (secondRowTop =
        // 68 + (260-94)/4 = 109.5 at this height),
        // so rest paws hanging onto G are hidden.
        XCTAssertTrue(
            cat.armContainer.mask
                === cat.armBackClipLayer)
        XCTAssertEqual(
            cat.armBackClipLayer.frame.height,
            109.5, accuracy: 0.01)
        XCTAssertEqual(
            cat.armBackClipLayer.frame.width,
            390, accuracy: 0.01)
    }

    // Sign mode (user 2026-12-21): board shows the
    // pressed key's face title; titleless keys show
    // 喵, never a blank board; long titles cap at 3.
    func testCatPaw_signText_titleCases() {
        XCTAssertEqual(
            CatPawView.signText(for: "Q"), "Q")
        XCTAssertEqual(
            CatPawView.signText(for: "⌫"), "⌫")
        XCTAssertEqual(
            CatPawView.signText(for: nil), "喵")
        XCTAssertEqual(
            CatPawView.signText(for: "  "), "喵")
        XCTAssertEqual(
            CatPawView.signText(for: "空格键面"), "空格键")
    }

    func testCatPaw_signMode_boardShowsTitleAndStopCleans() {
        let cat = CatPawView(
            frame: CGRect(x: 0, y: 0, width: 390,
                          height: 260))
        cat.start(style: .orange, mode: .sign)
        cat.pat(keyFrame: CGRect(x: 40, y: 160,
                                 width: 36, height: 44),
                title: "a")
        XCTAssertEqual(cat.mode, .sign)
        XCTAssertEqual(
            cat.signTextLayer.string as? String, "a")
        // Board topmost in the view layer, arms in
        // FRONT of the head (user 2026-12-21: raised
        // arms must cross in front of the face, not
        // hide behind the body), no back clip mask.
        XCTAssertTrue(
            cat.signLayer.superlayer === cat.layer)
        let order = stackIndices(cat)
        XCTAssertNotNil(order)
        if let order {
            XCTAssertLessThan(order.body, order.head)
            XCTAssertLessThan(order.head, order.arm)
            let sign = cat.layer.sublayers?
                .firstIndex(of: cat.signLayer)
            XCTAssertNotNil(sign)
            if let sign {
                XCTAssertLessThan(order.arm, sign)
            }
        }
        XCTAssertNil(cat.armContainer.mask)
        // Gaze goes UP at the board, not toward the
        // pressed key (the key above is far left,
        // which pat mode would look left/down at).
        XCTAssertEqual(cat.gazeOffset.x, 0,
                       accuracy: 0.01)
        XCTAssertLessThan(cat.gazeOffset.y, 0)
        // Both arms raise together (two-paw overhead
        // board, user 2026-12-21); board a size or
        // two down from 68x42, still wider than the
        // 48pt cat.
        for arm in cat.armContainers {
            XCTAssertNotNil(
                arm.animation(forKey: "patSwing"))
        }
        XCTAssertEqual(
            cat.signLayer.bounds.width, 54,
            accuracy: 0.01)
        XCTAssertEqual(
            cat.signLayer.bounds.height, 34,
            accuracy: 0.01)
        // Rapid press swaps the letter in place.
        cat.pat(keyFrame: CGRect(x: 320, y: 160,
                                 width: 36, height: 44),
                title: "P")
        XCTAssertEqual(
            cat.signTextLayer.string as? String, "P")
        // Switching back to pat restores the front
        // stack (arms between body and head) and
        // hides the board.
        cat.start(style: .orange, mode: .pat)
        let patOrder = stackIndices(cat)
        XCTAssertNotNil(patOrder)
        if let patOrder {
            XCTAssertLessThan(patOrder.body, patOrder.arm)
            XCTAssertLessThan(patOrder.arm, patOrder.head)
        }
        XCTAssertEqual(cat.signLayer.opacity, 0)
        cat.stop()
        XCTAssertNil(cat.signLayer.superlayer)
        XCTAssertNil(cat.signTextLayer.string)
        XCTAssertEqual(cat.signLayer.opacity, 0)
    }

    func testCatPaw_patMode_boardStaysHidden() {
        let cat = CatPawView(
            frame: CGRect(x: 0, y: 0, width: 390,
                          height: 260))
        cat.start(style: .orange)
        defer { cat.stop() }
        XCTAssertEqual(cat.mode, .pat)
        cat.pat(keyFrame: CGRect(x: 40, y: 160,
                                 width: 36, height: 44),
                title: "a")
        XCTAssertNil(cat.signTextLayer.string)
        XCTAssertEqual(cat.signLayer.opacity, 0)
        XCTAssertNil(
            cat.signLayer.animation(forKey: "signPos"))
    }
}
