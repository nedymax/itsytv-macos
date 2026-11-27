import XCTest
import ItsytvCore
@testable import Itsytv

final class DPadHitRegionTests: XCTestCase {
    private let size = CGSize(width: 150, height: 150)

    private func button(_ x: CGFloat, _ y: CGFloat) -> CompanionButton? {
        DPadHitRegion.button(at: CGPoint(x: x, y: y), in: size, selectRatio: 0.56)
    }

    func testCentreIsSelect() {
        XCTAssertEqual(button(75, 75), .select)
        XCTAssertEqual(button(75 + 41, 75), .select)
    }

    func testRingIsSplitIntoWedges() {
        XCTAssertEqual(button(75, 5), .up)
        XCTAssertEqual(button(75, 145), .down)
        XCTAssertEqual(button(5, 75), .left)
        XCTAssertEqual(button(145, 75), .right)
        // Off-axis points on the ring still resolve, not just the dots.
        XCTAssertEqual(button(40, 20), .up)
        XCTAssertEqual(button(130, 100), .right)
    }

    func testCornersOutsideTheCircleAreIgnored() {
        XCTAssertNil(button(2, 2))
        XCTAssertNil(button(148, 148))
    }
}
