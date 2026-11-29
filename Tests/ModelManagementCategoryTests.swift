import XCTest
@testable import AmoreChatStandalone

/// Pure entry-point mappings only: no stores, credentials, network or media calls.
final class ModelManagementCategoryTests: XCTestCase {
    func testExactlyFourCategoriesWithUniqueStableRawValues() {
        let expected: [(ModelManagementCategory, String)] = [
            (.chat, "chat"),
            (.image, "image"),
            (.speech, "speech"),
            (.transcription, "transcription")
        ]
        let rawValues = ModelManagementCategory.allCases.map(\.rawValue)
        XCTAssertEqual(rawValues.count, 4)
        XCTAssertEqual(Set(rawValues).count, 4)
        XCTAssertEqual(Set(rawValues), Set(expected.map { $0.1 }))
        for (category, rawValue) in expected {
            XCTAssertEqual(category.rawValue, rawValue)
            XCTAssertEqual(ModelManagementCategory(rawValue: rawValue), category)
        }
        XCTAssertNil(ModelManagementCategory(rawValue: "unknown"))
    }

    func testTitlesAndSymbolsMatchEachCategory() {
        let expected: [(ModelManagementCategory, String, String)] = [
            (.chat, "聊天模型", "cpu"),
            (.image, "图片生成", "photo.badge.plus"),
            (.speech, "语音合成", "speaker.wave.2"),
            (.transcription, "语音识别", "waveform")
        ]
        for (category, title, symbol) in expected {
            XCTAssertEqual(category.title, title)
            XCTAssertEqual(category.symbol, symbol)
        }
    }

    func testOnlyChatHasNoMediaKind() {
        XCTAssertNil(ModelManagementCategory.chat.mediaKind)
        let nonMediaCategories = ModelManagementCategory.allCases
            .filter { $0.mediaKind == nil }
            .map(\.rawValue)
        XCTAssertEqual(nonMediaCategories, ["chat"])
    }

    func testMediaKindMappingsAndInitializer() {
        let expected: [(ModelManagementCategory, MediaKind)] = [
            (.image, .image),
            (.speech, .speech),
            (.transcription, .transcription)
        ]
        for (category, kind) in expected {
            XCTAssertEqual(category.mediaKind, kind)
            XCTAssertEqual(ModelManagementCategory(kind: kind), category)
        }
        XCTAssertEqual(
            Set(ModelManagementCategory.allCases.compactMap { $0.mediaKind?.rawValue }),
            Set(MediaKind.allCases.map(\.rawValue))
        )
    }

    func testEveryMediaKindHasExactlyOneCategoryAndRoundTrips() {
        for kind in MediaKind.allCases {
            let matches = ModelManagementCategory.allCases.filter { $0.mediaKind == kind }
            XCTAssertEqual(matches.count, 1, "Each media kind must have one category")
            XCTAssertEqual(matches.first, ModelManagementCategory(kind: kind))
            XCTAssertEqual(ModelManagementCategory(kind: kind).mediaKind, kind)
        }
    }
}
