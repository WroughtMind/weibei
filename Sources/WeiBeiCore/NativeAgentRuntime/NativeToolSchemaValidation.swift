import Foundation

enum NativeToolSchemaValidation {
    static func validate(arguments: [String: Any], schema: NativeJSONSchema) throws { try validateValue(arguments, schema: schema.object, path: "") }

    private static func validateValue(_ value: Any, schema: [String: Any], path: String) throws {
        let loc = path.isEmpty ? "参数" : "参数 \(path)"
        if let allowed = schema["enum"] as? [Any], !allowed.contains(where: { jsonEqual($0, value) }) { throw NativeLLMFailure(code: "invalid_arguments", message: "\(loc) 不在允许的枚举值里") }
        let types = (schema["type"] as? String).map { [$0] } ?? (schema["type"] as? [String] ?? [])
        if !types.isEmpty {
            let actual = jsonTypeName(of: value)
            guard types.contains(actual) || (types.contains("number") && actual == "integer") else { throw NativeLLMFailure(code: "invalid_arguments", message: "\(loc) 必须是 \(types.joined(separator: " 或 "))") }
        }
        if let obj = jsonObject(value) {
            for key in schema["required"] as? [String] ?? [] where obj[key] == nil { throw NativeLLMFailure(code: "invalid_arguments", message: "缺少参数 \(path.isEmpty ? key : "\(path).\(key)")") }
            if let props = jsonObject(schema["properties"]) {
                for (key, child) in obj { if let prop = jsonObject(props[key]) { try validateValue(child, schema: prop, path: path.isEmpty ? key : "\(path).\(key)") } }
            }
        }
        if let arr = value as? [Any], let items = jsonObject(schema["items"]) {
            for (i, el) in arr.enumerated() { try validateValue(el, schema: items, path: path.isEmpty ? "[\(i)]" : "\(path)[\(i)]") }
        }
    }

    private static func jsonObject(_ raw: Any?) -> [String: Any]? { (raw as? [String: Any]) ?? (raw as? NSDictionary as? [String: Any]) }

    private static func jsonTypeName(of value: Any) -> String {
        if value is NSNull { return "null" }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "boolean" }
            let d = n.doubleValue
            return (d == d.rounded() && d >= Double(Int.min) && d <= Double(Int.max)) ? "integer" : "number"
        }
        if value is Bool { return "boolean" }
        if value is String { return "string" }
        if value is [Any] { return "array" }
        if value is Int || value is UInt64 || value is Int64 { return "integer" }
        if value is Double || value is Float { return "number" }
        return "object"
    }

    private static func jsonEqual(_ a: Any, _ b: Any) -> Bool {
        if let l = a as? String, let r = b as? String { return l == r }
        if let l = a as? NSNumber, let r = b as? NSNumber { return l == r }
        if let l = a as? Bool, let r = b as? Bool { return l == r }
        return false
    }
}
