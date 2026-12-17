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
}
