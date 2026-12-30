import Foundation
import Combine
import WujiePreset

@MainActor
protocol ModelService: AnyObject {
    var active: ModelEndpoint? { get }
    func complete(endpoint: ModelEndpoint, body: Data,
                  onText: @escaping @MainActor (String) -> Void) async throws -> ModelAnswer
}
extension Connections: ModelService {}

@MainActor
protocol RemoteAction: AnyObject {
    var config: ExternalConfig { get }
    func invoke(text: String, expected: ExternalConfig) async throws -> String
}
extension ExternalTool: RemoteAction {}

@MainActor
final class RunController: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var stage = "就绪"
    @Published private(set) var logs: [String] = []
    @Published private(set) var preview = ""
    @Published private(set) var streamText = ""
    @Published var issue: String?
    @Published var confirmation: String?
    @Published private(set) var retryText: String?
    @Published private(set) var sessionID: UUID?

    private var sentExternal = false
    func clearIfNeeded(for id: UUID) {
        guard !busy, sessionID != id else { return }
        stage="就绪"; logs=[]; preview=""; streamText=""; issue=nil
        retryText=nil; sessionID=nil; sentExternal=false
    }

    private var work: Task<Void, Never>?
    private var waiting: CheckedContinuation<Bool, Never>?

    func cancel() {
        guard busy else { return }
        work?.cancel()
        decide(false)
        stage = "正在停止"
    }

    func decide(_ allow: Bool) {
        let pending = waiting
        waiting = nil
        confirmation = nil
        pending?.resume(returning: allow)
    }

    private func ask(_ invocation: LocalInvocation, destination: String?) async throws -> Bool {
        try Task.checkCancellation()
        let allowed = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            waiting = reply
            confirmation = (destination.map { "目标主机  \($0)\n\n" } ?? "") + invocation.question
        }
        try Task.checkCancellation()
        return allowed
    }

    private func record(_ detail: String) {
        stage = detail
        logs.append(detail)
    }

    func send(_ text: String, archive: Archive, profiles: ProfileStore,
              connections: any ModelService, external: (any RemoteAction)? = nil, previewOnly: Bool = false) {
        guard !busy else { return }
        let chat = archive.current
        let endpoint = connections.active
        let fixedExternal = external?.config
        stage = "就绪"
        issue = nil
        preview = ""
        logs = []
        streamText = ""
        retryText = nil
        sessionID = chat.id
        sentExternal = false
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            issue = "请先输入消息，再发送或预览。"
            return
        }
        guard let recipe = profiles.recipe(chat.profile) else {
            if !previewOnly { retryText = text }
            issue = "原预设无法使用，请重新选择。"
            return
        }
        let settings = profiles.options(chat.profile)
        let reads = settings.readMemory ?? recipe.baseReads
        let automatic = archive.autoMemory
        var user = ChatLine(role: "user", text: text, draft: true)
        if let pending = chat.messages.last, pending.draft, pending.role == "user" {
            user.id = pending.id
        }
        if !previewOnly {
            guard endpoint != nil else {
                retryText = text
                issue = "请先在「连接」中选择一个模型，或仅预览本轮请求。"
                return
            }
            if chat.messages.last?.id == user.id { archive.update(user, in: chat.id) }
            else { archive.append(user, to: chat.id) }
            guard !archive.isReadOnly, archive.current.messages.last == user else {
                retryText = text
                issue = "未能暂存输入，请先检查本地存档。"
                return
            }
        }
        let snapshot = archive.current
        let current = user
        busy = true
        record(previewOnly ? "组装预览" : "组装本轮请求")
        work = Task { @MainActor in
            defer {
                decide(false)
                work = nil
                busy = false
            }
            do {
                try Task.checkCancellation()
                let records = reads ? archive.records(for: chat.id, query: text, includeAll: settings.includeAllMemories == true) : []
                let assembly = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let source = try JSONIO.object(recipe.source)
                    let profiles = source["profiles"] as? [String: Fields]
                    let memory = profiles?[recipe.originalID]?["memory"] as? Fields
                    let writes = automatic && memory?["write"] as? String == "onCommit"
                    let names = Toolbox.entries.map { $0.0 }.filter { name in
                        (endpoint?.toolsEnabled ?? true) &&
                            (name != "external_api" || fixedExternal?.enabled == true) &&
                            (name != "memory_search" || reads) &&
                            (name != "memory_save" || writes)
                    }
                    return try TurnBuilder.assemble(
                        recipe: recipe, settings: settings, chat: chat, current: current,
                        memories: records, model: endpoint?.model ?? "PREVIEW_MODEL",
                        stream: endpoint?.stream ?? true, toolNames: names, externalDescription: fixedExternal?.description
                    )
                }
                let turn = try await withTaskCancellationHandler(operation: {
                    try await assembly.value
                }, onCancel: { assembly.cancel() })
                try Task.checkCancellation()
                let audit = try JSONIO.object(turn.audit)
                guard archive.selectedID == chat.id else { throw CancellationError() }
                if previewOnly {
                    preview = try RequestViewText.build(audit: audit, request: turn.request, number: 1)
                    record(endpoint == nil ? "已预览 · 模型待选择" : "已预览 · 未发送")
                    return
                }
                guard let endpoint else { throw UserProblem("连接已移除。") }
                let policy = try JSONIO.object(turn.policy)
                let allowSave = automatic && policy["memoryWrite"] as? String == "onCommit"
                let state = RuntimeContext(
                    snapshot: snapshot, endpoint: endpoint, settings: settings, reads: reads,
                    writes: allowSave, archive: archive, profiles: profiles, connections: connections,
                    external: external, externalConfig: fixedExternal
                )
                let result = try await perform(turn, audit: audit, context: state)
                try state.validate()
                var committedUser = current
                committedUser.draft = false
                let assistant = ChatLine(role: "assistant", text: result.reply)
                guard archive.commitTurn(user: committedUser, assistant: assistant,
                                         memories: result.memories, in: chat.id) else {
                    throw UserProblem("生成已完成，但本地存档写入失败，未提交本轮记忆。")
                }
                streamText = ""
                if !result.memories.isEmpty { logs.append("本轮记忆已提交") }
                record("已完成")
            } catch {
                if !previewOnly && archive.selectedID == chat.id { retryText = text }
                if archive.selectedID != chat.id { preview = ""; streamText = "" }
                if error is CancellationError || Task.isCancelled {
                    record("已停止")
                } else {
                    if let error = error as? UserProblem { issue = error.message }
                    else if let error = error as? ModelAPIError { issue = error.errorDescription }
                    else if error is PresetAssembler.AssemblyError {
                        issue = "预设组装失败。请检查历史槽位、条目顺序、文风及工具配置。"
                    } else {
                        issue = "未能完成本轮，请检查预设和模型返回格式。"
                    }
                    record("未完成")
                }
                if sentExternal {
                    let warning="本轮已请求外部工具，停止本机任务无法撤回已发送的操作。再次发送前请核对外部记录。"
                    logs.append(warning)
                    issue=[issue,warning].compactMap{$0}.joined(separator:" ")
                }
            }
        }
    }

    private func perform(_ turn: PreparedTurn, audit: Fields, context: RuntimeContext)
        async throws -> (reply: String, memories: [String]) {
        var request = turn.request
        var counters = RunCounts()
        var receipts = [String: String]()
        var callIDs = Set<String>()
        var writes = [String]()
        while true {
            try context.validate()
            preview = try RequestViewText.build(audit: audit, request: request, number: counters.models + 1)
            try counters.requireReady(policy: turn.policy)
            counters.models += 1
            streamText = ""
            record("模型请求 · 第 \(counters.models) 次")
            let answer = try await context.connections.complete(endpoint: context.endpoint, body: request) { [weak self] delta in
                guard !Task.isCancelled, context.archive.selectedID == context.snapshot.id else { return }
                self?.streamText += delta
            }
            try context.validate()
            if answer.finishReason == "length" {
                throw UserProblem("输出达到模型或预设的长度上限。已保留本次片段，尚未写入正式历史。")
            }
            if answer.calls.isEmpty {
                guard !answer.text.isEmpty else { throw ModelAPIError.empty }
                return (answer.text, writes)
            }
            var body = try JSONIO.object(request)
            guard var messages = body["messages"] as? [Fields] else { throw ModelAPIError.invalidBody }
            let advertised = Set((body["tools"] as? [Fields] ?? []).compactMap {
                ($0["function"] as? Fields)?["name"] as? String
            })
            let invocations = try answer.calls.map { call -> LocalInvocation in
                guard advertised.contains(call.name), callIDs.insert(call.id).inserted else {
                    throw UserProblem("模型返回了未开放的工具或重复调用编号，本轮已停止。")
                }
                return try LocalInvocation(call: call)
            }
            guard invocations.contains(where: { receipts[$0.signature] == nil }) else {
                throw UserProblem("模型重复请求已处理的同一组工具，本轮已停止，未重复执行。")
            }
            messages.append(["role": "assistant", "content": answer.text,
                             "tool_calls": invocations.map { $0.wireCall }])
            for invocation in invocations {
                try context.validate()
                let key = invocation.signature
                let prior = receipts[key]
                var decision = try counters.plan(turn.policy, invocation: invocation, reuse: prior != nil)
                var denied = false
                if decision == "ask" {
                    record("等待确认 · " + invocation.label)
                    let host = invocation.call.name == "external_api" ? context.externalConfig.flatMap { URL(string:$0.url)?.host } : nil
                    let allowed = try await ask(invocation, destination: host)
                    try context.validate()
                    if allowed {
                        decision = try counters.plan(turn.policy, invocation: invocation, confirmed: true)
                    } else {
                        denied = true
                    }
                }
                let result: String
                if denied {
                    result = "用户拒绝了本次调用，未执行。"
                    record("已拒绝 · " + invocation.label)
                } else if decision == "reuse", let prior {
                    result = prior
                    record("复用本轮结果 · " + invocation.label)
                } else {
                    try counters.check(decision)
                    counters.tools += 1
                    if invocation.call.name == "external_api" {
                        guard let tool=context.external, let config=context.externalConfig, config.enabled,
                              tool.config == config else { throw ModelAPIError.toolsOff }
                        record("调用外部 API · 仅发送本次工具输入")
                        do {
                            sentExternal = true
                            result = try await tool.invoke(text:invocation.text, expected:config)
                        } catch {
                            logs.append("外部执行结果待核实，重试前请检查服务端记录。")
                            try Task.checkCancellation()
                            if let toolError = error as? ExternalToolError { throw UserProblem(toolError.localizedDescription) }
                            throw UserProblem("外部 API 未返回有效结果。操作可能已在服务端执行，请核对后再重试。")
                        }
                        try context.validate()
                    } else {
                        result = try context.execute(invocation, writes: &writes)
                    }
                    record("工具 · " + invocation.label + (invocation.call.name == "memory_save" ? "（等待提交）" : ""))
                }
                receipts[key] = result
                messages.append(["role": "tool", "tool_call_id": invocation.call.id, "content": result])
            }
            body["messages"] = messages
            request = try JSONIO.encode(body)
        }
    }
}

private struct RunCounts {
    var models = 0
    var tools = 0

    func plan(_ policy: Data, invocation: LocalInvocation? = nil, confirmed: Bool = false,
              reuse: Bool = false) throws -> String {
        let facts: Fields = [
            "kind": invocation == nil ? "model" : "tool", "name": invocation?.call.name ?? "",
            "modelCalls": models, "toolCalls": tools, "confirmed": confirmed,
            "cancelled": Task.isCancelled, "receipt": reuse ? "completed" : "new"
        ]
        return try PresetAssembler.plan(policy: policy, facts: JSONIO.encode(facts))
    }

    func requireReady(policy: Data) throws {
        try check(plan(policy))
    }

    func check(_ decision: String) throws {
        switch decision {
        case "ready": return
        case "cancelled": throw CancellationError()
        case "toolBudget": throw UserProblem("已用完预设允许的工具调用次数。")
        case "modelBudget": throw UserProblem("已用完预设允许的模型调用次数。")
        case "costCheck": throw UserProblem("当前连接没有可核实的计价信息，无法按预设预算执行。")
        default: throw UserProblem("当前预设或连接未允许这次调用。")
        }
    }
}

private struct LocalInvocation {
    let call: FunctionCall
    let text: String
    var label: String { Toolbox.label(call.name) }
    var signature: String { call.name + "\n" + text }
    var wireCall: Fields {
        ["id": call.id, "type": "function",
         "function": ["name": call.name, "arguments": call.arguments]]
    }
    var question: String {
        switch call.name {
        case "external_api": return "允许把以下输入发送到已连接的外部工具，并将返回内容交给当前模型吗？\n\n\(text)"
        case "current_time": return "允许把本机时间与时区返回给当前模型吗？"
        case "memory_search": return "允许检索并将本会话记忆和共享偏好提供给当前模型吗？\n\n查询：\(text)"
        case "memory_save": return "允许在本轮成功后将以下内容保存到当前会话吗？\n\n\(text)"
        default: return "允许统计下列文本的字数并返回给模型吗？\n\n\(text)"
        }
    }

    init(call: FunctionCall) throws {
        self.call = call
        guard let args = try? JSONIO.object(Data(call.arguments.utf8)) else { throw ModelAPIError.toolData }
        switch call.name {
        case "current_time":
            guard args.isEmpty else { throw ModelAPIError.toolData }
            text = ""
        case "memory_save", "memory_search", "text_count", "external_api":
            guard args.count == 1, let value = args["text"] as? String, !value.isEmpty else {
                throw ModelAPIError.toolData
            }
            text = ["text_count","external_api"].contains(call.name) ? value : value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ModelAPIError.toolData }
        default: throw ModelAPIError.toolData
        }
    }
}

@MainActor
private struct RuntimeContext {
    let snapshot: Conversation
    let endpoint: ModelEndpoint
    let settings: ProfileSettings
    let reads: Bool
    let writes: Bool
    let archive: Archive
    let profiles: ProfileStore
    let connections: any ModelService
    let external: (any RemoteAction)?
    let externalConfig: ExternalConfig?

    func validate() throws {
        try Task.checkCancellation()
        guard archive.selectedID == snapshot.id, archive.current == snapshot else { throw CancellationError() }
        guard !archive.isReadOnly else { throw UserProblem("本地存档暂时不可写。") }
        guard connections.active == endpoint, profiles.recipe(snapshot.profile) != nil,
              try JSONIO.encodeConfig(profiles.options(snapshot.profile)) == JSONIO.encodeConfig(settings),
              !writes || archive.autoMemory else {
            throw UserProblem("连接、预设或记忆权限已改变。请按新设置重新发送。")
        }
    }

    func execute(_ item: LocalInvocation, writes pending: inout [String]) throws -> String {
        switch item.call.name {
        case "current_time":
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = .current
            return formatter.string(from: Date()) + " · " + TimeZone.current.identifier
        case "text_count":
            let count = item.text.unicodeScalars.filter { !$0.properties.isWhitespace }.count
            return "去除空白后的 Unicode 码点数为 \(count)。"
        case "memory_search":
            guard reads else { throw ModelAPIError.toolsOff }
            let matches = archive.records(for: snapshot.id, query: item.text, includeAll: false)
            return String(decoding: try JSONIO.encode(["records": matches]), as: UTF8.self)
        case "memory_save":
            guard writes, archive.autoMemory else { throw ModelAPIError.toolsOff }
            // Archive.commitTurn deduplicates saved notes without disclosing whether
            // the text already exists when this profile only has permission to write.
            if !pending.contains(item.text) { pending.append(item.text) }
            return "已暂存，待本轮回复成功后与正文一起提交。"
        default: throw ModelAPIError.toolData
        }
    }
}

private extension JSONIO {
    static func encodeConfig(_ settings: ProfileSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(settings)
    }
}

private enum RequestViewText {
    static func build(audit: Fields, request: Data, number: Int) throws -> String {
        // Only the transport body and the compiler's provenance are presented.
        // Headers, keys, connection settings and internal tool policy never enter this object.
        let view: Fields = ["attempt": number, "audit": audit, "body": try JSONIO.object(request)]
        return JSONIO.pretty(view)
    }
}
