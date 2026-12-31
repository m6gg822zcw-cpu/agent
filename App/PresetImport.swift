import Foundation

/// The picker, Open In and pasted text all go through one validator and one atomic save.
enum PresetImport {
    enum Input: Sendable {
        case document(URL)
        case text(String)
    }

    struct Batch: Sendable {
        let recipes: [Recipe]
        let selectedID: String
    }

    static func save(_ input: Input, blank: Recipe?, directory: URL) async throws -> Batch {
        // File coordination may wait for an iCloud download. Keep it off the main actor
        // and off Swift's cooperative executor, including the actual read and JSON parse.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let data: Data
                    let name: String
                    switch input {
                    case .document(let url):
                        data = try readDocument(url)
                        name = url.deletingPathExtension().lastPathComponent
                    case .text(let text):
                        data = Data(text.utf8)
                        name = "粘贴的预设"
                    }
                    let id = UUID().uuidString
                    let batch = try prepare(data, name: name, id: id, blank: blank)
                    let destination = directory.appendingPathComponent(id + ".json")
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try batch.recipes[0].source.write(to: destination, options: [.atomic, .completeFileProtection])
                    } catch {
                        throw UserProblem("无法保存预设。请检查设备的可用空间并重试。")
                    }
                    return batch
                })
            }
        }
    }

    private static func readDocument(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw UserProblem("请从「文件」中选择本地或云盘里的预设。") }
        do {
            #if canImport(Darwin)
            // Copies from UIDocumentPicker may already be in our own sandbox and
            // return false here. Open In URLs can require scoped access instead.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            if values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus == .notDownloaded {
                do {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                } catch {
                    throw UserProblem("iCloud 下载未能开始。请检查网络，在「文件」中先下载这份预设，或直接粘贴 JSON。")
                }
            }
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var issue: NSError?
            var result: Result<Data, Error>?
            coordinator.coordinate(readingItemAt: url, options: [], error: &issue) { coordinated in
                result = Result { try read(coordinated) }
            }
            if let issue { throw issue }
            guard let result else { throw UserProblem("文件暂不可用。请先在「文件」中下载，再重新选择。") }
            return try result.get()
            #else
            return try read(url)
            #endif
        } catch let problem as UserProblem {
            throw problem
        } catch {
            throw UserProblem("读取失败。请将文件下载或复制到「我的 iPhone」后重试，也可直接粘贴 JSON。")
        }
    }

    private static func read(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        guard values.isDirectory != true else { throw UserProblem("选中的是文件夹。请打开它并选择预设文件。") }
        guard values.isRegularFile != false else { throw UserProblem("请选择包含 JSON 的普通文件。") }
        // Accept unknown extensions, but reject unrelated large binary files before
        // loading them. UTF-16/32 and UTF-8 byte order marks are valid JSON prefixes.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 8192), !chunk.isEmpty {
            data.append(chunk)
            if let value = chunk.first(where: { ![0, 9, 10, 13, 32, 0xef, 0xbb, 0xbf, 0xfe, 0xff].contains($0) }) {
                guard value == 0x7b else {
                    throw UserProblem("预设应是 JSON 对象。压缩包请先解压，再选择其中的预设文件。")
                }
                if let rest = try handle.readToEnd() { data.append(rest) }
                break
            }
        }
        return data
    }

    static func prepare(_ data: Data, name: String, id: String, blank: Recipe?) throws -> Batch {
        guard !data.isEmpty else { throw UserProblem("内容为空。请选择有内容的预设，或粘贴完整 JSON。") }
        var raw: Fields
        do {
            // Foundation detects UTF-8 (including BOM) and UTF-16 LE/BE. Encoding
            // once below ensures the saved file and engine input are always UTF-8.
            raw = try JSONIO.object(data)
        } catch let error as UserProblem {
            throw error
        } catch {
            throw UserProblem("无法解析 JSON。请检查内容是否完整，并使用 UTF-8 或 UTF-16 编码。")
        }
        if raw["schema"] as? String != "wujie.presets/1.1", raw["prompts"] is [Fields] {
            guard let blank, let profiles = try JSONIO.object(blank.source)["profiles"] as? [String: Fields],
                  var profile = profiles["blank"],
                  let slot = (profile["history"] as? Fields)?["slot"] as? String else {
                throw UserProblem("缺少空白模板或聊天历史位置。")
            }
            let group = try prepareHistory(in: &raw, slot: slot)
            profile["source"] = "external"
            profile["orderId"] = group
            profile["styleCandidates"] = [String]()
            profile["styleChoice"] = NSNull()
            profile["overrides"] = Fields()
            profile["label"] = name
            raw = ["schema": "wujie.presets/1.1", "activeProfile": "external",
                   "profiles": ["external": profile], "sources": ["external": raw]]
        }
        let canonical = try JSONIO.encode(raw)
        let recipes = try decode(canonical, prefix: id + "/", blank: blank)
        let selected = recipes.first { $0.originalID == raw["activeProfile"] as? String } ?? recipes[0]
        return Batch(recipes: recipes, selectedID: selected.id)
    }

    // Tavo exports may omit the history marker or its row. Only normalize our
    // private copy. The engine requires one enabled history row for the user turn.
    private static func prepareHistory(in source: inout Fields, slot: String) throws -> Any {
        guard var prompts = source["prompts"] as? [Fields],
              var groups = source["prompt_order"] as? [Fields] else {
            throw UserProblem("Tavo 预设缺少 prompt_order。请导出包含提示词顺序的完整 JSON。")
        }
        func isHistory(_ row: Fields) -> Bool { row["identifier"] as? String == slot }
        let candidates = groups.indices.filter { index in
            let group = groups[index]
            return group["character_id"] != nil && !(group["character_id"] is NSNull) && group["order"] is [Fields]
        }
        // Prefer an explicitly active group. If any group records a disabled
        // history, do not silently fall back to one where history is absent.
        let withHistory = candidates.filter { index in
            (groups[index]["order"] as? [Fields])?.contains(where: isHistory) == true
        }
        let active = withHistory.first { index in
            (groups[index]["order"] as? [Fields])?.contains {
                isHistory($0) && $0["enabled"] as? Bool == true
            } == true
        }
        guard let index = active ?? withHistory.first ?? candidates.first,
              let groupID = groups[index]["character_id"] as? NSObject,
              var order = groups[index]["order"] as? [Fields] else {
            throw UserProblem("Tavo 预设缺少可用的 prompt_order。请导出包含提示词顺序的完整 JSON。")
        }
        guard groups.filter({ groupID.isEqual($0["character_id"]) }).count == 1 else {
            throw UserProblem("Tavo 预设有重复的顺序表编号。请保留一份要使用的顺序表后重试。")
        }
        let definitions = prompts.filter(isHistory)
        let rows = order.filter(isHistory)
        guard definitions.count <= 1, rows.count <= 1 else {
            throw UserProblem("Tavo 预设存在重复的聊天历史槽。请只保留一个 \(slot)。")
        }
        guard definitions.first?["enabled"] as? Bool != false, rows.first?["enabled"] as? Bool != false else {
            throw UserProblem("此 Tavo 预设明确关闭了聊天历史槽（\(slot)），无法传入当前消息。请在原预设中开启后再导入。")
        }
        if let definition = definitions.first {
            guard definition["marker"] as? Bool == true else {
                throw UserProblem("Tavo 预设中的 \(slot) 没有标记为聊天历史槽。请检查后重试。")
            }
        } else {
            prompts.append(["identifier": slot, "marker": true])
            source["prompts"] = prompts
        }
        if rows.isEmpty {
            order.append(["identifier": slot, "enabled": true])
            groups[index]["order"] = order
            source["prompt_order"] = groups
        } else if rows[0]["enabled"] as? Bool != true {
            throw UserProblem("Tavo 预设中聊天历史槽的 enabled 必须为布尔值。")
        }
        return groupID
    }

    static func decode(_ data: Data, prefix: String, blank: Recipe?) throws -> [Recipe] {
        let root = try JSONIO.object(data)
        guard root["schema"] as? String == "wujie.presets/1.1",
              let profiles = root["profiles"] as? [String: Fields], !profiles.isEmpty else {
            throw UserProblem("文件是 JSON，但格式不匹配。请选择无界 1.1 预设，或含 prompts 和 prompt_order 的 Tavo 预设。")
        }
        return try profiles.keys.sorted().map { key in
            guard let p = profiles[key], let tools = p["tools"] as? Fields, let memory = p["memory"] as? Fields,
                  p["history"] is Fields else { throw UserProblem("配置缺少工具、历史或记忆部分。") }
            let source = p["source"] as? String
            let all = (root["sources"] as? [String: Fields])?[source ?? ""]?["prompts"] as? [Fields] ?? []
            let styles: [(id: String, title: String)] = (p["styleCandidates"] as? [String] ?? []).map { sid in
                let name = all.first { ($0["identifier"] as? String) == sid }?["name"] as? String ?? sid
                return (id: sid, title: name)
            }
            let label = p["label"] as? String ?? key
            var modes = tools["overrides"] as? [String: String] ?? [:]
            if modes["external_api"] == nil, tools["default"] as? String == "auto", !prefix.isEmpty {
                modes["external_api"] = blank?.bases["external_api"]
            }
            return Recipe(id: prefix + key, label: prefix.isEmpty ? label : "导入 · " + label,
                          styles: styles, source: data, originalID: key, hasSource: source != nil,
                          baseReads: memory["read"] as? Bool ?? false, bases: modes,
                          baseDefault: tools["default"] as? String ?? "off")
        }
    }
}
