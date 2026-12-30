import Foundation
import Security
import SwiftUI

struct ExternalConfig: Codable, Equatable, Sendable {
    var enabled = false
    var url = ""
    var description = "将指定文本交给已配置的外部服务，返回纯文本结果。"
    var requiresBearer = false
    var revision: UUID?
}

enum ExternalToolError: LocalizedError {
    case disabled, changed, invalidURL, missingDescription, missingInput
    case invalidSecret, keychain, differentAddress, responseTooLarge, notText
    case unconfirmed(Int?)

    var errorDescription: String? {
        switch self {
        case .disabled: return "外部工具尚未启用。"
        case .changed: return "外部工具设置已改变，请核对后重新发起。"
        case .invalidURL: return "请填写固定的 HTTPS 地址，移除账号、密码、查询参数与片段。"
        case .missingDescription: return "请填写供模型选择工具时使用的用途说明。"
        case .missingInput: return "工具需要非空文本。"
        case .invalidSecret: return "请单独输入有效的 Bearer 密钥，不要把凭据放在地址或用途说明中。"
        case .keychain: return "无法读取或保存工具密钥。请解锁设备，或重新填写密钥。"
        case .differentAddress: return "工具地址已改变，请重新输入密钥，或选择移除原密钥。"
        case .responseTooLarge: return "响应超过 256 KiB，已停止读取。远端操作结果未确认，请先核对。"
        case .notText: return "响应不是有效 UTF-8 文本。远端操作结果未确认，请先核对。"
        case .unconfirmed(let status):
            let detail = status.map { "（HTTP \($0)）" } ?? ""
            return "工具请求未确认\(detail)，远端可能已执行。请先核对结果，未自动重发。"
        }
    }
}

// The endpoint comes only from the saved user settings. No user-defined scripts,
// model-supplied URLs, query parameters or additional HTTP headers are accepted.
enum ExternalWire {
    static let responseLimit = 256 * 1024

    static func address(_ raw: String) throws -> URL {
        guard raw.lowercased().hasPrefix("https://"),
              !raw.contains(where: { $0.isWhitespace }),
              !raw.contains("\\"), !raw.contains("{"), !raw.contains("}"),
              let parts = URLComponents(string: raw),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              !host.contains("@"), !host.contains("/"), !host.contains("\\"),
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let target = parts.url, target.host != nil else { throw ExternalToolError.invalidURL }
        return target
    }

    static func validate(secret: String, config: ExternalConfig) throws {
        guard !secret.isEmpty else { return }
        guard secret.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }),
              !config.url.contains(secret), !(config.url.removingPercentEncoding ?? "").contains(secret),
              !config.description.contains(secret) else { throw ExternalToolError.invalidSecret }
    }

    static func request(_ text: String, config: ExternalConfig, secret: String) throws -> URLRequest {
        guard config.enabled else { throw ExternalToolError.disabled }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ExternalToolError.missingInput }
        guard config.requiresBearer == !secret.isEmpty else { throw ExternalToolError.keychain }
        try validate(secret: secret, config: config)
        var request = URLRequest(url: try address(config.url))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/plain, application/json", forHTTPHeaderField: "Accept")
        if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(["text": text])
        return request
    }

    static func check(status: Int?, length: Int64) throws {
        guard let status, (200...299).contains(status) else { throw ExternalToolError.unconfirmed(status) }
        if length > Int64(responseLimit) { throw ExternalToolError.responseTooLarge }
    }

    static func decode(_ data: Data, secret: String) throws -> String {
        guard data.count <= responseLimit else { throw ExternalToolError.responseTooLarge }
        guard let output = String(data: data, encoding: .utf8), !output.contains("\0") else {
            throw ExternalToolError.notText
        }
        // Do not send an echoed Authorization token back to the model.
        guard !secret.isEmpty else { return output }
        return output.replacingOccurrences(of: secret, with: "[已隐藏]")
    }
}

private enum ExternalVault {
    private struct Item: Codable {
        let address: String
        let revision: UUID
        let secret: String
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Wujie") + ".custom-tool.v1",
            kSecAttrAccount as String: "post-json"
        ]
    }

    static func read(_ config: ExternalConfig) throws -> String {
        guard config.requiresBearer else { return "" }
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let item = try? JSONDecoder().decode(Item.self, from: data),
              item.revision == config.revision, !item.secret.isEmpty else { throw ExternalToolError.keychain }
        guard item.address == config.url else { throw ExternalToolError.differentAddress }
        return item.secret
    }

    static func write(_ secret: String, config: ExternalConfig) throws {
        let match = query
        if secret.isEmpty {
            let status = SecItemDelete(match as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ExternalToolError.keychain }
            return
        }
        guard let revision = config.revision else { throw ExternalToolError.changed }
        let data = try JSONEncoder().encode(Item(address: config.url, revision: revision, secret: secret))
        let change = [kSecValueData as String: data]
        var status = SecItemUpdate(match as CFDictionary, change as CFDictionary)
        if status == errSecItemNotFound {
            var item = match
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ExternalToolError.keychain }
    }
}

private final class ExternalRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum ExternalHTTP {
    static func submit(_ request: URLRequest, secret: String) async throws -> String {
        try Task.checkCancellation()
        let options = URLSessionConfiguration.ephemeral
        options.urlCredentialStorage = nil
        options.httpCookieStorage = nil
        options.httpShouldSetCookies = false
        options.urlCache = nil
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        options.timeoutIntervalForRequest = 60
        options.timeoutIntervalForResource = 120
        options.waitsForConnectivity = false
        let session = URLSession(configuration: options, delegate: ExternalRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: request)
                try ExternalWire.check(status: (response as? HTTPURLResponse)?.statusCode,
                                       length: response.expectedContentLength)
                var buffer = Data()
                for try await byte in bytes {
                    guard buffer.count < ExternalWire.responseLimit else { throw ExternalToolError.responseTooLarge }
                    if buffer.count % 1024 == 0 { try Task.checkCancellation() }
                    buffer.append(byte)
                }
                try Task.checkCancellation()
                return try ExternalWire.decode(buffer, secret: secret)
            }, onCancel: {
                session.invalidateAndCancel()
            })
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let known = error as? ExternalToolError { throw known }
            throw ExternalToolError.unconfirmed(nil)
        }
    }
}

@MainActor
final class ExternalTool: ObservableObject {
    @Published private(set) var config: ExternalConfig
    private static let preference = "wujie.external-tool.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.preference),
           let value = try? JSONDecoder().decode(ExternalConfig.self, from: data) {
            config = value
        } else {
            config = ExternalConfig()
        }
    }

    fileprivate func save(_ draft: ExternalConfig, replacement: String, clear: Bool) throws {
        var next = draft
        next.url = next.url.trimmingCharacters(in: .whitespacesAndNewlines)
        next.description = next.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if next.enabled || !next.url.isEmpty { _ = try ExternalWire.address(next.url) }
        if next.enabled && next.description.isEmpty { throw ExternalToolError.missingDescription }
        var secret = clear ? "" : replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clear && secret.isEmpty && config.requiresBearer {
            guard next.url == config.url else { throw ExternalToolError.differentAddress }
            secret = try ExternalVault.read(config)
        }
        guard !next.url.isEmpty || secret.isEmpty else { throw ExternalToolError.invalidURL }
        try ExternalWire.validate(secret: secret, config: next)
        next.requiresBearer = !secret.isEmpty
        next.revision = UUID()
        let data = try JSONEncoder().encode(next)
        try ExternalVault.write(secret, config: next)
        UserDefaults.standard.set(data, forKey: Self.preference)
        config = next
    }

    func invoke(text: String, expected: ExternalConfig) async throws -> String {
        try Task.checkCancellation()
        guard expected == config else { throw ExternalToolError.changed }
        guard expected.enabled else { throw ExternalToolError.disabled }
        let secret = try ExternalVault.read(expected)
        let request = try ExternalWire.request(text, config: expected, secret: secret)
        let result = try await ExternalHTTP.submit(request, secret: secret)
        try Task.checkCancellation()
        guard config == expected else { throw ExternalToolError.unconfirmed(nil) }
        return result
    }
}

@MainActor
struct ExternalToolView: View {
    @EnvironmentObject private var tool: ExternalTool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft = ExternalConfig()
    @State private var secret = ""
    @State private var clearKey = false
    @State private var loaded = false
    @State private var resetDialog = false
    @State private var issue: String?

    private var accent: Color {
        scheme == .dark ? Color(red: 0.50, green: 0.84, blue: 0.75)
                        : Color(red: 0.08, green: 0.36, blue: 0.31)
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $draft.enabled) {
                    Label("启用外部工具", systemImage: "network")
                }
            } footer: {
                Text("启用后，还需在模型连接中允许使用工具。当前预设决定自动执行、先询问或关闭。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("固定接口地址").font(.subheadline.weight(.medium))
                    TextField("https://api.example.com/search", text: $draft.url)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("固定接口地址")
                        .onChange(of: draft.url) { _ in secret = "" }
                }
                .padding(.vertical, 5)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bearer 密钥（可选）").font(.subheadline.weight(.medium))
                    SecureField(tool.config.requiresBearer && !clearKey ? "留空保留原密钥" : "仅填写密钥本身",
                                text: $secret)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .privacySensitive()
                        .disabled(clearKey)
                        .accessibilityLabel("外部工具密钥")
                    if tool.config.requiresBearer {
                        Toggle("保存时移除原密钥", isOn: $clearKey)
                            .font(.subheadline)
                            .onChange(of: clearKey) { value in if value { secret = "" } }
                    }
                }
                .padding(.vertical, 5)
            } footer: {
                Text("仅支持 HTTPS，禁止跳转。密钥单独保存在本机钥匙串并绑定完整地址。请勿在地址内填写凭据。")
            }

            Section {
                TextField("例如，按地名查找我的场景资料", text: $draft.description, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("工具用途")
            } footer: {
                Text("这段说明会发给模型。请写清适用场景及输入要求，不要放入密钥或其他私密资料。")
            }

            Section {
                LabeledContent("请求方式", value: "POST · JSON")
                Text(#"{"text":"模型提供的文本"}"#)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                Text("实际发送的数据")
            } footer: {
                Text("工具只接收一个 text 参数。返回内容以 UTF-8 文本交给模型，最多 256 KiB。保存不会发出请求。取消、断网或服务报错时，远端仍可能已执行，请先核对结果。")
            }

            if !tool.config.url.isEmpty || tool.config.requiresBearer {
                Section {
                    Button("移除外部工具设置", role: .destructive) { resetDialog = true }
                }
            }
        }
        .navigationTitle("自定义外部工具")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background((scheme == .dark ? Color(red: 0.054, green: 0.087, blue: 0.086)
                                      : Color(red: 0.977, green: 0.972, blue: 0.951)).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存") { save(reset: false) }.fontWeight(.semibold)
            }
        }
        .onAppear {
            if !loaded { draft = tool.config; loaded = true }
        }
        .confirmationDialog("同时移除地址、用途说明和已存密钥？", isPresented: $resetDialog, titleVisibility: .visible) {
            Button("移除设置", role: .destructive) { save(reset: true) }
            Button("取消", role: .cancel) {}
        }
        .alert("未能保存", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func save(reset: Bool) {
        do {
            try tool.save(reset ? ExternalConfig() : draft, replacement: reset ? "" : secret,
                          clear: reset || clearKey)
            secret = ""
            dismiss()
        } catch {
            issue = (error as? ExternalToolError)?.errorDescription ?? "请检查工具设置。"
        }
    }
}
