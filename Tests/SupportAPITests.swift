import Foundation
import XCTest
@testable import AmoreChatStandalone

final class SupportAPITests: XCTestCase {
    func testImagesOnlyResolveToOwnedSafePNGOrJPEGEndpoints() {
        for path in ["/api/v1/public/help-image/test-asset.png", "/api/v1/public/ad-image/test_2.jpg"] {
            let url = SupportClient.imageURL(path)
            XCTAssertEqual(url?.host, BackendConfig.baseURL.host)
            XCTAssertEqual(url?.path, path)
            XCTAssertEqual(url?.scheme, "https")
        }
        for path in ["https://tracker.example/image.png", "//tracker.example/image.png",
                     "/api/v1/public/help-image/../auth.png", "/api/v1/public/help-image/%2e%2e.png",
                     "/api/v1/public/help-image/a.svg", "/api/v1/public/help-image/a.png?q=1",
                     "/api/v1/public/help-image/a/b.png", "/api/v1/public/health.png",
                     "/api/v1/public/help-image/a.png#fragment"] {
            XCTAssertNil(SupportClient.imageURL(path), path)
        }
    }

    func testQQLinksRequireOfficialHTTPSHostWithoutUserInfo() {
        for link in ["https://qm.qq.com/a/fixture", "https://qun.qq.com/fixture"] {
            XCTAssertNotNil(SupportClient.qqURL(link))
        }
        for link in ["javascript:alert(1)", "http://qm.qq.com/a", "https://qq.com.evil.example/a",
                     "https://fakeqq.com/a", "https://user:pass@qq.com/a", "https://qq.com:444/a", ""] {
            XCTAssertNil(SupportClient.qqURL(link), link)
        }
    }

    func testFeedbackSubmissionSerializesOnlyExplicitFields() throws {
        let value = FeedbackSubmission(requestId: UUID(), content: "synthetic problem",
                                       contact: "optional contact", appVersion: "0.5.20 (27)")
        let data = try JSONEncoder().encode(value)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "content", "contact", "appVersion"])
        XCTAssertEqual(object["content"] as? String, "synthetic problem")
        for key in ["history", "messages", "apiKey", "token", "deviceId", "attachments"] { XCTAssertNil(object[key]) }
    }

    func testRemoteHelpAndReceiptDecodeWithoutExecutingMarkup() throws {
        let help = Data(#"{"version":2,"title":"Help","body":"<script>plain text only</script>","images":[],"qqGroup":"123456","qqLink":"","updatedAt":null}"#.utf8)
        let document = try JSONDecoder().decode(RemoteHelpDocument.self, from: help)
        XCTAssertEqual(document.body, "<script>plain text only</script>")
        XCTAssertEqual(document.qqGroup, "123456")
        let receipt = try JSONDecoder().decode(FeedbackReceipt.self,
             from: Data(#"{"id":12,"status":"open","createdAt":"2026-11-29T10:00:00Z"}"#.utf8))
        XCTAssertEqual(receipt.id, 12)
    }
}
