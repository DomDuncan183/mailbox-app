import Foundation

/// Characteristic User Description values may be delivered as text or UTF-8 data.
enum EndpointDescriptorName {
    static func decode(_ raw: Any?) -> String? {
        let text: String?
        if let value = raw as? String { text = value }
        else if let data = raw as? Data { text = String(data: data, encoding: .utf8) }
        else { text = nil }
        guard let result = text?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)),
              !result.isEmpty else { return nil }
        return result
    }
}
