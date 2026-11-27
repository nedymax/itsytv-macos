import XCTest
@testable import Itsytv
import ItsytvCore

final class PairingMenuItemTests: XCTestCase {
    func testPairingMenuItemLocksInputAfterSubmittingThePIN() {
        let item = PairingMenuItem(manager: AppleTVManager())

        item.enterDigit(1)
        item.enterDigit(2)
        item.enterDigit(3)
        item.enterDigit(4)

        XCTAssertTrue(item.isSubmitted)
        item.backspace()
        item.enterDigit(9)
        XCTAssertTrue(item.isSubmitted)
    }
}
