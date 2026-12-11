import UIKit
import XCTest
@testable import AmoreChatStandalone

@MainActor
private final class BackgroundTaskFixture {
    var next = UIBackgroundTaskIdentifier(rawValue: 7)
    var callbacks: [@MainActor () -> Void] = []
    var ended: [UIBackgroundTaskIdentifier] = []
    var expiresDuringBegin = false
    var onEnd: (@MainActor () -> Void)?

    func makeActivity() -> ChatBackgroundActivity {
        ChatBackgroundActivity(beginTask: { [self] expiration in
            callbacks.append(expiration)
            if expiresDuringBegin { expiration(); expiration() }
            return next
        }, endTask: { [self] identifier in
            ended.append(identifier)
            onEnd?()
        })
    }
}

final class ChatBackgroundActivityTests: XCTestCase {
    @MainActor func testBeginAndEndAreIdempotent() {
        let f = BackgroundTaskFixture()
        let sut = f.makeActivity()
        XCTAssertFalse(sut.isActive)
        sut.end()
        sut.begin { XCTFail("Unexpected expiration") }
        sut.begin { XCTFail("Duplicate begin replaced callback") }
        XCTAssertTrue(sut.isActive)
        XCTAssertEqual(f.callbacks.count, 1)
        sut.end(); sut.end()
        XCTAssertFalse(sut.isActive)
        XCTAssertEqual(f.ended, [f.next])
        f.callbacks[0]()
        XCTAssertEqual(f.ended.count, 1)
    }

    @MainActor func testInvalidIdentifierNeverActivatesOrEnds() {
        let f = BackgroundTaskFixture()
        f.next = .invalid
        f.expiresDuringBegin = true
        let sut = f.makeActivity()
        sut.begin { XCTFail("Invalid lease expired") }
        XCTAssertFalse(sut.isActive)
        f.callbacks[0](); sut.end()
        XCTAssertTrue(f.ended.isEmpty)
        f.next = UIBackgroundTaskIdentifier(rawValue: 9)
        f.expiresDuringBegin = false
        sut.begin {}
        XCTAssertTrue(sut.isActive)
        sut.end()
        XCTAssertEqual(f.ended, [f.next])
    }

    @MainActor func testExpirationFiresOnceAndEndsImmediatelyAfterCallback() {
        let f = BackgroundTaskFixture(), sut = f.makeActivity()
        var calls = 0
        sut.begin {
            calls += 1
            XCTAssertTrue(sut.isActive)
            XCTAssertTrue(f.ended.isEmpty)
            f.callbacks[0]() // Reentrant expiration must also be ignored.
        }
        sut.begin { XCTFail("Duplicate begin replaced expiration") }
        f.callbacks[0](); f.callbacks[0](); sut.end()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(sut.isActive)
        XCTAssertEqual(f.ended, [f.next])
    }

    @MainActor func testOldExpirationCannotEndNewLeaseEvenWhenIdentifierIsReused() {
        let f = BackgroundTaskFixture(), sut = f.makeActivity()
        sut.begin { XCTFail("Old callback fired") }
        sut.end()
        var calls = 0
        sut.begin { calls += 1 }
        f.callbacks[0]()
        XCTAssertTrue(sut.isActive)
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(f.ended.count, 1)
        f.callbacks[1](); f.callbacks[1]()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(sut.isActive)
        XCTAssertEqual(f.ended, [f.next, f.next])
    }

    @MainActor func testCallbackCanEndAndRestartWithoutDeferredCleanupEndingNewLease() {
        let f = BackgroundTaskFixture(), sut = f.makeActivity()
        let oldID = f.next
        sut.begin {
            sut.end()
            f.next = UIBackgroundTaskIdentifier(rawValue: 42)
            sut.begin {}
        }
        f.callbacks[0](); f.callbacks[0]()
        XCTAssertTrue(sut.isActive)
        XCTAssertEqual(f.ended, [oldID])
        sut.end()
        XCTAssertEqual(f.ended, [oldID, f.next])
    }

    @MainActor func testSynchronousExpirationWaitsForReturnedIdentifier() {
        let f = BackgroundTaskFixture()
        f.expiresDuringBegin = true
        let sut = f.makeActivity()
        var calls = 0
        sut.begin { calls += 1 }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(sut.isActive)
        XCTAssertEqual(f.ended, [f.next])
    }

    @MainActor func testEndSeamMayReenterWithoutClearingNewLease() {
        let f = BackgroundTaskFixture(), sut = f.makeActivity()
        let oldID = f.next
        sut.begin {}
        f.onEnd = {
            f.onEnd = nil
            f.next = UIBackgroundTaskIdentifier(rawValue: 99)
            sut.begin {}
        }
        sut.end()
        XCTAssertTrue(sut.isActive)
        XCTAssertEqual(f.ended, [oldID])
        sut.end()
        XCTAssertEqual(f.ended, [oldID, f.next])
    }
}
