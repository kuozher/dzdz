import XCTest
@testable import SmoothInputCore

final class AutomaticShiftTests: XCTestCase {
    func testTurnsOnAtSentenceStartAndOffAfterward() {
        var shift = AutomaticShift()
        XCTAssertEqual(shift.update(allowed: true, isShiftActive: false) { true }, true)
        XCTAssertTrue(shift.isAutomatic)
        XCTAssertNil(shift.update(allowed: true, isShiftActive: true) { true }, "已開著不重複設定")
        XCTAssertEqual(shift.update(allowed: true, isShiftActive: true) { false }, false, "打了字離開句首：收回自己開的 Shift")
        XCTAssertFalse(shift.isAutomatic)
    }

    func testUserShiftIsNotTouched() {
        var shift = AutomaticShift()
        shift.forget()   // 使用者自己按 Shift
        XCTAssertNil(shift.update(allowed: true, isShiftActive: true) { false }, "不是自動開的就不收回")
        XCTAssertNil(shift.update(allowed: false, isShiftActive: true) { XCTFail("不允許時不讀前文"); return true })
    }

    func testDisallowedTurnsOffOnlyAutomaticShift() {
        var shift = AutomaticShift()
        _ = shift.update(allowed: true, isShiftActive: false) { true }
        XCTAssertEqual(shift.update(allowed: false, isShiftActive: true) { true }, false, "切到中文頁或開始組字：收回自動 Shift")
        XCTAssertNil(shift.update(allowed: false, isShiftActive: false) { true })
    }

    func testShiftTurnedOffElsewhereForgetsAutomatic() {
        var shift = AutomaticShift()
        _ = shift.update(allowed: true, isShiftActive: false) { true }
        // 打了一個大寫字母後控制器自動放開 Shift，仍在句首（例如刪回句首）時再開一次
        XCTAssertEqual(shift.update(allowed: true, isShiftActive: false) { true }, true)
        XCTAssertEqual(shift.update(allowed: true, isShiftActive: false) { false }, false, "離開句首一律收回（Shift 已放開也再設一次）")
        XCTAssertFalse(shift.isAutomatic)
    }
}
