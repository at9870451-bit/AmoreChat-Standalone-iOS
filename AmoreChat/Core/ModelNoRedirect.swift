import Foundation

/// Never forward bearer credentials or the origin-only CDN cookies to a Location URL.
final class ModelNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = ModelNoRedirect()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
