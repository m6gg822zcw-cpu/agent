import Foundation
import SQLite3
import XCTest
@testable import Wujie

final class ArchiveTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WujieArchive-" + UUID().uuidString, isDirectory: true)
    }

    // The old database is built independently of Archive's current schema.
    private func installLegacyArchive(at root: URL, chat: UUID, message: UUID, draft: Int = 1) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("conversations.sqlite3").path
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, profile TEXT NOT NULL);
        CREATE TABLE transcript (id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            role TEXT NOT NULL, body TEXT NOT NULL, draft INTEGER NOT NULL);
        CREATE INDEX transcript_owner ON transcript(owner);
        CREATE TABLE notes (id TEXT PRIMARY KEY, owner TEXT REFERENCES conversations(id) ON DELETE CASCADE,
            anchor TEXT REFERENCES transcript(id), body TEXT NOT NULL, pinned INTEGER NOT NULL, changed REAL NOT NULL);
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO conversations VALUES ('\(chat.uuidString)','旧对话','roleplay');
        INSERT INTO conversations VALUES ('\(UUID().uuidString)','另一个对话','blank');
        INSERT INTO transcript VALUES ('\(message.uuidString)','\(chat.uuidString)','user','渡口',\(draft));
        INSERT INTO notes VALUES ('\(UUID().uuidString)','\(chat.uuidString)','\(message.uuidString)','记得带伞',1,1234);
        INSERT INTO settings VALUES ('selected','\(chat.uuidString)');
        INSERT INTO settings VALUES ('autoMemory','0');
        PRAGMA user_version = 1;
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func scalar(_ root: URL, _ query: String) throws -> Int {
        let path = root.appendingPathComponent("conversations.sqlite3").path
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        XCTAssertEqual(sqlite3_prepare_v2(db, query, -1, &prepared, nil), SQLITE_OK)
        let statement = try XCTUnwrap(prepared)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return Int(sqlite3_column_int64(statement, 0))
    }

    func testV1UpgradePreservesDraftMemoryAndSelectionThenStoresSourcesAtomically() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = UUID(), message = UUID()
        try installLegacyArchive(at: root, chat: chat, message: message)
        try await MainActor.run {
            let archive = Archive(directory: root)
            XCTAssertNil(archive.storageError)
            XCTAssertEqual(archive.sessions.count, 2)
            XCTAssertEqual(archive.selectedID, chat)
            XCTAssertEqual(archive.current.profile, "roleplay")
            XCTAssertEqual(archive.current.title, "旧对话")
            XCTAssertFalse(archive.autoMemory)
            XCTAssertEqual(archive.notes.first?.anchor, message)
            XCTAssertEqual(archive.notes.first?.text, "记得带伞")
            XCTAssertEqual(archive.notes.first?.pinned, true)
            var user = try XCTUnwrap(archive.current.messages.last)
            XCTAssertEqual(user, ChatLine(id: message, role: "user", text: "渡口", draft: true))
            user.draft = false
            let sources = [
                WebSource(title: "甲", url: "https://example.org/1", snippet: "摘录\n带双引号 \"水\"", provider: "A"),
                WebSource(title: "乙", url: "https://example.org/2", snippet: "稍后开放", provider: "B")
            ]
            let assistant = ChatLine(role: "assistant", text: "渡口在东侧。", sources: sources)
            XCTAssertTrue(archive.commitTurn(user: user, assistant: assistant, memories: [], in: chat))
            let reopened = Archive(directory: root)
            XCTAssertEqual(reopened.current.messages, [user, assistant])
            XCTAssertEqual(reopened.current.messages.last?.text, "渡口在东侧。")
            XCTAssertEqual(reopened.current.messages.last?.sources, sources)
            XCTAssertEqual(reopened.notes.map(\.text), ["记得带伞"])
            XCTAssertFalse(reopened.autoMemory)
        }
        XCTAssertEqual(try scalar(root, "PRAGMA user_version"), 2)
        XCTAssertEqual(try scalar(root, "SELECT COUNT(*) FROM transcript WHERE body='渡口在东侧。'"), 1)
    }

    func testFailedMigrationDoesNotModifyLegacySchema() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installLegacyArchive(at: root, chat: UUID(), message: UUID(), draft: 7)
        await MainActor.run {
            let archive = Archive(directory: root)
            XCTAssertTrue(archive.isReadOnly)
            XCTAssertNotNil(archive.storageError)
        }
        XCTAssertEqual(try scalar(root, "PRAGMA user_version"), 1)
        XCTAssertEqual(try scalar(root, "SELECT COUNT(*) FROM pragma_table_info('transcript') WHERE name='sources'"), 0)
        XCTAssertEqual(try scalar(root, "SELECT COUNT(*) FROM transcript WHERE body='渡口'"), 1)
    }

    func testBranchCopiesSourcesIndependentlyAndDeletingChatRemovesThem() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try await MainActor.run {
            let archive = Archive(directory: root)
            let chat = archive.selectedID
            let link = WebSource(title: "渡口志", url: "https://example.org/view", snippet: "摘要", provider: "测试")
            let answer = ChatLine(role: "assistant", text: "正文", sources: [link])
            archive.append(answer, to: chat)
            archive.append(ChatLine(role: "assistant", text: "更晚的回答", sources: [link]), to: chat)
            archive.branch(at: answer.id)
            let branch = archive.selectedID
            archive.retryStorage()
            XCTAssertNotEqual(chat, branch)
            XCTAssertEqual(archive.current.messages.count, 1)
            var copy = try XCTUnwrap(archive.current.messages.last)
            XCTAssertNotEqual(copy.id, answer.id)
            XCTAssertEqual(copy.sources, [link])
            copy.sources = []
            archive.update(copy, in: branch)
            archive.retryStorage()
            XCTAssertEqual(archive.current.messages.last?.sources, [])
            archive.select(chat)
            XCTAssertEqual(archive.current.messages.first, answer)
            archive.deleteChat(chat)
            archive.retryStorage()
            XCTAssertNil(archive.storageError)
            XCTAssertEqual(archive.current.messages, [copy])
        }
        XCTAssertEqual(try scalar(root, "SELECT COUNT(*) FROM transcript WHERE sources != '[]'"), 0)
    }

    func testDecodeLegacyLineWithoutSources() throws {
        let id = UUID()
        let data = Data(#"{"id":"\#(id.uuidString)","role":"assistant","text":"一段原文","draft":false}"#.utf8)
        let line = try JSONDecoder().decode(ChatLine.self, from: data)
        XCTAssertEqual(line, ChatLine(id: id, role: "assistant", text: "一段原文"))
    }

    func testRestartDedupEditAndDelete() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try await MainActor.run {
            let firstID: UUID
            do {
                let archive = Archive(directory: root)
                XCTAssertNil(archive.storageError)
                archive.newChat(profile: "roleplay")
                firstID = archive.current.id
                archive.autoMemory = false
                let prompt = ChatLine(role: "user", text: "请听一下铃声")
                archive.append(prompt, to: firstID)
                archive.append(prompt, to: firstID)
                let another = ChatLine(role: "user", text: prompt.text)
                archive.append(another, to: firstID)
                var answer = ChatLine(role: "assistant", text: "滴", draft: true)
                archive.append(answer, to: firstID)
                answer.text = "滴，答。"
                answer.draft = false
                archive.update(answer, in: firstID)
                XCTAssertTrue(archive.remember("手动写入", in: firstID).hasPrefix("已保存"))
                _ = archive.remember(" 手动写入 ", in: firstID)
                XCTAssertEqual(archive.notes.count, 1)
            }
            let reopened = Archive(directory: root)
            XCTAssertNil(reopened.storageError)
            XCTAssertEqual(reopened.current.id, firstID)
            XCTAssertEqual(reopened.current.profile, "roleplay")
            XCTAssertEqual(reopened.current.messages.map(\.text), ["请听一下铃声", "请听一下铃声", "滴，答。"])
            XCTAssertEqual(reopened.current.messages.last?.draft, false)
            XCTAssertFalse(reopened.autoMemory)
            let note = try XCTUnwrap(reopened.notes.first)
            XCTAssertNil(reopened.saveMemory(id: note.id, text: "已修订", in: firstID, pinned: true))
            reopened.retryStorage()
            XCTAssertEqual(reopened.notes.first?.text, "已修订")
            XCTAssertEqual(reopened.notes.first?.pinned, true)
            reopened.deleteMemory(note.id)
            reopened.retryStorage()
            XCTAssertTrue(reopened.notes.isEmpty)
        }
    }

    func testBranchKeepsOnlyKnownRecordsAndSharedPreferences() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try await MainActor.run {
            let archive = Archive(directory: root)
            let untouched = archive.current.id
            archive.newChat(profile: "roleplay")
            let original = archive.current.id
            let fork = ChatLine(role: "user", text: "走进青渡站")
            archive.append(fork, to: original)
            _ = archive.remember("检票口关闭", in: original)
            XCTAssertNil(archive.saveMemory(text: "保留原话", in: nil, pinned: true))
            archive.append(ChatLine(role: "assistant", text: "广播响起"), to: original)
            _ = archive.remember("广播室在二楼", in: original)
            XCTAssertEqual(archive.records(for: original, query: "检票口"), ["保留原话", "检票口关闭"])
            XCTAssertEqual(archive.records(for: original, query: "检票口", includeAll: true), ["保留原话", "检票口关闭", "广播室在二楼"])
            archive.branch(at: fork.id)
            let child = archive.current.id
            XCTAssertNotEqual(child, original)
            XCTAssertEqual(archive.current.profile, "roleplay")
            XCTAssertEqual(archive.current.messages.map(\.text), [fork.text])
            XCTAssertEqual(archive.records(for: child, query: "", includeAll: true), ["保留原话", "检票口关闭"])
            XCTAssertEqual(archive.records(for: untouched, query: ""), ["保留原话"])
            let copied = try XCTUnwrap(archive.notes.first { $0.owner == child })
            XCTAssertEqual(copied.anchor, archive.current.messages.first?.id)
            archive.deleteMemory(copied.id)
            XCTAssertTrue(archive.records(for: original, query: "", includeAll: true).contains("检票口关闭"))
            archive.deleteChat(original)
            archive.retryStorage()
            XCTAssertNil(archive.storageError)
            XCTAssertEqual(archive.current.id, child)
            XCTAssertTrue(archive.notes.allSatisfy { $0.owner == nil })
            archive.deleteChat(untouched)
            archive.deleteChat(child)
            archive.retryStorage()
            XCTAssertEqual(archive.sessions.count, 1)
            XCTAssertTrue(archive.current.messages.isEmpty)
            XCTAssertEqual(archive.current.profile, "blank")
            XCTAssertEqual(archive.records(for: archive.current.id, query: ""), ["保留原话"])
        }
    }

    func testMemoryModesKeepScopeAndReturnOnlyRelevantOrPinnedByDefault() async {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        await MainActor.run {
            let db = Archive(directory: root)
            let initial = db.current.id
            XCTAssertNil(db.saveMemory(text: "另一局的钟", in: initial, pinned: true))
            db.newChat(profile: "blank")
            let here = db.current.id
            XCTAssertNil(db.saveMemory(text: "用中文", in: nil, pinned: true))
            XCTAssertNil(db.saveMemory(text: "短篇写作", in: nil, pinned: false))
            _ = db.remember("站台钟停了", in: here)
            _ = db.remember("不可见的纸条", in: here)
            _ = db.remember("railway information", in: here)
            XCTAssertEqual(db.records(for: here, query: "看一下站台钟"), ["用中文", "站台钟停了"])
            XCTAssertEqual(db.records(for: here, query: "钟"), ["用中文", "站台钟停了"])
            XCTAssertEqual(db.records(for: here, query: ""), ["用中文"])
            XCTAssertEqual(db.records(for: here, query: "。"), ["用中文"])
            XCTAssertEqual(db.records(for: here, query: "STATION"), ["用中文"])
            XCTAssertEqual(db.records(for: here, query: "RAILWAY"), ["用中文", "railway information"])
            XCTAssertEqual(db.records(for: here, query: "写作"), ["用中文", "短篇写作"])
            let visible = db.records(for: here, query: "钟", includeAll: true)
            XCTAssertEqual(Set(visible), ["用中文", "短篇写作", "站台钟停了", "不可见的纸条", "railway information"])
            XCTAssertEqual(db.records(for: here, query: "钟", includeAll: false), ["用中文", "站台钟停了"])
            XCTAssertTrue(db.records(for: UUID(), query: "钟", includeAll: true).isEmpty)
        }
    }

    func testCommitTurnIsAtomicAndKeepsTheCorrectBranchAnchor() async {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        await MainActor.run {
            let db = Archive(directory: root)
            let id = db.current.id
            var user = ChatLine(role: "user", text: "下车", draft: true)
            db.append(user, to: id)
            user.draft = false
            let answer = ChatLine(role: "assistant", text: "车站亮起一盏灯。")
            let stale = ChatLine(role: "user", text: "下车")
            XCTAssertFalse(db.commitTurn(user: stale, assistant: answer, memories: ["旧消息"], in: id))
            XCTAssertTrue(db.commitTurn(user: user, assistant: answer, memories: [" 窗口有灯 ", "窗口有灯", ""], in: id))
            XCTAssertFalse(db.commitTurn(user: user, assistant: answer, memories: ["重复"], in: id))
            db.retryStorage()
            XCTAssertNil(db.storageError)
            XCTAssertEqual(db.current.messages, [user, answer])
            XCTAssertEqual(db.notes.map(\.text), ["窗口有灯"])
            XCTAssertEqual(db.notes.first?.anchor, answer.id)
            db.branch(at: user.id)
            XCTAssertTrue(db.records(for: db.current.id, query: "", includeAll: true).isEmpty)
        }
    }

    func testFailedAssistantInsertRollsBackUserAndNotes() async {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        await MainActor.run {
            let db = Archive(directory: root)
            let id = db.current.id
            let pending = ChatLine(role: "user", text: "暂停", draft: true)
            db.append(pending, to: id)
            var user = pending
            user.draft = false
            let link = WebSource(title: "渡口志", url: "https://example.org/view", snippet: "摘要", provider: "测试")
            let answer = ChatLine(role: "assistant", text: "回复", sources: [link])
            // Cause a primary-key conflict only after the draft has been updated in SQL.
            let separate = Archive(directory: root)
            separate.newChat(profile: "blank")
            separate.append(answer, to: separate.current.id)
            XCTAssertFalse(db.commitTurn(user: user, assistant: answer, memories: ["不可落库"], in: id))
            XCTAssertNotNil(db.storageError)
            db.retryStorage()
            db.select(id)
            XCTAssertNil(db.storageError)
            XCTAssertEqual(db.current.messages, [pending])
            XCTAssertTrue(db.notes.isEmpty)
        }
    }

    func testCorruptArchiveIsNeverReplacedByEmptyChat() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("conversations.sqlite3")
        let original = Data("damaged archive".utf8)
        try original.write(to: file)
        await MainActor.run {
            let archive = Archive(directory: root)
            XCTAssertTrue(archive.isReadOnly)
            XCTAssertNotNil(archive.storageError)
            archive.newChat(profile: "roleplay")
            _ = archive.remember("不应保存", in: archive.current.id)
            XCTAssertTrue(archive.notes.isEmpty)
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
