import Foundation
import Security
import SwiftUI

struct WebSource: Codable, Hashable, Identifiable, Sendable {
    let title: String
    let url: String
    let snippet: String
    let provider: String
    var id: String { url }
}

enum SearchProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case mwmbl, wikipedia, tavily, brave, searxng
    var id: String { rawValue }

    var label: String {
        switch self {
        case .mwmbl: return "Mwmbl"
        case .wikipedia: return "中文维基百科"
        case .tavily: return "Tavily"
        case .brave: return "Brave Search"
        case .searxng: return "SearXNG"
        }
    }

    var requiresKey: Bool { self == .tavily || self == .brave }

    var detail: String {
        switch self {
        case .mwmbl: return "免密钥 · 公开网页索引"
        case .wikipedia: return "免密钥 · 仅查百科词条"
        case .tavily: return "API Key · 网页与摘要"
        case .brave: return "API Key · 网页搜索"
        case .searxng: return "自定义服务器 · JSON 接口"
        }
    }
}

struct SearchConfig: Codable, Equatable, Sendable {
    var enabled = true
    var provider = SearchProvider.mwmbl
    var resultCount = 5
    var fallbackToWiki = true
    var instance = ""
    var revision: UUID?
    var label: String {
        if provider == .mwmbl && fallbackToWiki { return "Mwmbl · 百科补查" }
        return provider.label
    }
    var limit: Int { min(10, max(1, resultCount)) }
}

enum SearchFailure: LocalizedError, Equatable {
    case disabled, changed, missingKey, keychain, invalidEndpoint, invalidQuery
    case offline, timeout, network, invalidResponse, empty, tooLarge, quota, authorization
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .disabled: return "联网搜索已关闭，请先在搜索设置中开启。"
        case .changed: return "搜索设置发生变化，请使用当前设置重新搜索。"
        case .missingKey: return "请填写当前搜索服务的 API Key，或切换到免密钥来源。"
        case .keychain: return "无法访问搜索密钥，请解锁设备或重新保存密钥。"
        case .invalidEndpoint: return "请输入 SearXNG 的 HTTPS 站点或 /search 地址。请移除账号、密码、参数和片段。"
        case .invalidQuery: return "请输入要查找的关键词。"
        case .offline: return "当前没有网络连接。联网后可重新搜索。"
        case .timeout: return "搜索服务响应超时，请稍后重试或更换来源。"
        case .network: return "无法连接搜索服务，请检查网络或更换来源。"
        case .invalidResponse: return "搜索服务未返回可识别的结果。使用 SearXNG 时请检查 JSON 输出设置。"
        case .empty: return "没有找到可用的来源。请缩短关键词或更换搜索服务。"
        case .tooLarge: return "搜索服务返回的数据过大。请减少结果条数或缩短关键词。"
        case .quota: return "搜索服务暂时限流或额度不足。请稍后再试或更换来源。"
        case .authorization: return "搜索服务拒绝请求。请检查密钥和访问权限。SearXNG 需要开启 JSON 格式。"
        case .http(let status): return "搜索服务返回 HTTP \(status)，请检查所选来源。"
        }
    }
}

/// Fixed request and response schemas, separate from the model API and its authorization.
enum SearchWire {
    static let maxBytes = 2 * 1024 * 1024

    static func instanceURL(_ raw: String) throws -> URL {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, !host.contains("@"), !host.contains("/"),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !value.contains(where: { $0.isWhitespace }), !value.contains("\\"),
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let url = parts.url else { throw SearchFailure.invalidEndpoint }
        return url.lastPathComponent == "search" ? url : url.appendingPathComponent("search")
    }

    static func request(_ text: String, config: SearchConfig, key: String) throws -> URLRequest {
        guard config.enabled else { throw SearchFailure.disabled }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw SearchFailure.invalidQuery }
        if config.provider.requiresKey {
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else {
                throw SearchFailure.missingKey
            }
        }
        var endpoint: String
        var params: [(String, String)] = []
        let count = String(config.limit)
        switch config.provider {
        case .mwmbl:
            // https://developer.mwmbl.org/
            endpoint = "https://api.mwmbl.org/api/v2/search/"
            params = [("q", query)]
        case .wikipedia:
            // https://www.mediawiki.org/wiki/API:Search
            endpoint = "https://zh.wikipedia.org/w/api.php"
            params = [("action","query"),("list","search"),("srsearch",query),
                      ("srlimit",count),("srprop","snippet"),("format","json")]
        case .tavily:
            // https://docs.tavily.com/documentation/api-reference/endpoint/search
            endpoint = "https://api.tavily.com/search"
        case .brave:
            // https://api-dashboard.search.brave.com/documentation/services/web-search
            endpoint = "https://api.search.brave.com/res/v1/web/search"
            params = [("q",query),("count",count),("text_decorations","false")]
        case .searxng:
            // https://docs.searxng.org/dev/search_api.html
            endpoint = try instanceURL(config.instance).absoluteString
            params = [("q",query),("format","json")]
        }

        guard var parts = URLComponents(string: endpoint) else { throw SearchFailure.invalidEndpoint }
        if !params.isEmpty {
            parts.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
            // Many services use form-style decoding where a literal plus means a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw SearchFailure.invalidEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Wujie-iOS/1.1 (https://github.com/m6gg822zcw-cpu/agent)", forHTTPHeaderField: "User-Agent")
        if config.provider == .brave {
            request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        } else if config.provider == .tavily {
            request.httpMethod = "POST"
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "query": query, "max_results": config.limit, "search_depth": "basic",
                "include_answer": false, "include_raw_content": false
            ] as [String: Any])
        }
        return request
    }

    private static func plain(_ input: String, limit: Int, secret: String) -> String {
        let value = String(input.prefix(8192))
        var text = value.replacingOccurrences(of: "<[^<>]{1,256}>", with: "", options: .regularExpression)
        for (code, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                  ("&#x27;", "'"), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        if !secret.isEmpty { text = text.replacingOccurrences(of: secret, with: "[已隐藏]") }
        return String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
    }

    static func results(_ data: Data, config: SearchConfig, key: String = "", sourceLabel: String? = nil) throws -> [WebSource] {
        guard data.count <= maxBytes else { throw SearchFailure.tooLarge }
        typealias DictionaryRow = [String: Any]
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? DictionaryRow,
              root["error"] == nil else { throw SearchFailure.invalidResponse }
        let rows: [DictionaryRow]?
        switch config.provider {
        case .brave: rows = (root["web"] as? DictionaryRow)?["results"] as? [DictionaryRow]
        case .wikipedia: rows = (root["query"] as? DictionaryRow)?["search"] as? [DictionaryRow]
        default: rows = root["results"] as? [DictionaryRow]
        }
        guard let rows else { throw SearchFailure.invalidResponse }
        var seen = Set<String>()
        var values = [WebSource]()
        for row in rows {
            let raw: String
            if config.provider == .wikipedia {
                guard let page = row["pageid"] as? Int, page > 0 else { continue }
                raw = "https://zh.wikipedia.org/?curid=\(page)"
            } else {
                guard let address = row["url"] as? String else { continue }
                raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard raw.utf8.count <= 4096, !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
                  let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, let link = parts.url?.absoluteString,
                  key.isEmpty || (!link.contains(key) && !(link.removingPercentEncoding ?? link).contains(key)) else { continue }
            var canonical = parts
            canonical.fragment = nil
            canonical.host = host.lowercased()
            guard seen.insert(canonical.string ?? link).inserted else { continue }
            let title = plain(row["title"] as? String ?? "", limit: 220, secret: key)
            let snippet = (row["content"] ?? row["description"] ?? row["snippet"]) as? String ?? ""
            values.append(WebSource(title: title.isEmpty ? host : title, url: link,
                                    snippet: plain(snippet, limit: 750, secret: key),
                                    provider: sourceLabel ?? config.provider.label))
            if values.count >= config.limit { break }
        }
        return values
    }

    static func check(status: Int?, size: Int64) throws {
        guard let status else { throw SearchFailure.invalidResponse }
        switch status {
        case 200...299: break
        case 401, 403: throw SearchFailure.authorization
        case 429: throw SearchFailure.quota
        default: throw SearchFailure.http(status)
        }
        if size > Int64(maxBytes) { throw SearchFailure.tooLarge }
    }

    static func mappedFailure(_ error: Error) -> SearchFailure {
        if let known = error as? SearchFailure { return known }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost: return .offline
        case .timedOut: return .timeout
        default: return .network
        }
    }

    typealias Fetch = @Sendable (URLRequest) async throws -> Data

    static func search(_ text: String, config: SearchConfig, key: String,
                       fetch: Fetch) async throws -> [WebSource] {
        try Task.checkCancellation()
        let first = try request(text, config: config, key: key)
        let primaryFailure: SearchFailure
        do {
            let input = try await fetch(first)
            try Task.checkCancellation()
            let rows = try results(input, config: config, key: config.provider.requiresKey ? key : "")
            if !rows.isEmpty { return rows }
            primaryFailure = .empty
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            primaryFailure = mappedFailure(error)
        }
        guard config.provider == .mwmbl, config.fallbackToWiki,
              primaryFailure != .offline, primaryFailure != .changed else { throw primaryFailure }
        try Task.checkCancellation()
        var wiki = config
        wiki.provider = .wikipedia
        let fallback = try request(text, config: wiki, key: "")
        do {
            let input = try await fetch(fallback)
            try Task.checkCancellation()
            let label = primaryFailure == .empty ? "中文维基百科 · 网页无匹配" : "中文维基百科 · 网页源不可用"
            let rows = try results(input, config: wiki, sourceLabel: label)
            if !rows.isEmpty { return rows }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if primaryFailure == .empty || mappedFailure(error) == .changed { throw mappedFailure(error) }
        }
        throw primaryFailure
    }
}

private enum SearchVault {
    private static func attributes(_ provider: SearchProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Wujie") + ".web-search.v1",
         kSecAttrAccount as String: provider.rawValue]
    }

    static func read(_ provider: SearchProvider) throws -> String {
        guard provider.requiresKey else { return "" }
        var query = attributes(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { throw SearchFailure.missingKey }
        guard status == errSecSuccess, let data = value as? Data,
              let secret = String(data: data, encoding: .utf8), !secret.isEmpty else { throw SearchFailure.keychain }
        return secret
    }

    static func write(_ secret: String, provider: SearchProvider) throws {
        guard provider.requiresKey else { return }
        let query = attributes(provider)
        if secret.isEmpty {
            let removed = SecItemDelete(query as CFDictionary)
            guard removed == errSecSuccess || removed == errSecItemNotFound else { throw SearchFailure.keychain }
            return
        }
        let data = Data(secret.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SearchFailure.keychain }
    }
}

private final class SearchRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum SearchHTTP {
    static func fetch(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let options = URLSessionConfiguration.ephemeral
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.httpShouldSetCookies = false
        options.urlCredentialStorage = nil
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        options.timeoutIntervalForRequest = 18
        options.timeoutIntervalForResource = 30
        options.waitsForConnectivity = false
        let session = URLSession(configuration: options, delegate: SearchRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            try SearchWire.check(status: (response as? HTTPURLResponse)?.statusCode, size: response.expectedContentLength)
            var buffer = Data()
            for try await byte in bytes {
                guard buffer.count < SearchWire.maxBytes else { throw SearchFailure.tooLarge }
                if buffer.count % 4096 == 0 { try Task.checkCancellation() }
                buffer.append(byte)
            }
            try Task.checkCancellation()
            return buffer
        }, onCancel: { session.invalidateAndCancel() })
    }
}

@MainActor
final class WebSearch: ObservableObject {
    @Published private(set) var config: SearchConfig
    private static let preference = "wujie.web-search.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.preference),
           let value = try? JSONDecoder().decode(SearchConfig.self, from: data) {
            config = value
        } else { config = SearchConfig() }
    }

    func query(_ text: String, expected: SearchConfig) async throws -> [WebSource] {
        try Task.checkCancellation()
        guard expected == config else { throw SearchFailure.changed }
        guard config.enabled else { throw SearchFailure.disabled }
        let key = try credential(for: expected.provider, secret: "")
        let found = try await SearchWire.search(text, config: expected, key: key) { request in
            // A preference change must also stop a pending cross-service fallback.
            guard await self.config == expected else { throw SearchFailure.changed }
            return try await SearchHTTP.fetch(request)
        }
        try Task.checkCancellation()
        guard expected == config else { throw SearchFailure.changed }
        return found
    }

    private func credential(for provider: SearchProvider, secret: String) throws -> String {
        guard provider.requiresKey else { return "" }
        let clean = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? try SearchVault.read(provider) : clean
    }

    fileprivate func save(_ draft: SearchConfig, secret: String, removeKey: Bool) throws {
        var next = draft
        next.resultCount = draft.limit
        if next.provider != .searxng { next.instance = config.instance }
        next.instance = next.instance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !next.instance.isEmpty { _ = try SearchWire.instanceURL(next.instance) }
        if removeKey && next.provider.requiresKey { next.enabled = false }
        var secretToWrite: String?
        if next.enabled || (!secret.isEmpty && !removeKey && next.provider.requiresKey) {
            var checked = next
            checked.enabled = true
            let key = try credential(for: next.provider, secret: secret)
            _ = try SearchWire.request("test", config: checked, key: key)
            if next.provider.requiresKey, !secret.isEmpty { secretToWrite = key }
        }
        if next.provider.requiresKey && removeKey { secretToWrite = "" }
        next.revision = UUID()
        let data = try JSONEncoder().encode(next)
        if let key = secretToWrite { try SearchVault.write(key, provider: next.provider) }
        UserDefaults.standard.set(data, forKey: Self.preference)
        config = next
    }

    fileprivate func test(_ text: String, draft: SearchConfig, secret: String) async throws -> [WebSource] {
        guard draft.enabled else { throw SearchFailure.disabled }
        let key = try credential(for: draft.provider, secret: secret)
        return try await SearchWire.search(text, config: draft, key: key, fetch: { try await SearchHTTP.fetch($0) })
    }
}

@MainActor
struct WebSearchSettings: View {
    @EnvironmentObject private var search: WebSearch
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft = SearchConfig()
    @State private var loaded = false
    @State private var secret = ""
    @State private var removeKey = false
    @State private var sample = "杭州西湖"
    @State private var results: [WebSource] = []
    @State private var failure: String?
    @State private var saveFailure: String?
    @State private var probe: Task<Void, Never>?
    @State private var token = UUID()

    private var iris: Color {
        scheme == .dark ? Color(red:0.73, green:0.72, blue:1) : Color(red:0.31, green:0.29, blue:0.72)
    }

    private var background: some View {
        LinearGradient(colors: scheme == .dark
                       ? [Color(red:0.10,green:0.10,blue:0.19), Color(red:0.055,green:0.06,blue:0.10)]
                       : [Color(red:0.91,green:0.92,blue:1), Color(red:0.966,green:0.971,blue:1)],
                       startPoint:.topLeading, endPoint:.bottomTrailing).ignoresSafeArea()
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $draft.enabled) {
                    HStack(spacing: 12) {
                        Image(systemName: "globe.asia.australia.fill")
                            .font(.system(size: 23, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(LinearGradient(colors: [Color.indigo, Color.cyan],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        VStack(alignment:.leading, spacing:4) {
                            Text("联网搜索").font(.headline)
                            Text(draft.enabled ? draft.label : "已关闭").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 5)
                }.disabled(probe != nil)
            } footer: {
                Text("检索词会发送到所选服务。在对话里搜索时，返回的标题、网址和摘要也会提供给当前模型。")
            }
            providers.disabled(probe != nil)
            options.disabled(probe != nil)
            sandbox
            if !results.isEmpty { preview }
        }
        .tint(iris)
        .navigationTitle("搜索设置")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(background)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") { save() }.disabled(probe != nil)
            }
        }
        .onAppear {
            if !loaded {
                draft = search.config
                loaded = true
            }
        }
        .onDisappear { stop() }
        .onChange(of: draft) { _ in resetPreview() }
        .onChange(of: secret) { _ in resetPreview() }
        .onChange(of: sample) { _ in resetPreview() }
        .onChange(of: removeKey) { value in
            if value { secret = "" }
            resetPreview()
        }
        .alert("无法保存", isPresented: Binding(get:{ saveFailure != nil },
                                              set:{ if !$0 { saveFailure = nil } })) {
            Button("好",role:.cancel) { saveFailure = nil }
        } message: { Text(saveFailure ?? "") }
    }

    private var providers: some View {
        Section {
            ForEach(SearchProvider.allCases) { provider in
                Button {
                    guard draft.provider != provider else { return }
                    secret = ""
                    removeKey = false
                    draft.provider = provider
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(provider.label).font(.body.weight(.medium)).foregroundStyle(.primary)
                            Text(provider.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: draft.provider == provider ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundColor(draft.provider == provider ? iris : .secondary.opacity(0.45))
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(draft.provider == provider ? .isSelected : [])
            }
        } header: { Text("选择来源") }
    }

    private var options: some View {
        Section {
            if draft.provider.requiresKey {
                SecureField("搜索 API Key，留空沿用已存密钥", text:$secret)
                    .privacySensitive().textInputAutocapitalization(.never)
                    .autocorrectionDisabled().keyboardType(.asciiCapable)
                    .disabled(removeKey)
                Toggle("移除该密钥并关闭搜索", isOn:$removeKey)
            } else if draft.provider == .searxng {
                TextField("https://search.example.com", text:$draft.instance)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            } else if draft.provider == .mwmbl {
                Toggle("无匹配或不可用时补查百科", isOn:$draft.fallbackToWiki)
            }
            Stepper("最多返回 \(draft.resultCount) 条",value:$draft.resultCount,in:1...10)
        } header: {
            Text("检索选项")
        } footer: {
            switch draft.provider {
            case .mwmbl:
                Text(draft.fallbackToWiki
                     ? "Mwmbl 的中文和时效性结果可能有限。没有可用网页时，检索词会再发送给中文维基百科，结果中会注明补查来源。"
                     : "Mwmbl 的中文和时效性结果可能有限。当前只向此服务发送检索词。")
            case .wikipedia:
                Text("只搜索中文维基百科词条，适合查找人物、历史和概念。")
            case .searxng:
                Text("填写你的 HTTPS 站点根地址或 /search 接口，并在服务器启用 JSON 输出。")
            case .brave, .tavily:
                Text("密钥仅存入此设备的钥匙串，按服务单独保存。真实检索和测试均可能消耗服务额度。")
            }
        }
    }

    private var sandbox: some View {
        Section {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(iris)
                TextField("输入关键词",text:$sample).submitLabel(.search)
                    .onSubmit { start() }.disabled(probe != nil)
            }
            if probe != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在查询 \(draft.provider.label)").font(.subheadline)
                    Spacer()
                    Button("取消") { stop() }.buttonStyle(.borderless)
                }
            } else {
                Button { start() } label: {
                    Label("测试搜索", systemImage:"arrow.up.right.circle.fill")
                        .frame(maxWidth:.infinity,alignment:.leading)
                }.disabled(!canTest)
            }
            if let failure {
                Label(failure,systemImage:"exclamationmark.circle")
                    .foregroundColor(.orange).font(.footnote)
            }
        } header: { Text("试一试") } footer: {
            Text("使用本页配置直接检索，不调用聊天模型，不写入对话。保存后才会用于对话。")
        }
    }

    private var preview: some View {
        Section {
            ForEach(results) { source in
                if let url = URL(string: source.url) {
                    Link(destination:url) {
                        VStack(alignment:.leading,spacing:5) {
                            HStack {
                                Text(url.host ?? source.provider).lineLimit(1)
                                Spacer()
                                Image(systemName:"arrow.up.right")
                            }.font(.caption)
                            Text(source.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                            if !source.snippet.isEmpty {
                                Text(source.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
        } header: { Text("\(results.first?.provider ?? draft.label) · \(results.count) 条来源") }
    }

    private var canTest: Bool {
        draft.enabled && probe == nil && !removeKey && !sample.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }

    private func resetPreview() {
        results = []
        failure = nil
    }

    private func stop() {
        token = UUID()
        probe?.cancel()
        probe = nil
    }

    private func start() {
        guard canTest else { return }
        resetPreview()
        let id = UUID()
        token = id
        let config = draft, input = sample, key = secret
        probe = Task { @MainActor in
            defer { if token == id { probe = nil } }
            do {
                let found = try await search.test(input,draft:config,secret:key)
                if token == id && !Task.isCancelled { results = found }
            } catch is CancellationError {
                return
            } catch {
                if token == id && !Task.isCancelled { failure = SearchWire.mappedFailure(error).localizedDescription }
            }
        }
    }

    private func save() {
        do {
            try search.save(draft,secret:secret,removeKey:removeKey)
            secret = ""
            dismiss()
        } catch {
            saveFailure = (error as? SearchFailure)?.localizedDescription ?? "未能保存搜索配置。请检查设置。"
        }
    }
}
