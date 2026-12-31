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

    private var ink: Color { Ink.accent(scheme) }

    private var available: [ArchiveNote] {
        let id = archive.current.id
        return archive.notes.filter { $0.owner == id || $0.owner == nil }
    }

    private var summary: String {
        let records = available
        if records.isEmpty { return "保存偏好与故事细节，随时查阅" }
        let personal = records.filter { $0.owner == nil }.count
        return "当前对话 \(records.count - personal) 条  ·  个人偏好 \(personal) 条"
    }

    private var matchingNotes: [ArchiveNote] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return available.filter { note in
            if scope == .personal && note.owner != nil { return false }
            if scope == .chat && note.owner == nil { return false }
            return needle.isEmpty || note.text.localizedStandardContains(needle)
        }.sorted { $0.changed > $1.changed }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            StudioHeader(title: "长期记忆", summary: summary, actionLabel: "新增记忆",
                         action: { edit() }, disabled: archive.isReadOnly)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.body.weight(.medium)).foregroundStyle(ink)
                TextField("搜索记忆", text: $query)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 35, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 15).frame(minHeight: 46)
            .background(StudioPalette.row(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(ink.opacity(0.09)))
            HStack(spacing: 2) {
                ForEach(NoteScope.allCases) { item in
                    Button {
                        scope = item
                    } label: {
                        VStack(spacing: 8) {
                            Text(item.rawValue)
                                .font(.subheadline.weight(scope == item ? .semibold : .medium))
                                .foregroundStyle(scope == item ? ink : Color.secondary)
                            Capsule().fill(scope == item ? ink : Color.clear).frame(width: 21, height: 3)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scope == item ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("记忆范围")
        }
        .padding(.horizontal, 3)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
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
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: item.owner == nil ? "person.crop.circle" : "bubble.left")
                        .foregroundStyle(ink)
                    Text(source(of: item)).lineLimit(1)
                    Spacer(minLength: 6)
                    if item.pinned {
                        Image(systemName: "pin.fill").foregroundStyle(ink).accessibilityLabel("置顶")
                    }
                    Text(item.changed, style: .date).font(.caption2)
                        .monospacedDigit().layoutPriority(1)
                }
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: item.text).foregroundStyle(StudioPalette.title(scheme))
                    .font(.body).lineSpacing(5).lineLimit(5)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 11).contentShape(Rectangle())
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
            }.tint(ink).disabled(archive.isReadOnly)
        }
    }

    @ViewBuilder
    private func group(_ title: String, items: [ArchiveNote]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in noteRow(item) }
            } header: {
                StudioSectionTitle(title: title, detail: "\(items.count)")
            }
            .listRowBackground(StudioPalette.row(scheme))
        }
    }

    private var automaticMemory: some View {
        Toggle(isOn: $archive.autoMemory) {
            HStack(spacing: 13) {
                StudioGlyph(icon: "sparkles", highlight: archive.autoMemory)
                VStack(alignment: .leading, spacing: 4) {
                    Text("自动记忆").font(.body.weight(.medium)).foregroundStyle(StudioPalette.title(scheme))
                    Text(archive.autoMemory ? "按预设权限写入当前对话" : "仅保留手动记录")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 6)
        .tint(ink)
        .disabled(archive.isReadOnly)
        .listRowBackground(StudioPalette.row(scheme))
    }

    private var empty: some View {
        let noFilter = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 12) {
            ZStack {
                Circle().fill(ink.opacity(0.065)).frame(width: 84, height: 84)
                Image(systemName: noFilter ? "books.vertical" : "magnifyingglass")
                    .font(.system(size: 31, weight: .light)).foregroundStyle(ink)
                Image(systemName: "sparkle").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(ink.opacity(0.7)).offset(x: 28, y: -30)
            }
            .accessibilityHidden(true)
            Text(noFilter ? "还没有记忆" : "没有匹配的记忆")
                .font(.headline).foregroundStyle(StudioPalette.title(scheme))
            if noFilter {
                Text(scope == .personal ? "个人偏好可在不同对话中使用。" : "试着记下一条偏好，或从对话中收藏一句话。")
                    .font(.subheadline).lineSpacing(3).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button { edit() } label: {
                    Label("添加记忆", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 42).padding(.horizontal, 19)
                        .foregroundStyle(.white).background(StudioPalette.gradient, in: Capsule())
                }
                .buttonStyle(.plain).disabled(archive.isReadOnly).padding(.top, 5)
            } else {
                Button("清空搜索") { query = "" }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .listRowBackground(Color.clear)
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
            Section { automaticMemory }
            group("已置顶", items: items.filter { $0.pinned })
            group("最近更新", items: items.filter { !$0.pinned })
            if items.isEmpty { empty }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
    }

    var body: some View {
        memoryList
            .tint(ink)
            .navigationTitle("长期记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $form) { details in
                ArchiveNoteEditor(details: details)
                    .environmentObject(archive)
                    .tint(ink)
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
                Section {
                    TextEditor(text: $text)
                        .font(.body).lineSpacing(5)
                        .frame(minHeight: 150)
                        .disabled(archive.isReadOnly)
                } header: {
                    StudioSectionTitle(title: "记忆内容", detail: "\(text.count) 字")
                }
                Section {
                    Picker("使用范围", selection: $shared) {
                        Text("当前对话").tag(false)
                        Text("个人偏好").tag(true)
                    }
                    Toggle(isOn: $pinned) { Label("置顶", systemImage: "pin") }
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
            .scrollContentBackground(.hidden)
            .background(StudioBackdrop())
            .scrollDismissesKeyboard(.interactively)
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
