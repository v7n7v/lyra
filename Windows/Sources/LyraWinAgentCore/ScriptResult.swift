import Foundation

/// Turns what WebView2's `ExecuteScript` returns into the values WKWebView's `evaluateJavaScript` gave the Mac
/// helper. WebView2 always returns JSON text: an object comes back as `{"a":1}`, a string as `"text"` (quotes
/// included), `undefined` / `null` as `null`. A script that ends in `JSON.stringify(...)` therefore arrives
/// double-encoded (`"{\"a\":1}"`); decoding once gives the inner JSON string, which is exactly what the Mac
/// received, and `dictionary(_:)` accepts both forms (the Mac's `parseMetadata` / self-test parsing does too).
public enum ScriptResult {
    /// Decodes the JSON text `ExecuteScript` returned: a dictionary, array, String, number or Bool; nil for
    /// `null`, `undefined`, a failed script or text that is not JSON.
    public static func decode(_ json: String?) -> Any? {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8) else { return nil }
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return value is NSNull ? nil : value
    }

    /// The object in `value`: a decoded object, or a String that itself holds a JSON object (double-encoded).
    public static func dictionary(_ value: Any?) -> [String: Any]? {
        if let object = value as? [String: Any] { return object }
        if let text = value as? String, let data = text.data(using: .utf8) {
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        return nil
    }

    public static func double(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    public static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }
}
