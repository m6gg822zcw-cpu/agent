import Foundation
import XCTest
@testable import Wujie

final class PresetImportTests: XCTestCase {
    private let tavo = """
        {"prompts":[{"identifier":"head","role":"system","content":"欢迎，旅人"}],
         "prompt_order":[{"character_id":42,"order":[{"identifier":"head","enabled":true}]}]}
        """

    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func messages(_ profile: Recipe) throws -> [[String: String]] {
        let chat = Conversation(profile: profile.id, messages: [ChatLine(role: "user", text: "上条消息")])
        let turn = try TurnBuilder.assemble(recipe: profile, settings: ProfileSettings(), chat: chat,
                                            current: ChatLine(role: "user", text: "当前消息"),
                                            memories: [], model: "local-test", stream: false, toolNames: [])
        return try XCTUnwrap(JSONIO.object(turn.request)["messages"] as? [[String: String]])
    }

    @MainActor
    func testUnknownExtensionAndUTF16RoundTripThroughStore() async throws {
        let root = try workspace()
        let directory = root.appendingPathComponent("saved")
        let source = root.appendingPathComponent("星夜.unknownpreset")
        let original = try XCTUnwrap(tavo.data(using: .utf16))
        try original.write(to: source)
        let store = ProfileStore(loadImports: false, directory: directory)
        let id = try await store.importDocument(source)
        let profile = try XCTUnwrap(store.recipe(id))
        XCTAssertEqual(profile.originalID, "external")
        XCTAssertTrue(profile.hasSource)
        XCTAssertTrue(profile.label.contains("星夜"))
        XCTAssertEqual(try messages(profile), [
            ["role": "system", "content": "欢迎，旅人"],
            ["role": "user", "content": "上条消息"],
            ["role": "user", "content": "当前消息"]
        ])
        XCTAssertEqual(profile.bases["web_search"], store.recipe("blank")?.bases["web_search"])
        XCTAssertTrue(try XCTUnwrap(String(data: profile.source, encoding: .utf8)).contains("欢迎，旅人"))
        XCTAssertEqual(try Data(contentsOf: source), original)

        let reopened = ProfileStore(directory: directory)
        XCTAssertEqual(reopened.recipe(id)?.source, profile.source)
        try reopened.remove(id)
        XCTAssertNil(reopened.recipe(id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    @MainActor
    func testNoExtensionAndBOMKeepPackageSelectionAndPermissions() async throws {
        let root = try workspace()
        let store = ProfileStore(loadImports: false, directory: root.appendingPathComponent("saved"))
        let blank = try XCTUnwrap(store.recipe("blank"))
        var source = try JSONIO.object(blank.source)
        source["activeProfile"] = "roleplay"
        let input = root.appendingPathComponent("无后缀")
        var bytes = Data([0xef, 0xbb, 0xbf])
        bytes.append(try JSONIO.encode(source))
        try bytes.write(to: input)
        let previousCount = store.recipes.count
        let selected = try await store.importDocument(input)
        XCTAssertEqual(store.recipes.count, previousCount + 2)
        XCTAssertEqual(store.recipe(selected)?.originalID, "roleplay")
        XCTAssertEqual(store.recipe(selected)?.bases, store.recipe("roleplay")?.bases)
        XCTAssertTrue(store.recipe(selected)?.source.first == 0x7b)
    }

    @MainActor
    func testPasteAndBothUTF16ByteOrders() async throws {
        let store = ProfileStore(loadImports: false, directory: try workspace())
        let blank = try XCTUnwrap(store.recipe("blank"))
        let id = try await store.importText("\u{feff}" + tavo)
        XCTAssertTrue(try XCTUnwrap(store.recipe(id)).hasSource)
        for encoding in [String.Encoding.utf16BigEndian, .utf16LittleEndian] {
            let bytes = try XCTUnwrap(tavo.data(using: encoding))
            let batch = try PresetImport.prepare(bytes, name: "临时", id: "demo", blank: blank)
            XCTAssertEqual(batch.selectedID, "demo/external")
        }
    }

    @MainActor
    func testTavoUsesActiveGroupAndKeepsExplicitHistoryPosition() async throws {
        let input = """
        {"prompts":[{"identifier":"tail","role":"system","content":"尾注"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":0,"order":[]},
                         {"character_id":1,"order":[{"identifier":"chatHistory","enabled":true},
                                                    {"identifier":"tail","enabled":true}]}]}
        """
        let store = ProfileStore(loadImports: false, directory: try workspace())
        let id = try await store.importText(input)
        let profile = try XCTUnwrap(store.recipe(id))
        XCTAssertEqual(try messages(profile).compactMap { $0["content"] }, ["上条消息", "当前消息", "尾注"])
    }

    @MainActor
    func testTavoMissingOnlyHistoryDefinitionOrOrder() async throws {
        let store = ProfileStore(loadImports: false, directory: try workspace())
        for input in [
            #"{"prompts":[],"prompt_order":[{"character_id":1,"order":[{"identifier":"chatHistory","enabled":true}]}]}"#,
            #"{"prompts":[{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":1,"order":[]}]}"#
        ] {
            let id = try await store.importText(input)
            let profile = try XCTUnwrap(store.recipe(id))
            XCTAssertEqual(try messages(profile).compactMap { $0["content"] }, ["上条消息", "当前消息"])
        }
    }

    @MainActor
    func testTavoDoesNotOverrideDisabledHistory() async throws {
        let directory = try workspace()
        let store = ProfileStore(loadImports: false, directory: directory)
        let original = store.recipes.map(\.id)
        for input in [
            #"{"prompts":[],"prompt_order":[{"character_id":1,"order":[{"identifier":"chatHistory","enabled":false}]}]}"#,
            #"{"prompts":[{"identifier":"chatHistory","marker":true,"enabled":false}],"prompt_order":[{"character_id":1,"order":[]}]}"#
        ] {
            do {
                _ = try await store.importText(input)
                XCTFail("An explicitly disabled history was overwritten")
            } catch let error as UserProblem {
                XCTAssertTrue(error.message.contains("关闭"))
                XCTAssertTrue(error.message.contains("chatHistory"))
            }
        }
        XCTAssertEqual(store.recipes.map(\.id), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @MainActor
    func testInvalidFilesDoNotModifyStoreOrCreateSavedCopies() async throws {
        let root = try workspace()
        let directory = root.appendingPathComponent("saved")
        let store = ProfileStore(loadImports: false, directory: directory)
        let original = store.recipes.map(\.id)
        for bad in ["", "{}", "{", "[]", "{\"prompts\":[]}", "PK\u{03}\u{04}"] {
            let source = root.appendingPathComponent("invalid.txt")
            try Data(bad.utf8).write(to: source)
            do {
                _ = try await store.importDocument(source)
                XCTFail("The store accepted malformed content")
            } catch let error as UserProblem {
                XCTAssertFalse(error.message.isEmpty)
            }
        }
        do {
            _ = try await store.importDocument(root)
            XCTFail("The store accepted a directory")
        } catch let error as UserProblem {
            XCTAssertTrue(error.message.contains("文件夹"))
        }
        XCTAssertEqual(store.recipes.map(\.id), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
