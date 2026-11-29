import XCTest
@testable import SmoothInputCore

final class InteractionTimingTests: XCTestCase {
    func testPressShownAtLeastMinimumDuration() {
        var press = PressFeedback()
        press.press(at: 10)
        let quick = press.release(at: 10.02)
        XCTAssertEqual(quick.delay, PressFeedback.minimumDuration - 0.02, accuracy: 1e-9)
        XCTAssertEqual(press.release(at: 11).delay, 0, "按超過最短時間：放開立即淡出")
        XCTAssertTrue(press.end(quick.generation))
        XCTAssertFalse(press.isShown)
    }

    func testRepressInvalidatesPendingRelease() {
        var press = PressFeedback()
        press.press(at: 0)
        let first = press.release(at: 0.01)
        press.press(at: 0.03)
        XCTAssertFalse(press.end(first.generation), "又按下了：舊的放開作廢")
        XCTAssertTrue(press.isShown)
        press.cancel()
        XCTAssertFalse(press.isShown)
        XCTAssertFalse(press.end(press.release(at: 1).generation - 1))
    }

    func testTwoStepConfirmation() {
        var confirm = TwoStepConfirmation(duration: 3)
        XCTAssertFalse(confirm.tap(at: 0))
        XCTAssertTrue(confirm.isPending)
        XCTAssertFalse(confirm.expire(at: 2.9))
        XCTAssertTrue(confirm.tap(at: 2.9), "期限內第二次點：執行")
        XCTAssertFalse(confirm.isPending)
        XCTAssertFalse(confirm.expire(at: 3), "已確認：到期不必還原")

        XCTAssertFalse(confirm.tap(at: 10))
        XCTAssertTrue(confirm.expire(at: 13))
        XCTAssertFalse(confirm.tap(at: 13.5), "逾時後再點：重新進入確認")
    }
}
