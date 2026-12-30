import Foundation
import Combine
import Security

struct ModelEndpoint: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String = ""
    var model: String = ""
    var toolsEnabled: Bool = true
    var baseURL: String = "https://api.openai.com/v1"
    var stream: Bool = true

    // Accept the API root or a pasted URL for either OpenAI-compatible endpoint.
    func apiRoot() throws -> URL {
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty,
              !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw ModelAPIError.address
        }
        let local = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && local) else { throw ModelAPIError.address }
        parts.scheme = scheme
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        for suffix in ["/chat/completions", "/models"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        // A bare host defaults to /v1. Preserve a root-level /chat/completions URL.
        if parts.path.isEmpty || parts.path == "/" { path = "/v1" }
        parts.percentEncodedPath = path
        guard let root = parts.url, root.host != nil else { throw ModelAPIError.address }
        return root
    }
}

struct FunctionCall: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var arguments: String
}

struct ModelAnswer: Sendable {
    let text: String
    let calls: [FunctionCall]
    let finishReason: String?
}

// Do not include a request URL, API key, server error body or input text in UI errors.
enum ModelAPIError: LocalizedError {
    case address, missingName, missingModel, keyFormat, keyScope, keychain
    case invalidBody, unreadable, noModels, empty, interrupted, toolData, toolsOff, network
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .address: return "请填写完整的 HTTPS 接口地址，不含账号、查询参数或片段。仅本机允许 HTTP。"
        case .missingName: return "请为连接命名。"
        case .missingModel: return "请选择模型或手动输入模型 ID。"
        case .keyFormat: return "密钥中有空白或控制字符，请重新输入。"
        case .keyScope: return "接口地址已变更。请重新输入密钥，或明确移除原密钥。"
        case .keychain: return "无法读写系统钥匙串。请解锁设备后重试。"
        case .invalidBody: return "聊天请求必须是含有 messages 数组的 JSON 对象。"
        case .unreadable: return "服务返回了无法识别的内容，请核对接口协议与地址。"
        case .noModels: return "未读取到模型列表，可以手动输入模型 ID。"
        case .empty: return "模型没有返回可显示的内容或工具调用。"
        case .interrupted: return "流式响应中断，当前结果可能不完整。"
        case .toolData: return "工具调用缺少标识、参数不完整或重复，未执行。"
        case .toolsOff: return "模型提出了工具调用，但这条连接未启用工具。"
        case .network: return "网络请求失败，请检查网络、服务地址或证书。"
        case .http(let status):
            switch status {
            case 300...399: return "服务要求跳转。请直接填写最终接口地址。"
            case 401, 403: return "认证失败，请核对密钥与模型访问权限（HTTP \(status)）。"
            case 404: return "找不到接口或模型，请核对地址和模型 ID（HTTP 404）。"
            case 429: return "服务繁忙或额度不足（HTTP 429）。"
            default: return "服务未能完成请求（HTTP \(status)）。"
            }
        }
    }
}

private enum EndpointKeychain {
    private struct Credential: Codable {
        let root: String
        let secret: String
    }

    private static func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Wujie") + ".model-secrets",
            kSecAttrAccount as String: id.uuidString
        ]
    }

    static func read(_ endpoint: ModelEndpoint) throws -> String {
        var request = query(endpoint.id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let value = try? JSONDecoder().decode(Credential.self, from: data) else {
            throw ModelAPIError.keychain
        }
        let root = try endpoint.apiRoot()
        guard value.root == root.absoluteString else { throw ModelAPIError.keyScope }
        return value.secret
    }

    static func write(_ key: String, for endpoint: ModelEndpoint) throws {
        let id = endpoint.id
        if key.isEmpty { try remove(id); return }
        let value = Credential(root: try endpoint.apiRoot().absoluteString, secret: key)
        let data = try JSONEncoder().encode(value)
        let match = query(id)
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(match as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = match
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ModelAPIError.keychain }
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ModelAPIError.keychain }
    }
}

@MainActor
final class Connections: ObservableObject {
    private struct Snapshot: Codable {
        let endpoints: [ModelEndpoint]
        let activeID: UUID?
    }
    private let storage = "wujie.connections.v1"
    @Published private(set) var endpoints: [ModelEndpoint] = []
    @Published private(set) var activeID: UUID?

    init() {
        if let raw = UserDefaults.standard.data(forKey: storage),
           let saved = try? JSONDecoder().decode(Snapshot.self, from: raw) {
            endpoints = saved.endpoints
            activeID = saved.activeID
        }
    }

    var active: ModelEndpoint? { endpoints.first { $0.id == activeID } }

    func select(_ endpoint: ModelEndpoint) {
        guard endpoints.contains(where: { $0.id == endpoint.id }) else { return }
        activeID = endpoint.id
        persist()
    }

    private func persist() {
        let snapshot = Snapshot(endpoints: endpoints, activeID: activeID)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: storage)
        }
    }

    private func credential(_ endpoint: ModelEndpoint, replacement: String, clear: Bool) throws -> String {
        if clear { return "" }
        let input = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return try EndpointKeychain.read(endpoint) }
        guard input.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else {
            throw ModelAPIError.keyFormat
        }
        return input
    }

    func save(_ draft: ModelEndpoint, replacement: String, clear: Bool, makeActive: Bool) throws {
        var entry = draft
        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.model = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.baseURL = entry.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.name.isEmpty else { throw ModelAPIError.missingName }
        guard !entry.model.isEmpty else { throw ModelAPIError.missingModel }
        _ = try entry.apiRoot()
        let secret = try credential(entry, replacement: replacement, clear: clear)
        try EndpointKeychain.write(secret, for: entry)
        if let i = endpoints.firstIndex(where: { $0.id == entry.id }) {
            endpoints[i] = entry
        } else {
            endpoints.append(entry)
        }
        if makeActive || activeID == nil { activeID = entry.id }
        persist()
    }

    func delete(_ endpoint: ModelEndpoint) throws {
        try EndpointKeychain.remove(endpoint.id)
        // Do not silently switch to a different provider when the active one is deleted.
        if activeID == endpoint.id { activeID = nil }
        endpoints.removeAll { $0.id == endpoint.id }
        persist()
    }

    func models(_ endpoint: ModelEndpoint, replacement: String, clear: Bool) async throws -> [String] {
        let secret = try credential(endpoint, replacement: replacement, clear: clear)
        return try await ModelTransport.models(endpoint, secret: secret)
    }

    func test(_ draft: ModelEndpoint, replacement: String, clear: Bool) async throws {
        var endpoint = draft
        endpoint.model = endpoint.model.trimmingCharacters(in: .whitespacesAndNewlines)
        endpoint.toolsEnabled = false
        let secret = try credential(endpoint, replacement: replacement, clear: clear)
        let data = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": "请只回复 OK。"]]
        ])
        _ = try await ModelTransport.chat(endpoint, secret: secret, body: data, onText: { _ in })
    }

    func complete(endpoint: ModelEndpoint, body: Data,
                  onText: @escaping @MainActor (String) -> Void) async throws -> ModelAnswer {
        try Task.checkCancellation()
        let secret = try EndpointKeychain.read(endpoint)
        return try await ModelTransport.chat(endpoint, secret: secret, body: body, onText: onText)
    }
}

private final class ModelRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum ModelTransport {
    private static func request(_ endpoint: ModelEndpoint, secret: String, chat: Bool) throws -> URLRequest {
        let root = try endpoint.apiRoot()
        let url = chat ? root.appendingPathComponent("chat").appendingPathComponent("completions")
                       : root.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.httpMethod = chat ? "POST" : "GET"
        request.setValue(chat && endpoint.stream ? "text/event-stream, application/json" : "application/json",
                         forHTTPHeaderField: "Accept")
        if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func withSession<T>(_ work: (URLSession) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.timeoutIntervalForRequest = 180
        let session = URLSession(configuration: settings, delegate: ModelRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                let value = try await work(session)
                try Task.checkCancellation()
                return value
            }, onCancel: {
                session.invalidateAndCancel()
            })
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if let known = error as? ModelAPIError { throw known }
            throw ModelAPIError.network
        }
    }

    private static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw ModelAPIError.unreadable }
        guard (200...299).contains(response.statusCode) else { throw ModelAPIError.http(response.statusCode) }
    }

    static func models(_ endpoint: ModelEndpoint, secret: String) async throws -> [String] {
        let query = try request(endpoint, secret: secret, chat: false)
        return try await withSession { session in
            let (data, response) = try await session.data(for: query)
            try validate(response)
            guard let root = try? JSONSerialization.jsonObject(with: data) else { throw ModelAPIError.noModels }
            let object = root as? [String: Any]
            let items = (object?["data"] ?? object?["models"] ?? root) as? [Any] ?? []
            let ids = items.compactMap { item -> String? in
                let fields = item as? [String: Any]
                return (item as? String) ?? (fields?["id"] as? String) ?? (fields?["name"] as? String)
            }
            let unique = Set(ids.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            guard !unique.isEmpty else { throw ModelAPIError.noModels }
            return unique.sorted()
        }
    }

    static func chat(_ endpoint: ModelEndpoint, secret: String, body: Data,
                     onText: @escaping @MainActor (String) -> Void) async throws -> ModelAnswer {
        guard !endpoint.model.isEmpty else { throw ModelAPIError.missingModel }
        guard var payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              payload["messages"] is [[String: Any]] else { throw ModelAPIError.invalidBody }
        payload["model"] = endpoint.model
        payload["stream"] = endpoint.stream
        if !endpoint.stream { payload.removeValue(forKey: "stream_options") }
        if !endpoint.toolsEnabled {
            for field in ["tools", "tool_choice", "parallel_tool_calls", "functions", "function_call"] {
                payload.removeValue(forKey: field)
            }
        }
        var post = try request(endpoint, secret: secret, chat: true)
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await withSession { session in
            let (bytes, response) = try await session.bytes(for: post)
            try validate(response)
            var decoder = ChatStreamDecoder()
            for try await line in bytes.lines {
                let delta = try decoder.ingest(line: line)
                if !delta.isEmpty { await onText(delta) }
                if decoder.done { break }
            }
            let result = try decoder.finish(allowTools: endpoint.toolsEnabled)
            if !decoder.sawEvent && !result.text.isEmpty { await onText(result.text) }
            return result
        }
    }
}

// Parse complete UTF-8 lines. A cancelled or truncated stream cannot dispatch tools.
struct ChatStreamDecoder {
    private var collector = ChatStreamCollector()
    private var regularJSON = ""
    private var unfinished = ""
    private(set) var sawEvent = false
    private(set) var done = false

    mutating func ingest(line raw: String) throws -> String {
        try Task.checkCancellation()
        if done { return "" }
        let line = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        if line.hasPrefix("data:") {
            sawEvent = true
            let field = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if field == "[DONE]" { done = true; return "" }
            guard !field.isEmpty else { return "" }
            unfinished += field
            guard let event = (try? JSONSerialization.jsonObject(with: Data(unfinished.utf8))) as? [String: Any] else {
                unfinished += "\n"
                return ""
            }
            unfinished = ""
            return try collector.ingest(event)
        }
        if !line.isEmpty && !line.hasPrefix(":") && !line.hasPrefix("event:") &&
            !line.hasPrefix("id:") && !line.hasPrefix("retry:") {
            regularJSON += line + "\n"
        }
        return ""
    }

    mutating func finish(allowTools: Bool) throws -> ModelAnswer {
        try Task.checkCancellation()
        if sawEvent {
            guard unfinished.isEmpty, done || collector.finishReason != nil else {
                throw ModelAPIError.interrupted
            }
        } else {
            // Some compatible servers ignore stream=true and send a regular completion.
            guard let event = (try? JSONSerialization.jsonObject(with: Data(regularJSON.utf8))) as? [String: Any]
            else { throw ModelAPIError.unreadable }
            _ = try collector.ingest(event)
        }
        return try collector.answer(allowTools: allowTools)
    }
}

// Independent of URLSession so fragmented tool-call sequences can be tested directly.
struct ChatStreamCollector {
    private(set) var text = ""
    private(set) var finishReason: String?
    private var calls: [Int: FunctionCall] = [:]

    mutating func ingest(_ envelope: [String: Any]) throws -> String {
        if envelope["error"] is [String: Any] { throw ModelAPIError.unreadable }
        guard let choices = envelope["choices"] as? [[String: Any]] else {
            if envelope["usage"] != nil { return "" }
            throw ModelAPIError.unreadable
        }
        guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return "" }
        if let reason = choice["finish_reason"] as? String { finishReason = reason }
        let message = (choice["delta"] ?? choice["message"]) as? [String: Any] ?? [:]
        var delta = message["content"] as? String ?? ""
        if let blocks = message["content"] as? [[String: Any]] {
            delta = blocks.compactMap { $0["text"] as? String }.joined()
        }
        if delta.isEmpty, let refusal = message["refusal"] as? String { delta = refusal }
        text += delta
        let fragments = message["tool_calls"] as? [[String: Any]] ?? []
        for (offset, fragment) in fragments.enumerated() {
            let slot = fragment["index"] as? Int ?? offset
            guard slot >= 0 else { throw ModelAPIError.toolData }
            var call = calls[slot] ?? FunctionCall(id: "", name: "", arguments: "")
            if let id = fragment["id"] as? String, id != call.id { call.id += id }
            if let function = fragment["function"] as? [String: Any] {
                if let name = function["name"] as? String, name != call.name { call.name += name }
                if let arguments = function["arguments"] as? String {
                    call.arguments += arguments
                } else if let args = function["arguments"] as? [String: Any] {
                    let encoded = try JSONSerialization.data(withJSONObject: args)
                    call.arguments += String(decoding: encoded, as: UTF8.self)
                }
            }
            calls[slot] = call
        }
        return delta
    }

    func answer(allowTools: Bool) throws -> ModelAnswer {
        let ordered = calls.keys.sorted().compactMap { calls[$0] }
        if !ordered.isEmpty {
            guard allowTools else { throw ModelAPIError.toolsOff }
            guard finishReason != "length", finishReason != "content_filter",
                  Set(ordered.map(\.id)).count == ordered.count else { throw ModelAPIError.toolData }
            for call in ordered {
                guard !call.name.isEmpty, !call.id.isEmpty,
                      (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is [String: Any] else {
                    throw ModelAPIError.toolData
                }
            }
        } else if finishReason == "tool_calls" {
            throw ModelAPIError.toolData
        } else if text.isEmpty {
            throw ModelAPIError.empty
        }
        return ModelAnswer(text: text, calls: ordered, finishReason: finishReason)
    }
}
