import Foundation
import XCTest
@testable import AmoreChatStandalone

final class SidebarDragStateTests: XCTestCase {
    func testEdgeDragTracksClampsAndCanReverseBeforeRelease() {
        var drag = SidebarDragState()
        XCTAssertEqual(drag.progress(isOpen: false, width: 320), 0)
        XCTAssertTrue(drag.update(start: CGPoint(x: 12, y: 200), translation: CGSize(width: 80, height: 3),
                                  isOpen: false, enabled: true, openingRegionHeight: 600))
        XCTAssertEqual(drag.progress(isOpen: false, width: 320), 0.25, accuracy: 0.001)
        XCTAssertFalse(drag.update(start: CGPoint(x: 12, y: 200), translation: CGSize(width: 400, height: 3),
                                   isOpen: false, enabled: true, openingRegionHeight: 600))
        XCTAssertEqual(drag.progress(isOpen: false, width: 320), 1)
        _ = drag.update(start: CGPoint(x: 12, y: 200), translation: CGSize(width: 30, height: 3),
                        isOpen: false, enabled: true, openingRegionHeight: 600)
        XCTAssertEqual(drag.progress(isOpen: false, width: 320), 0.09375, accuracy: 0.001)
        XCTAssertFalse(drag.destination(isOpen: false, width: 320, predictedTranslation: 30))
        drag.reset()
        XCTAssertFalse(drag.isActive)
        XCTAssertEqual(drag.progress(isOpen: false, width: 320), 0)
    }

    func testVerticalAndNonEdgeTouchesNeverBecomeSidebarPansLaterInSameTouch() {
        let starts = [CGPoint(x: 10, y: 220), CGPoint(x: 100, y: 220), CGPoint(x: 10, y: 720)]
        let initial = [CGSize(width: 2, height: 30), CGSize(width: 40, height: 1), CGSize(width: 40, height: 1)]
        for (start, translation) in zip(starts, initial) {
            var drag = SidebarDragState()
            XCTAssertFalse(drag.update(start: start, translation: translation, isOpen: false,
                                       enabled: true, openingRegionHeight: 600))
            XCTAssertFalse(drag.update(start: CGPoint(x: 10, y: 200), translation: CGSize(width: 250, height: 0),
                                       isOpen: false, enabled: true, openingRegionHeight: 600))
            XCTAssertFalse(drag.isActive)
            XCTAssertEqual(drag.progress(isOpen: false, width: 320), 0)
        }
    }

    func testOpenDrawerClosesByLeftPanAndShortPanReturnsToOpenState() {
        var drag = SidebarDragState()
        XCTAssertTrue(drag.update(start: CGPoint(x: 180, y: 220), translation: CGSize(width: -40, height: 1),
                                  isOpen: true, enabled: true, openingRegionHeight: 600))
        XCTAssertEqual(drag.progress(isOpen: true, width: 320), 0.875, accuracy: 0.001)
        XCTAssertTrue(drag.destination(isOpen: true, width: 320, predictedTranslation: -60))
        _ = drag.update(start: CGPoint(x: 180, y: 220), translation: CGSize(width: -210, height: 0),
                        isOpen: true, enabled: true, openingRegionHeight: 600)
        XCTAssertFalse(drag.destination(isOpen: true, width: 320, predictedTranslation: -250))
        drag.reset()
        XCTAssertEqual(drag.progress(isOpen: true, width: 320), 1)
    }

    func testPredictionIsBoundedAndDisabledModalDoesNotMovePanels() {
        var drag = SidebarDragState()
        XCTAssertTrue(drag.update(start: CGPoint(x: 8, y: 200), translation: CGSize(width: 14, height: 1),
                                  isOpen: false, enabled: true, openingRegionHeight: 600))
        XCTAssertFalse(drag.destination(isOpen: false, width: 320, predictedTranslation: 10_000))
        _ = drag.update(start: CGPoint(x: 8, y: 200), translation: CGSize(width: 160, height: 0),
                        isOpen: false, enabled: false, openingRegionHeight: 600)
        XCTAssertFalse(drag.isActive)
        XCTAssertFalse(drag.destination(isOpen: false, width: 320, predictedTranslation: 400))
        drag.reset()
        XCTAssertFalse(drag.update(start: CGPoint(x: 8, y: 200), translation: CGSize(width: -40, height: 0),
                                   isOpen: false, enabled: true, openingRegionHeight: 600))
    }

    func testInvalidGeometryCannotProduceNonfiniteOffsets() {
        var drag = SidebarDragState()
        XCTAssertFalse(drag.update(start: CGPoint(x: 0, y: 20), translation: CGSize(width: CGFloat.nan, height: 0),
                                   isOpen: false, enabled: true, openingRegionHeight: 600))
        XCTAssertTrue(drag.progress(isOpen: true, width: CGFloat.nan).isFinite)
        XCTAssertEqual(drag.progress(isOpen: true, width: 0), 1)
        XCTAssertEqual(drag.progress(isOpen: false, width: -1), 0)
        drag.reset()
        XCTAssertTrue(drag.update(start: CGPoint(x: 0, y: 20), translation: CGSize(width: 200, height: 0),
                                  isOpen: false, enabled: true, openingRegionHeight: 600))
        XCTAssertTrue(drag.destination(isOpen: false, width: 320, predictedTranslation: .nan))
    }
}
