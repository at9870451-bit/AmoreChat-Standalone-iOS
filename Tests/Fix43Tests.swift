import XCTest
@testable import AmoreChatStandalone

final class Fix43Tests: XCTestCase {
    // 屏幕时间上盾判定：只有 AI 已决定锁、未到期、已授权才上盾；
    // 只打开权利开关（presented=false）绝不上盾。
    func testShouldShield() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let future = now.addingTimeInterval(600)
        XCTAssertTrue(ScreenTimeLockShared.shouldShield(
            presented: true, unlockAt: future, authorized: true, now: now))
        XCTAssertFalse(ScreenTimeLockShared.shouldShield(
            presented: false, unlockAt: future, authorized: true, now: now))
        XCTAssertFalse(ScreenTimeLockShared.shouldShield(
            presented: true, unlockAt: future, authorized: false, now: now))
        XCTAssertFalse(ScreenTimeLockShared.shouldShield(
            presented: true, unlockAt: now.addingTimeInterval(-1),
            authorized: true, now: now))
        XCTAssertFalse(ScreenTimeLockShared.shouldShield(
            presented: true, unlockAt: nil, authorized: true, now: now))
    }

    // 锁屏文案：标题带人设名，正文用 AI 真写文案；没生成时用通用文案不编造。
    func testShieldCopy() {
        let unlockAt = Date().addingTimeInterval(600)
        let copy = ScreenTimeLockShared.Copy(
            personaName: "顾烬川", title: "会长大人的惩罚",
            body: "老实待着，反省十分钟。", unlockAt: unlockAt)
        XCTAssertEqual(copy.shieldTitle, "顾烬川 已锁定 iOS 应用")
        XCTAssertEqual(copy.shieldSubtitle, "会长大人的惩罚\n老实待着，反省十分钟。")
        XCTAssertFalse(copy.isExpired)

        let pending = ScreenTimeLockShared.Copy(
            personaName: "顾烬川", title: nil, body: nil, unlockAt: unlockAt)
        XCTAssertTrue(pending.shieldSubtitle.contains("回到 AmoreChat"))
    }
}
