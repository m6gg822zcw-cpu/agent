import Foundation
import Combine
import SQLite3

struct ChatLine: Identifiable, Codable, Equatable {
    var id: UUID
    var role: String
    var text: String
    var draft: Bool
    // Keep provenance out of the reply body, copied text, memories and future model requests.
    var sources: [WebSource]

    init(id: UUID = UUID(), role: String, text: String, draft: Bool = false, sources: [WebSource] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.draft = draft
        self.sources = sources
    }

    private enum CodingKeys: String, CodingKey { case id, role, text, draft, sources }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id),
                  role: try values.decode(String.self, forKey: .role),
                  text: try values.decode(String.self, forKey: .text),
                  draft: try values.decode(Bool.self, forKey: .draft),
                  sources: try values.decodeIfPresent([WebSource].self, forKey: .sources) ?? [])
    }

    fileprivate func sourceJSON() throws -> String {
        guard !sources.isEmpty else { return "[]" }
        return String(decoding: try JSONEncoder().encode(sources), as: UTF8.self)
    }
}

struct Conversation: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "新对话"
    var profile: String = "blank"
    var messages: [ChatLine] = []
}

struct ArchiveNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    // nil owner is reserved for explicitly shared personal preferences.
    var owner: UUID?
    var anchor: UUID?
    var pinned = false
    var changed = Date()
}

private struct ArchiveIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class ArchiveDatabase {
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL?) throws {
        let files = FileManager.default
        let root: URL
        if let directory {
            root = directory
        } else {
            root = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true).appendingPathComponent("Wujie", isDirectory: true)
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("conversations.sqlite3")
        var raw: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(file.path, &raw, flags, nil)
        guard result == SQLITE_OK, let raw else {
            sqlite3_close_v2(raw)
            throw ArchiveIssue("无法打开本地存档（SQLite \(result)）。")
        }
        self.db = raw
        sqlite3_busy_timeout(raw, 1200)
        try execute("PRAGMA foreign_keys = ON")
    }

    // Schema changes share the load transaction. A malformed legacy row rolls
    // back the upgrade, leaving the previous schema and data together.
    func prepareSchema() throws {
        let version = try rows("PRAGMA user_version").first?.first
        switch version {
        case "2": return
        case "0":
            try execute("CREATE TABLE conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, profile TEXT NOT NULL)")
            try execute("""
                CREATE TABLE transcript (
                    id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    role TEXT NOT NULL, body TEXT NOT NULL, draft INTEGER NOT NULL
                )
                """)
            try execute("CREATE INDEX transcript_owner ON transcript(owner)")
            try execute("""
                CREATE TABLE notes (
                    id TEXT PRIMARY KEY, owner TEXT REFERENCES conversations(id) ON DELETE CASCADE,
                    anchor TEXT REFERENCES transcript(id), body TEXT NOT NULL,
                    pinned INTEGER NOT NULL, changed REAL NOT NULL
                )
                """)
            try execute("CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            fallthrough
        case "1":
            try execute("ALTER TABLE transcript ADD COLUMN sources TEXT NOT NULL DEFAULT '[]'")
            try execute("PRAGMA user_version = 2")
        default:
            throw ArchiveIssue("无法读取这个版本的存档，请检查应用版本。")
        }
    }

    deinit { sqlite3_close_v2(db) }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, _ values: [String?] = [], requireOne: Bool = false) throws {
        _ = try rows(sql, values)
        if requireOne && sqlite3_changes(db) != 1 {
            throw ArchiveIssue("原记录已变化，未覆盖数据。")
        }
    }

    func rows(_ sql: String, _ values: [String?] = []) throws -> [[String]] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
        defer { sqlite3_finalize(prepared) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            if let value {
                guard let size = Int32(exactly: value.utf8.count) else { throw ArchiveIssue("记录超过数据库可写长度。") }
                let result = value.withCString { sqlite3_bind_text(prepared, index, $0, size, transient) }
                guard result == SQLITE_OK else { throw failure() }
            } else if sqlite3_bind_null(prepared, index) != SQLITE_OK { throw failure() }
        }
        var output: [[String]] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_DONE: return output
            case SQLITE_ROW:
                var row: [String] = []
                for i in 0..<sqlite3_column_count(prepared) {
                    if sqlite3_column_type(prepared, i) == SQLITE_NULL {
                        row.append("")
                    } else {
                        guard let p = sqlite3_column_text(prepared, i) else { throw failure() }
                        let buffer = UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(prepared, i)))
                        guard let value = String(bytes: buffer, encoding: .utf8) else {
                            throw ArchiveIssue("存档中有无法读取的文本。")
                        }
                        row.append(value)
                    }
                }
                output.append(row)
            default: throw failure()
            }
        }
    }

    private func failure() -> ArchiveIssue {
        ArchiveIssue("本地存档读写失败（SQLite \(sqlite3_extended_errcode(db))）。请检查设备空间与文件访问权限。")
    }

    func setting(_ key: String, _ value: String) throws {
        try execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    [key, value])
    }

    func insert(_ line: ChatLine, in id: UUID) throws {
        try execute("INSERT INTO transcript(id,owner,role,body,draft,sources) VALUES(?,?,?,?,?,?)",
                    [line.id.uuidString, id.uuidString, line.role, line.text, line.draft ? "1" : "0", line.sourceJSON()])
    }

    func insert(_ chat: Conversation) throws {
        try execute("INSERT INTO conversations(id,title,profile) VALUES(?,?,?)", [chat.id.uuidString, chat.title, chat.profile])
        for line in chat.messages { try insert(line, in: chat.id) }
        try setting("selected", chat.id.uuidString)
    }

    func saveNote(_ item: ArchiveNote, editing: Bool) throws {
        let values: [String?] = [item.owner?.uuidString, item.anchor?.uuidString, item.text,
                                 item.pinned ? "1" : "0", String(item.changed.timeIntervalSince1970), item.id.uuidString]
        if editing {
            try execute("UPDATE notes SET owner=?,anchor=?,body=?,pinned=?,changed=? WHERE id=?", values, requireOne: true)
        } else {
            try execute("INSERT INTO notes(owner,anchor,body,pinned,changed,id) VALUES(?,?,?,?,?,?)", values)
        }
    }
}

@MainActor
final class Archive: ObservableObject {
    @Published private(set) var sessions: [Conversation]
    @Published private(set) var selectedID: UUID
    @Published private(set) var notes: [ArchiveNote] = []
    @Published private(set) var storageError: String?
    @Published private var automatic = true
    private var store: ArchiveDatabase?
    private let directory: URL?

    var isReadOnly: Bool { store == nil || storageError != nil }
    var current: Conversation { sessions.first { $0.id == selectedID } ?? sessions[0] }
    var autoMemory: Bool {
        get { automatic }
        set {
            if newValue != automatic, commit({ try $0.setting("autoMemory", newValue ? "1" : "0") }) {
                automatic = newValue
            }
        }
    }

    init(directory: URL? = nil) {
        let starter = Conversation()
        self.directory = directory
        sessions = [starter]
        selectedID = starter.id
        retryStorage()
    }

    // Load into temporary values. A failed decode never replaces the current in-memory archive.
    func retryStorage() {
        do {
            let db = try ArchiveDatabase(directory: directory)
            let invalid = ArchiveIssue("本地存档包含无效记录，已停止写入并保留原文件。")
            var chats: [Conversation] = []
            var indexes: [UUID: Int] = [:]
            var anchors: [UUID: UUID] = [:]
            var loaded: [ArchiveNote] = []
            var settings: [String: String] = [:]
            try db.transaction {
                try db.prepareSchema()
                for row in try db.rows("SELECT id,title,profile FROM conversations ORDER BY rowid DESC") {
                    guard let id = UUID(uuidString: row[0]), indexes[id] == nil else { throw invalid }
                    indexes[id] = chats.count
                    chats.append(Conversation(id: id, title: row[1], profile: row[2]))
                }
                let decoder = JSONDecoder()
                for row in try db.rows("SELECT owner,id,role,body,draft,sources FROM transcript ORDER BY rowid") {
                    guard let owner = UUID(uuidString: row[0]), let index = indexes[owner],
                          let id = UUID(uuidString: row[1]), ["0","1"].contains(row[4]) else { throw invalid }
                    let sources: [WebSource]
                    if row[5] == "[]" { sources = [] }
                    else {
                        guard let decoded = try? decoder.decode([WebSource].self, from: Data(row[5].utf8)) else { throw invalid }
                        sources = decoded
                    }
                    anchors[id] = owner
                    chats[index].messages.append(ChatLine(id: id, role: row[2], text: row[3],
                                                          draft: row[4] == "1", sources: sources))
                }
                for row in try db.rows("SELECT id,owner,anchor,body,pinned,changed FROM notes ORDER BY changed DESC") {
                    let owner = UUID(uuidString: row[1])
                    let anchor = UUID(uuidString: row[2])
                    guard let id = UUID(uuidString: row[0]), let date = Double(row[5]), date.isFinite,
                          ["0","1"].contains(row[4]) else { throw invalid }
                    if !row[1].isEmpty {
                        guard let owner, indexes[owner] != nil else { throw invalid }
                    }
                    if !row[2].isEmpty {
                        guard let anchor, let owner, anchors[anchor] == owner else { throw invalid }
                    }
                    loaded.append(ArchiveNote(id: id, text: row[3], owner: owner, anchor: anchor,
                                              pinned: row[4] == "1", changed: Date(timeIntervalSince1970: date)))
                }
                for row in try db.rows("SELECT key,value FROM settings") { settings[row[0]] = row[1] }
                if chats.isEmpty {
                    let starter = Conversation()
                    try db.insert(starter)
                    chats.append(starter)
                }
            }
            store = db
            sessions = chats
            selectedID = chats.first(where: { $0.id.uuidString == settings["selected"] })?.id ?? chats[0].id
            notes = loaded
            automatic = settings["autoMemory"] != "0"
            storageError = nil
        } catch {
            store = nil
            storageError = error.localizedDescription
        }
    }

    private func commit(_ operation: (ArchiveDatabase) throws -> Void) -> Bool {
        guard let store, storageError == nil else { return false }
        do {
            try store.transaction { try operation(store) }
            return true
        } catch {
            self.store = nil
            storageError = error.localizedDescription
            return false
        }
    }

    func select(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }), id != selectedID else { return }
        if isReadOnly || commit({ try $0.setting("selected", id.uuidString) }) { selectedID = id }
    }

    func newChat(profile: String) {
        let chat = Conversation(profile: profile)
        guard commit({ try $0.insert(chat) }) else { return }
        sessions.insert(chat, at: 0)
        selectedID = chat.id
    }

    func setProfile(_ profile: String, in id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        guard commit({ try $0.execute("UPDATE conversations SET profile=? WHERE id=?", [profile, id.uuidString], requireOne: true) }) else { return }
        sessions[index].profile = profile
    }

    func deleteChat(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        var remaining = sessions.filter { $0.id != id }
        let empty = remaining.isEmpty
        if empty { remaining = [Conversation()] }
        let next = selectedID == id ? remaining[0].id : selectedID
        guard commit({ db in
            try db.execute("DELETE FROM conversations WHERE id=?", [id.uuidString], requireOne: true)
            if empty { try db.insert(remaining[0]) }
            else { try db.setting("selected", next.uuidString) }
        }) else { return }
        sessions = remaining
        selectedID = next
        notes.removeAll { $0.owner == id }
    }

    func append(_ message: ChatLine, to id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              !sessions[index].messages.contains(where: { $0.id == message.id }) else { return }
        let rename = message.role == "user" && sessions[index].title == "新对话"
        let title = String(message.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(22))
        guard commit({ db in
            try db.insert(message, in: id)
            if rename && !title.isEmpty {
                try db.execute("UPDATE conversations SET title=? WHERE id=?", [title, id.uuidString], requireOne: true)
            }
        }) else { return }
        if rename && !title.isEmpty { sessions[index].title = title }
        sessions[index].messages.append(message)
    }

    func update(_ message: ChatLine, in id: UUID) {
        guard let i = sessions.firstIndex(where: { $0.id == id }),
              let j = sessions[i].messages.firstIndex(where: { $0.id == message.id }) else { return }
        guard commit({ db in
            try db.execute("UPDATE transcript SET role=?,body=?,draft=?,sources=? WHERE owner=? AND id=?",
                           [message.role, message.text, message.draft ? "1" : "0", message.sourceJSON(), id.uuidString,
                            message.id.uuidString], requireOne: true)
        }) else { return }
        sessions[i].messages[j] = message
    }

    // Finalize exactly one pending turn. The retry path must not commit the
    // same user line twice or attach a late response to a newer message.
    @discardableResult
    func commitTurn(user: ChatLine, assistant: ChatLine, memories: [String], in id: UUID) -> Bool {
        guard user.role == "user", assistant.role == "assistant", !user.draft, !assistant.draft,
              !user.text.isEmpty, !assistant.text.isEmpty,
              let index = sessions.firstIndex(where: { $0.id == id }),
              let pending = sessions[index].messages.last, pending.role == "user",
              pending.draft, pending.id == user.id,
              !sessions.contains(where: { $0.messages.contains(where: { $0.id == assistant.id }) }) else {
            return false
        }
        var known = Set(notes.filter { $0.owner == id }.map(\.text))
        var additions: [ArchiveNote] = []
        for text in memories {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && known.insert(value).inserted {
                additions.append(ArchiveNote(text: value, owner: id, anchor: assistant.id))
            }
        }
        guard commit({ db in
            try db.execute("""
                UPDATE transcript SET body=?, draft=0, sources=?
                WHERE owner=? AND id=? AND role='user' AND draft=1 AND body=?
                AND rowid=(SELECT MAX(rowid) FROM transcript WHERE owner=?)
                """, [user.text, user.sourceJSON(), id.uuidString, user.id.uuidString, pending.text, id.uuidString], requireOne: true)
            try db.insert(assistant, in: id)
            for note in additions { try db.saveNote(note, editing: false) }
        }) else { return false }
        var saved = sessions[index]
        saved.messages.removeLast()
        saved.messages.append(contentsOf: [user, assistant])
        sessions[index] = saved
        notes.insert(contentsOf: additions.reversed(), at: 0)
        return true
    }

    func branch(at message: UUID) {
        let source = current
        guard let end = source.messages.firstIndex(where: { $0.id == message && !$0.draft }) else { return }
        var child = Conversation(title: source.title + " · 分支", profile: source.profile)
        var remap: [UUID: UUID] = [:]
        for line in source.messages[...end] where !line.draft {
            let copy = ChatLine(role: line.role, text: line.text, sources: line.sources)
            child.messages.append(copy)
            remap[line.id] = copy.id
        }
        var inherited: [ArchiveNote] = []
        for note in notes where note.owner == source.id {
            if let anchor = note.anchor, remap[anchor] == nil { continue }
            var copy = note
            copy.id = UUID()
            copy.owner = child.id
            copy.anchor = note.anchor.flatMap { remap[$0] }
            inherited.append(copy)
        }
        guard commit({ db in
            try db.insert(child)
            for note in inherited { try db.saveNote(note, editing: false) }
        }) else { return }
        sessions.insert(child, at: 0)
        selectedID = child.id
        notes.append(contentsOf: inherited)
    }

    private func terms(_ text: String, matchingSingleCharacters: Set<Character> = []) -> Set<String> {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        var result = Set(words.map(String.init))
        for word in words where word.count > 1 {
            // Chinese generally lacks word boundaries. Use adjacent pairs there,
            // but do not treat arbitrary pairs in unrelated English words as hits.
            for (a, b) in zip(word, word.dropFirst()) where !a.isASCII && !b.isASCII {
                result.insert(String(a) + String(b))
            }
            if !matchingSingleCharacters.isEmpty {
                for c in word where matchingSingleCharacters.contains(c) { result.insert(String(c)) }
            }
        }
        return result
    }

    func records(for id: UUID, query: String, includeAll: Bool = false) -> [String] {
        guard sessions.contains(where: { $0.id == id }) else { return [] }
        let target = terms(query)
        let singles = Set(target.compactMap { word -> Character? in
            guard word.count == 1, let c = word.first, !c.isASCII else { return nil }
            return c
        })
        let ranked = notes.compactMap { item -> (ArchiveNote, Int)? in
            guard item.owner == nil || item.owner == id else { return nil }
            let score = target.isEmpty ? 0 : terms(item.text, matchingSingleCharacters: singles).intersection(target).count
            guard includeAll || item.pinned || score > 0 else { return nil }
            return (item, score)
        }.sorted { a,b in
            if a.0.pinned != b.0.pinned { return a.0.pinned }
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0.changed > b.0.changed
        }
        return ranked.map { $0.0.text }
    }

    func remember(_ text: String, in id: UUID) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "没有可保存的内容" }
        guard sessions.contains(where: { $0.id == id }) else { return "对话不存在，未保存" }
        if notes.contains(where: { $0.owner == id && $0.text == trimmed }) { return "这条记忆已存在" }
        return saveMemory(text: trimmed, in: id, pinned: false) ?? "已保存到当前对话的长期记忆"
    }

    // Returns a message on failure, nil on success. Manual writes are independent of autoMemory.
    func saveMemory(id: UUID? = nil, text: String, in owner: UUID?, pinned: Bool) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "请先填写内容" }
        if let owner, !sessions.contains(where: { $0.id == owner }) { return "原对话已删除" }
        if notes.contains(where: { $0.owner == owner && $0.id != id && $0.text == value }) { return "这条记忆已存在" }
        let editIndex = id.flatMap { target in notes.firstIndex(where: { $0.id == target }) }
        if id != nil && editIndex == nil { return "原记忆已删除，请重新添加" }
        var item = editIndex.map { notes[$0] } ?? ArchiveNote(text: value, owner: owner, anchor: nil)
        if item.text != value || item.owner != owner || editIndex == nil {
            item.anchor = sessions.first(where: { $0.id == owner })?.messages.last?.id
            item.changed = Date()
        }
        item.owner = owner
        item.text = value
        item.pinned = pinned
        guard commit({ try $0.saveNote(item, editing: editIndex != nil) }) else {
            return storageError ?? "存档只读，未保存"
        }
        if let editIndex { notes[editIndex] = item } else { notes.insert(item, at: 0) }
        return nil
    }

    func deleteMemory(_ id: UUID) {
        guard notes.contains(where: { $0.id == id }) else { return }
        guard commit({ try $0.execute("DELETE FROM notes WHERE id=?", [id.uuidString], requireOne: true) }) else { return }
        notes.removeAll { $0.id == id }
    }
}
