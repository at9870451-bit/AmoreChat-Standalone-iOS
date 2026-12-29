import XCTest
@testable import AmoreChatStandalone

final class Fix39Tests: XCTestCase {
    // 锁定期自动返回判定：只有倒计时未到才回，没锁/已过期不打断。
    func testLockReturnGate() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(AppLockReturnGate.shouldReturn(
            unlockAt: now.addingTimeInterval(600), now: now))
        XCTAssertFalse(AppLockReturnGate.shouldReturn(
            unlockAt: now.addingTimeInterval(-1), now: now))
        XCTAssertFalse(AppLockReturnGate.shouldReturn(unlockAt: nil, now: now))
        XCTAssertFalse(AppLockReturnGate.shouldReturn(unlockAt: now, now: now))
    }
}
