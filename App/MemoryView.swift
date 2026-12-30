import SwiftUI

private struct NoteForm: Identifiable {
    let id = UUID()
    let original: ArchiveNote?
    let chatID: UUID
    let shared: Bool
}

private enum NoteScope: String, CaseIterable, Identifiable {
    case all = "全部"
    case personal = "个人偏好"
    case chat = "当前对话"
    var id: String { rawValue }
}

@MainActor
struct MemoryView: View {
    @EnvironmentObject private var archive: Archive
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var scope = NoteScope.all
    @State private var form: NoteForm?
    @State private var deleting: ArchiveNote?

    private var jade: Color {
        scheme == .dark ? Color(red: 0.48, green: 0.87, blue: 0.73)
                        : Color(red: 0.04, green: 0.36, blue: 0.29)
    }

    private var matchingNotes: [ArchiveNote] {
        let id = archive.current.id
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return archive.notes.filter { note in
            if let owner = note.owner, owner != id { return false }
            if scope == .personal && note.owner != nil { return false }
            if scope == .chat && note.owner == nil { return false }
            return needle.isEmpty || note.text.localizedStandardContains(needle)
        }.sorted { $0.changed > $1.changed }
    }

    private var paper: some View {
        ZStack(alignment: .top) {
            (scheme == .dark ? Color(red: 0.055, green: 0.105, blue: 0.106)
                            : Color(red: 0.978, green: 0.975, blue: 0.95))
            GeometryReader { proxy in
                Image("Waterside.jpg")
                    .resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: 280, alignment: .top)
                    .clipped()
                    .opacity(scheme == .dark ? 0.15 : 0.42)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.64), .clear],
                                         startPoint: .top, endPoint: .bottom))
            }
        }.ignoresSafeArea()
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索记忆", text: $query)
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            Picker("记忆范围", selection: $scope) {
                ForEach(NoteScope.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }.pickerStyle(.segmented)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private func edit(_ item: ArchiveNote? = nil) {
        let shared = item.map { $0.owner == nil } ?? (scope == .personal)
        form = NoteForm(original: item, chatID: archive.current.id, shared: shared)
    }

    private func source(of item: ArchiveNote) -> String {
        if item.owner == nil { return "个人偏好 · 所有对话" }
        let chat = archive.current
        if let anchor = item.anchor, let i = chat.messages.firstIndex(where: { $0.id == anchor }) {
            return "\(chat.title) · 第 \(i + 1) 条消息"
        }
        return chat.title
    }

    private func pin(_ item: ArchiveNote) {
        _ = archive.saveMemory(id: item.id, text: item.text, in: item.owner, pinned: !item.pinned)
    }

    private func noteRow(_ item: ArchiveNote) -> some View {
        Button { edit(item) } label: {
            HStack(alignment: .top, spacing: 13) {
                Image(systemName: item.pinned ? "pin.fill" : (item.owner == nil ? "person.crop.circle" : "book"))
                    .foregroundStyle(jade).font(.body.weight(.medium)).frame(width: 22)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: item.text).foregroundStyle(.primary)
                        .font(.body).lineSpacing(3).lineLimit(4).multilineTextAlignment(.leading)
                    Text(source(of: item)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text(item.changed, style: .date).font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote.weight(.medium))
                    .foregroundStyle(.tertiary).padding(.top, 6)
            }.padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { deleting = item } label: {
                Label("删除", systemImage: "trash")
            }.disabled(archive.isReadOnly)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button { pin(item) } label: {
                Label(item.pinned ? "取消置顶" : "置顶", systemImage: item.pinned ? "pin.slash" : "pin")
            }.tint(jade).disabled(archive.isReadOnly)
        }
    }

    @ViewBuilder
    private func group(_ title: String, items: [ArchiveNote]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in noteRow(item) }
            } header: {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(jade)
            }
        }
    }

    private var memoryList: some View {
        let items = matchingNotes
        return List {
            Section { controls }
            if let message = archive.storageError {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("重新打开存档") { archive.retryStorage() }
                }
            }
            Section {
                Toggle("自动记忆", isOn: $archive.autoMemory)
                    .tint(Color(red: 0.08, green: 0.49, blue: 0.38))
                    .disabled(archive.isReadOnly)
            } footer: {
                Text(archive.autoMemory ? "自动记录只写入当前对话。个人偏好由你添加，所有对话均可使用。" : "已停止自动写入。你仍可查询、编辑或手动添加记忆。")
            }
            group("已置顶", items: items.filter { $0.pinned })
            group("最近更新", items: items.filter { !$0.pinned })
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: query.isEmpty ? "books.vertical" : "magnifyingglass")
                        .font(.system(size: 30, weight: .light)).foregroundStyle(jade)
                    Text(query.isEmpty ? "这里还没有记忆" : "没有匹配的记忆")
                        .font(.headline)
                    if query.isEmpty {
                        Button("添加一条记忆") { edit() }.disabled(archive.isReadOnly)
                    } else {
                        Button("清空搜索") { query = "" }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(paper)
    }

    var body: some View {
        memoryList
            .tint(jade)
            .navigationTitle("长期记忆")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { edit() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增记忆").disabled(archive.isReadOnly)
                }
            }
            .sheet(item: $form) { details in
                ArchiveNoteEditor(details: details)
                    .environmentObject(archive)
                    .tint(jade)
            }
            .alert("删除这条记忆？", isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { item in
                Button("取消", role: .cancel) { deleting = nil }
                Button("删除", role: .destructive) { archive.deleteMemory(item.id) }
            } message: { item in
                Text(item.owner == nil ? "所有对话将停止引用这条个人偏好。已保存的聊天原文不会改变。" : "只影响当前对话，已建立的其他分支和聊天原文保持不变。")
            }
    }
}

@MainActor
private struct ArchiveNoteEditor: View {
    @EnvironmentObject private var archive: Archive
    @Environment(\.dismiss) private var dismiss
    let details: NoteForm
    @State private var text: String
    @State private var shared: Bool
    @State private var pinned: Bool
    @State private var failure: String?
    @State private var confirmDelete = false

    init(details: NoteForm) {
        self.details = details
        _text = State(initialValue: details.original?.text ?? "")
        _shared = State(initialValue: details.shared)
        _pinned = State(initialValue: details.original?.pinned ?? false)
    }

    private func save() {
        let owner = shared ? nil : details.chatID
        failure = archive.saveMemory(id: details.original?.id, text: text, in: owner, pinned: pinned)
        if failure == nil { dismiss() }
    }

    private var anchorText: String? {
        guard let id = details.original?.anchor,
              let chat = archive.sessions.first(where: { $0.id == details.chatID }),
              let message = chat.messages.first(where: { $0.id == id }) else { return nil }
        return message.text
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("记忆内容") {
                    TextEditor(text: $text).frame(minHeight: 150)
                        .disabled(archive.isReadOnly)
                }
                Section {
                    Picker("使用范围", selection: $shared) {
                        Text("当前对话").tag(false)
                        Text("个人偏好").tag(true)
                    }
                    Toggle("置顶", isOn: $pinned)
                } footer: {
                    Text(shared ? "所有对话都可以使用这条偏好，包括之后新建的对话。" : "仅当前对话使用。新分支只继承分叉时已经写入的记忆。")
                }
                .disabled(archive.isReadOnly)
                if let anchorText {
                    Section("记录时的消息") {
                        Text(verbatim: anchorText).font(.subheadline).lineLimit(6)
                    }
                }
                if let message = failure ?? archive.storageError {
                    Section { Text(message).foregroundStyle(.red) }
                }
                if let item = details.original {
                    Section {
                        Button("删除记忆", role: .destructive) { confirmDelete = true }
                            .disabled(archive.isReadOnly)
                            .alert("删除记忆？", isPresented: $confirmDelete) {
                                Button("取消", role: .cancel) {}
                                Button("删除", role: .destructive) {
                                    archive.deleteMemory(item.id)
                                    if archive.storageError == nil { dismiss() }
                                }
                            } message: {
                                Text(item.owner == nil ? "所有对话将停止引用这条个人偏好。" : "只删除本对话里的这条记忆，聊天原文保持不变。")
                            }
                    }
                }
            }
            .navigationTitle(details.original == nil ? "新记忆" : "编辑记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(archive.isReadOnly || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
