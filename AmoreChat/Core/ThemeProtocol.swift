extension ThemeProtocol {
    /// Replaces public HTTPS raster fields with app-owned UUID assets before
    /// persisting a downloaded theme, so the selected theme renders offline.
    static func materializeImages(_ document: ThemeJSONValue,
                                  store: ThemeLocalStore) async throws -> ThemeJSONValue {
        var output = document
        for (path, url) in remoteImageFields(in: document) {
            let reference = try await store.downloadImage(url)
            output = replacing(output, at: path[...], with: .string(reference))
        }
        return output
    }

    private static func replacing(_ value: ThemeJSONValue, at path: ArraySlice<String>,
                                  with replacement: ThemeJSONValue) -> ThemeJSONValue {
        guard let key = path.first else { return replacement }
        if let object = value.dictionary {
            var updated = object
            if let old = object[key] {
                updated[key] = replacing(old, at: path.dropFirst(), with: replacement)
            }
            return .object(updated)
        }
        if case let .array(values) = value, let index = Int(key), values.indices.contains(index) {
            var updated = values
            updated[index] = replacing(updated[index], at: path.dropFirst(), with: replacement)
            return .array(updated)
        }
        return value
    }
}
