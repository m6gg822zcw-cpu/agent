import Foundation
import XCTest
@testable import Wujie

final class ArchiveTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WujieArchive-" + UUID().uuidString, isDirectory: true)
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
            let answer = ChatLine(role: "assistant", text: "回复")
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
