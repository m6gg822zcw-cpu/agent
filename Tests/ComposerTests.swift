import Foundation
import XCTest
@testable import Wujie

/// Runs the actual preset assembler without loading saved settings, initiating HTTP, or using a live account.
final class ComposerTests: XCTestCase {
    private func recipe(styled: Bool = false) throws -> Recipe {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Default", withExtension: "json"))
        var config = try JSONIO.object(Data(contentsOf: url))
        var profiles = try XCTUnwrap(config["profiles"] as? [String: Fields])
        var profile = try XCTUnwrap(profiles["blank"])
        if styled {
            // The source array and the enabled order differ deliberately.
            let definitions: [Fields] = [
                ["identifier": "tail", "role": "system", "content": "收尾"],
                ["identifier": "styleB", "role": "system", "content": "语气二"],
                ["identifier": "chatHistory", "marker": true],
                ["identifier": "ignored", "role": "system", "content": "不应出现"],
                ["identifier": "styleA", "role": "system", "content": "语气一"],
                ["identifier": "slot", "marker": true, "role": "system"]
            ]
            let order: [Fields] = ["slot", "styleA", "styleB", "ignored", "chatHistory", "tail"].map {
                ["identifier": $0, "enabled": $0 != "ignored"]
            }
            let group: Fields = ["character_id": 7, "order": order]
            let source: Fields = ["prompts": definitions, "prompt_order": [group]]
            config["sources"] = ["local": source]
            profile["source"] = "local"
            profile["orderId"] = 7
            profile["styleCandidates"] = ["styleA", "styleB"]
            profile["styleChoice"] = NSNull()
            profile["overrides"] = Fields()
            profiles["blank"] = profile
            config["profiles"] = profiles
        }
        return Recipe(id: "blank", label: "Demo", styles: [], source: try JSONIO.encode(config),
                      originalID: "blank", hasSource: styled, baseReads: true, bases: [:], baseDefault: "auto")
    }

    private func assemble(_ config: Recipe, settings: ProfileSettings = .init(),
                          history: [ChatLine] = [], current: ChatLine = ChatLine(role: "user", text: "测试"),
                          memories: [String] = [], tools: [String] = [], stream: Bool = true) throws -> PreparedTurn {
        let conversation = Conversation(profile: config.id, messages: history)
        return try TurnBuilder.assemble(recipe: config, settings: settings, chat: conversation,
                                        current: current, memories: memories, model: "local-fixture",
                                        stream: stream, toolNames: tools)
    }

    private func messages(_ turn: PreparedTurn) throws -> [[String: String]] {
        let request = try JSONIO.object(turn.request)
        return try XCTUnwrap(request["messages"] as? [[String: String]])
    }

    func testBlankPresetOnlySendsCurrentInput() throws {
        let turn = try assemble(recipe(), stream: false)
        let body = try JSONIO.object(turn.request)
        XCTAssertEqual(Set(body.keys), ["model", "messages", "stream"])
        XCTAssertEqual(body["model"] as? String, "local-fixture")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(try messages(turn), [["role": "user", "content": "测试"]])
    }

    func testPersonaMacrosAndMemoryCanBeEnabledIndependently() throws {
        let profile = try recipe()
        for usePersona in [false, true] {
            for useMemory in [false, true] {
                var settings = ProfileSettings()
                settings.user = "甲"
                settings.character = "乙"
                settings.persona = usePersona ? "{{char}}与{{user}}" : ""
                settings.readMemory = useMemory
                let turn = try assemble(profile, settings: settings, memories: ["记录一", "记录二"])
                var expected = [[String: String]]()
                var parts = [String]()
                if usePersona { parts.append("乙与甲") }
                if useMemory { parts.append("记录一\n记录二") }
                if !parts.isEmpty { expected.append(["role": "system", "content": parts.joined(separator: "\n\n")]) }
                expected.append(["role": "user", "content": "测试"])
                XCTAssertEqual(try messages(turn), expected)
                let counts = try XCTUnwrap(JSONIO.object(turn.audit)["counts"] as? Fields)
                XCTAssertEqual(counts["matchedMemories"] as? Int, useMemory ? 2 : 0)
            }
        }
    }

    func testHistorySkipsDraftsAndDeduplicatesByIdentityOnly() throws {
        let prior = ChatLine(role: "user", text: "好")
        let current = ChatLine(role: "user", text: "好")
        let history = [
            prior, prior, ChatLine(role: "assistant", text: "暂存", draft: true),
            ChatLine(role: "assistant", text: ""), ChatLine(role: "assistant", text: "已完成"), current
        ]
        let turn = try assemble(recipe(), history: history, current: current)
        XCTAssertEqual(try messages(turn), [
            ["role": "user", "content": "好"],
            ["role": "assistant", "content": "已完成"],
            ["role": "user", "content": "好"]
        ])
        let trace = try XCTUnwrap(JSONIO.object(turn.audit)["parts"] as? [Fields])
        XCTAssertEqual(trace.last?["id"] as? String, "@current/" + current.id.uuidString)
    }

    func testAutomaticAskAndDisabledToolsStaySeparateFromWireMessages() throws {
        var settings = ProfileSettings()
        settings.permissions = ["current_time": "auto", "text_count": "off"]
        settings.maxModels = 2
        settings.maxTools = 4
        let turn = try assemble(recipe(), settings: settings,
                                tools: ["current_time", "text_count", "memory_save", "unregistered"])
        let body = try JSONIO.object(turn.request)
        let tools = try XCTUnwrap(body["tools"] as? [Fields])
        let functions = try tools.map { try XCTUnwrap($0["function"] as? Fields) }
        XCTAssertEqual(functions.compactMap { $0["name"] as? String }, ["current_time", "memory_save"])
        XCTAssertTrue(tools.allSatisfy { $0["type"] as? String == "function" })
        let parameters = try XCTUnwrap(functions.last?["parameters"] as? Fields)
        XCTAssertEqual(parameters["required"] as? [String], ["text"])
        XCTAssertNil(body["policy"])
        XCTAssertNil(body["audit"])
        let policy = try JSONIO.object(turn.policy)
        let rules = try XCTUnwrap(policy["tools"] as? [[String: String]])
        XCTAssertEqual(rules, [
            ["name": "current_time", "mode": "auto"],
            ["name": "text_count", "mode": "off"],
            ["name": "memory_save", "mode": "ask"]
        ])
        let limits = try XCTUnwrap(policy["limits"] as? Fields)
        XCTAssertEqual(limits["modelCalls"] as? Int, 2)
        XCTAssertEqual(limits["toolCalls"] as? Int, 4)
    }

    func testNoToolsWhenConnectionIsDisabledOrEveryToolIsOff() throws {
        let config = try recipe()
        var settings = ProfileSettings()
        settings.permissions = ["current_time": "auto"]
        let disabled = try assemble(config, settings: settings, tools: [])
        XCTAssertNil(try JSONIO.object(disabled.request)["tools"])
        settings.permissions["current_time"] = "off"
        let allOff = try assemble(config, settings: settings, tools: ["current_time"])
        XCTAssertNil(try JSONIO.object(allOff.request)["tools"])
    }

    func testStyleSelectionRespectsSourceOrderAndHistorySlot() throws {
        let config = try recipe(styled: true)
        var options = ProfileSettings()
        options.user = "甲"
        options.slots = ["slot": "姓名为{{user}}"]
        let all = try assemble(config, settings: options)
        XCTAssertEqual(try messages(all).first?["content"], "姓名为甲\n\n语气一\n\n语气二")
        options.style = "styleB"
        let chosen = try assemble(config, settings: options)
        XCTAssertEqual(try messages(chosen), [
            ["role": "system", "content": "姓名为甲\n\n语气二"],
            ["role": "user", "content": "测试"],
            ["role": "system", "content": "收尾"]
        ])
        let skipped = try XCTUnwrap(JSONIO.object(chosen.audit)["skipped"] as? [[String: String]])
        XCTAssertEqual(skipped, [
            ["id": "styleA", "reason": "not_selected"],
            ["id": "ignored", "reason": "disabled"]
        ])
        // A per-turn override must not mutate the next request's source.
        options.style = nil
        XCTAssertEqual(try assemble(config, settings: options).request, all.request)
    }

    func testUnknownStyleFailsBeforeSending() throws {
        let config = try recipe(styled: true)
        var options = ProfileSettings()
        options.style = "not-a-style"
        XCTAssertThrowsError(try assemble(config, settings: options))
    }
}
