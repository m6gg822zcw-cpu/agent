import Foundation
import JavaScriptCore

public enum PresetAssembler {
    public enum AssemblyError: LocalizedError {
        case invalidUTF8(String)
        case missingEngine
        case contextUnavailable
        case missingEntryPoint
        case javaScript(String)
        case invalidResult

        public var errorDescription: String? {
            switch self {
            case .invalidUTF8(let field): return "\(field) 不是有效的 UTF-8 数据。"
            case .missingEngine: return "资源包中缺少 Engine.js。"
            case .contextUnavailable: return "无法创建 JavaScriptCore 上下文。"
            case .missingEntryPoint: return "组装引擎缺少请求的入口函数。"
            case .javaScript(let message): return message
            case .invalidResult: return "组装引擎未返回 JSON 对象字符串。"
            }
        }
    }

    /// Runs synchronously in an isolated context. Call off the main actor for large presets.
    public static func compile(preset: Data, input: Data) throws -> Data {
        guard let presetText = String(data: preset, encoding: .utf8) else {
            throw AssemblyError.invalidUTF8("preset")
        }
        guard let inputText = String(data: input, encoding: .utf8) else {
            throw AssemblyError.invalidUTF8("input")
        }
        let text = try invoke("wjCompileJSON", with: [presetText, inputText])
        let data = Data(text.utf8)
        guard try JSONSerialization.jsonObject(with: data) is [String: Any] else {
            throw AssemblyError.invalidResult
        }
        return data
    }

    /// Provide the local policy returned by compile and host-verified action facts.
    /// Returns a plan only. The host owns the actual tool and its authorization.
    public static func plan(policy: Data, facts: Data) throws -> String {
        guard let policyText = String(data: policy, encoding: .utf8) else {
            throw AssemblyError.invalidUTF8("policy")
        }
        guard let factsText = String(data: facts, encoding: .utf8) else {
            throw AssemblyError.invalidUTF8("facts")
        }
        return try invoke("wjPlanJSON", with: [policyText, factsText])
    }

    private static func invoke(_ name: String, with arguments: [String]) throws -> String {
        guard let engineURL = Bundle.module.url(forResource: "Engine", withExtension: "js") else {
            throw AssemblyError.missingEngine
        }
        let engine = try String(contentsOf: engineURL, encoding: .utf8)
        guard let context = JSContext() else {
            throw AssemblyError.contextUnavailable
        }

        // Only the bundled source is evaluated. Both inputs are plain string arguments.
        context.evaluateScript(engine, withSourceURL: engineURL)
        try checkException(in: context)
        let entry = context.objectForKeyedSubscript(name)
        try checkException(in: context)
        guard let entry, entry.isObject else {
            throw AssemblyError.missingEntryPoint
        }
        let result = entry.call(withArguments: arguments)
        try checkException(in: context)
        guard let result, result.isString, let text = result.toString() else {
            throw AssemblyError.invalidResult
        }
        return text
    }

    private static func checkException(in context: JSContext) throws {
        if let exception = context.exception {
            let message = exception.toString() ?? "JavaScript 异常"
            context.exception = nil
            throw AssemblyError.javaScript(message)
        }
    }
}
