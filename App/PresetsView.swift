import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit

private func presetIcon(_ recipe: Recipe) -> String {
    switch recipe.id {
    case "blank": return "square.dashed"
    case "roleplay": return "theatermasks"
    default: return recipe.hasSource ? "books.vertical" : "person.text.rectangle"
    }
}

private enum PresetEntry: String, Identifiable {
    case file, paste
    var id: String { rawValue }
}

private enum PresetSelection {
    case picked(URL)
    case cancelled
    case missingURL
}

private struct PresetDocumentPicker: UIViewControllerRepresentable {
    let finish: (PresetSelection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // A file provider may report a custom or dynamic type even for valid JSON.
        // Ask Files for a copy and validate its bytes, not its name or declared UTI.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-WujiePickerCheck"),
           let folder = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
           let sample = Bundle.main.url(forResource:"Default",withExtension:"json") {
            let file = folder.appendingPathComponent("WujieSample.json")
            if !FileManager.default.fileExists(atPath:file.path) { try? FileManager.default.copyItem(at:sample,to:file) }
            picker.directoryURL = folder
        }
        #endif
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (PresetSelection) -> Void
        init(finish: @escaping (PresetSelection) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first.map(PresetSelection.picked) ?? .missingURL)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(.cancelled) }
    }
}

private struct PastePresetView: View {
    @Binding var text: String
    let submit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 15) {
                Text("请粘贴完整的无界 1.1 或 Tavo 预设 JSON。内容只在本机解析。")
                    .font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
                TextEditor(text: $text)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .background(StudioPalette.row(scheme), in: RoundedRectangle(cornerRadius: 17))
                    .accessibilityLabel("预设 JSON")
            }
            .padding(20)
            .background(StudioBackdrop())
            .navigationTitle("粘贴 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入", action: submit).disabled(text.isEmpty)
                }
            }
        }
        .tint(Ink.accent(scheme))
    }
}

private struct ImportRemoval: Identifiable {
    let id: String
    let title: String
    let affected: Set<String>
    let chatCount: Int
}

@MainActor
struct PresetsView: View {
    @EnvironmentObject private var store: ProfileStore
    @EnvironmentObject private var archive: Archive
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var entry: PresetEntry?
    @State private var waitingForDismissal = false
    @State private var pendingNotice: Result<Recipe, UserProblem>?
    @State private var pastedText = ""
    @State private var importing = false
    @State private var importError: String?
    @State private var imported: Recipe?
    @State private var editingID: String?
    @State private var removal: ImportRemoval?
    @State private var problem: String?

    private var ink: Color { Ink.accent(scheme) }

    private func packageID(_ recipe: Recipe) -> String? {
        let suffix = "/" + recipe.originalID
        guard recipe.id.hasSuffix(suffix) else { return nil }
        let prefix = String(recipe.id.dropLast(suffix.count))
        return UUID(uuidString: prefix) == nil ? nil : prefix
    }

    private func choose(_ recipe: Recipe) {
        guard store.recipe(recipe.id) != nil else { problem = "此预设已移除。"; return }
        if recipe.id != archive.current.profile {
            if archive.current.messages.isEmpty {
                archive.setProfile(recipe.id, in: archive.current.id)
            } else {
                archive.newChat(profile: recipe.id)
            }
            if let error = archive.storageError { problem = error; return }
        }
        dismiss()
    }

    private func markRemoval(_ recipe: Recipe) {
        guard let package = packageID(recipe) else { return }
        let affected = Set(store.recipes.filter { packageID($0) == package }.map(\.id))
        let count = archive.sessions.filter { affected.contains($0.profile) }.count
        removal = ImportRemoval(id: recipe.id, title: recipe.label, affected: affected, chatCount: count)
    }

    private func remove(_ target: ImportRemoval) {
        do {
            let active = target.affected.contains(archive.current.profile)
            try store.remove(target.id)
            if active {
                if archive.current.messages.isEmpty {
                    archive.setProfile("blank", in: archive.current.id)
                } else {
                    archive.newChat(profile: "blank")
                }
                problem = archive.storageError
            }
        } catch {
            problem = "移除失败。\(error.localizedDescription)"
        }
    }

    private func presentImport(_ source: PresetEntry) {
        guard !importing, entry == nil else { return }
        waitingForDismissal = true
        entry = source
    }

    @ViewBuilder
    private func importSheet(_ source: PresetEntry) -> some View {
        switch source {
        case .file:
            PresetDocumentPicker { selection in
                entry = nil
                switch selection {
                case .picked(let url):
                    processSelection(.document(url))
                case .missingURL:
                    report(.failure(UserProblem("文件服务没有返回文件。请下载到本机后重试，或直接粘贴 JSON。")))
                case .cancelled:
                    break
                }
            }
        case .paste:
            PastePresetView(text: $pastedText) {
                entry = nil
                processSelection(.text(pastedText))
            }
        }
    }

    // Start reading in the delegate. A provider can finish dismissing Files either
    // before or after delivering its URL. Only alert presentation waits for dismissal.
    private func processSelection(_ input: PresetImport.Input) {
        guard !importing else { return }
        importing = true
        Task { @MainActor in
            defer { importing = false }
            do {
                let id: String
                switch input {
                case .document(let url): id = try await store.importDocument(url)
                case .text(let text):
                    id = try await store.importText(text)
                    pastedText = ""
                }
                guard let recipe = store.recipe(id) else {
                    throw UserProblem("导入后未找到预设，请重新打开预设列表。")
                }
                report(.success(recipe))
            } catch {
                report(.failure(UserProblem(error.localizedDescription)))
            }
        }
    }

    private func report(_ notice: Result<Recipe, UserProblem>) {
        guard !waitingForDismissal else { pendingNotice = notice; return }
        switch notice {
        case .success(let recipe): imported = recipe
        case .failure(let problem): importError = problem.message
        }
    }

    private func importSheetDismissed() {
        waitingForDismissal = false
        if let notice = pendingNotice {
            pendingNotice = nil
            report(notice)
        }
    }

    private var importButtons: some View {
        VStack(spacing: 6) {
            Button { presentImport(.file) } label: {
                StudioPrimaryLabel(title: "从文件导入", icon: "square.and.arrow.down")
            }
            Button { presentImport(.paste) } label: {
                Label("粘贴 JSON", systemImage: "doc.on.clipboard")
                    .font(.subheadline.weight(.medium)).foregroundStyle(ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var introduction: some View {
        let active = store.recipe(archive.current.profile)
        return VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                StudioGlyph(icon: active.map(presetIcon) ?? "questionmark", highlight: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前预设").font(.caption.weight(.semibold)).foregroundStyle(ink)
                    Text(active?.label ?? "预设已移除")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(StudioPalette.title(scheme))
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if let active {
                    Button { editingID = active.id } label: {
                        Text("编辑").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 15).padding(.vertical, 8)
                            .foregroundStyle(ink)
                            .background(StudioPalette.row(scheme), in: Capsule())
                            .frame(minHeight: 44)
                    }.buttonStyle(.plain)
                    .accessibilityLabel("编辑当前预设")
                }
            }
            Text(archive.current.messages.isEmpty ? "选定后可在本次对话中使用。" : "切换会开启新对话，原对话将保留在历史中。")
                .font(.subheadline).lineSpacing(3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .listRowBackground(Color.clear)
    }

    private func summary(for recipe: Recipe) -> String {
        let options = store.options(recipe.id)
        if !options.persona.isEmpty { return "自定义身份与指令" }
        switch recipe.id {
        case "blank": return "自由对话，无默认角色"
        case "roleplay": return "以「\(options.character)」的身份与你互动"
        default: return recipe.hasSource ? "使用导入的角色与提示词顺序" : "使用导入的身份与指令"
        }
    }

    private func row(_ recipe: Recipe) -> some View {
        let active = recipe.id == archive.current.profile
        return HStack(spacing: 6) {
            Button { choose(recipe) } label: {
                HStack(spacing: 12) {
                    StudioGlyph(icon: presetIcon(recipe), highlight: active)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(recipe.label).font(.body.weight(.semibold))
                            .foregroundStyle(StudioPalette.title(scheme))
                        Text(summary(for: recipe))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if active {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.bold)).foregroundStyle(ink)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 58).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(active ? "当前预设" : "切换到此预设")
            Button { editingID = recipe.id } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(ink)
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel("编辑\(recipe.label)")
        }
        .listRowBackground(StudioPalette.row(scheme))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if packageID(recipe) != nil {
                Button(role: .destructive) { markRemoval(recipe) } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private var list: some View {
        let bundled = store.recipes.filter { packageID($0) == nil }
        let files = store.recipes.filter { packageID($0) != nil }
        return List {
            Section { introduction }
            if let message = problem ?? archive.storageError ?? store.issue {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    if archive.isReadOnly {
                        Button("重新打开存档") { archive.retryStorage(); problem = nil }
                    } else {
                        Button("知道了") { problem = nil; store.issue = nil }
                    }
                }
            }
            if !bundled.isEmpty {
                Section {
                    ForEach(bundled) { recipe in row(recipe) }
                } header: {
                    StudioSectionTitle(title: "内置预设", detail: "\(bundled.count)")
                } footer: {
                    Text("点名称切换，点右侧图标编辑身份、记忆和工具权限。")
                }
            }
            Section {
                ForEach(files) { recipe in row(recipe) }
                importButtons
                    .listRowInsets(EdgeInsets(top: files.isEmpty ? 0 : 14, leading: 0, bottom: 0, trailing: 0))
            } header: {
                StudioSectionTitle(title: "我的预设", detail: files.isEmpty ? nil : "\(files.count)")
            } footer: {
                Text("支持无界 1.1 和含 prompt_order 的 Tavo 预设。按 JSON 内容识别，无需改名。")
                if !files.isEmpty {
                    Text("左滑任一导入预设，可移除它所在的整份文件。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
    }

    var body: some View {
        list
            .navigationTitle("预设")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: Binding(
                get: { editingID != nil }, set: { if !$0 { editingID = nil } }
            )) {
                if let id = editingID, let recipe = store.recipe(id) {
                    PresetEditor(recipe: recipe, settings: store.options(id)).id(id)
                } else {
                    Text("此预设已移除。")
                }
            }
            .tint(ink)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { presentImport(.file) } label: {
                        Image(systemName: "square.and.arrow.down")
                    }.accessibilityLabel("导入预设")
                }
            }
            .disabled(importing)
            .interactiveDismissDisabled(importing)
            .overlay {
                if importing {
                    ProgressView("正在读取预设…")
                        .padding(21)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .sheet(item: $entry, onDismiss: importSheetDismissed) { source in
                importSheet(source)
            }
            .alert("无法导入预设", isPresented: Binding(
                get: { importError != nil }, set: { if !$0 { importError = nil } }
            )) {
                Button("重新选择文件") { presentImport(.file) }
                Button("粘贴 JSON") { presentImport(.paste) }
                Button("取消", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
            .alert("已导入预设", isPresented: Binding(
                get: { imported != nil }, set: { if !$0 { imported = nil } }
            ), presenting: imported) { item in
                Button("立即使用") { choose(item) }
                Button("稍后使用", role: .cancel) {}
            } message: { item in
                Text("\(item.label) 已保存。使用前可先查看工具权限和角色资料。")
            }
            .alert("删除导入文件？", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), presenting: removal) { item in
                Button("取消", role: .cancel) {}
                Button("删除文件", role: .destructive) { remove(item) }
            } message: { item in
                Text("将移除包含「\(item.title)」的导入文件及其中 \(item.affected.count) 个预设的本地设置。使用它们的 \(item.chatCount) 个对话保留原文。原始文件不受影响。")
            }
    }
}

private struct PresetSlot: Identifiable {
    let id: String
    let label: String
}

private struct PresetDetails {
    var slots: [PresetSlot] = []
    var identity = ""
    var defaultStyle: String?
    var activeStyles = Set<String>()
    var modelLimit: Int?
    var toolLimit: Int?
    var error: String?

    init(_ recipe: Recipe) {
        do {
            let root = try JSONIO.object(recipe.source)
            guard let profiles = root["profiles"] as? [String: Fields],
                  let config = profiles[recipe.originalID] else { throw UserProblem("找不到预设配置。") }
            identity = config["identity"] as? String ?? ""
            let limits = config["limits"] as? Fields
            modelLimit = limits?["modelCalls"] as? Int
            toolLimit = limits?["toolCalls"] as? Int
            defaultStyle = config["styleChoice"] as? String
            guard let key = config["source"] as? String else { return }
            guard let source = (root["sources"] as? [String: Fields])?[key],
                  let items = source["prompts"] as? [Fields],
                  let groups = source["prompt_order"] as? [Fields],
                  let groupID = config["orderId"] as? NSObject,
                  let order = groups.first(where: { groupID.isEqual($0["character_id"]) })?["order"] as? [Fields] else {
                throw UserProblem("未能读取角色资料位置，请核对预设的顺序表。")
            }
            let history = (config["history"] as? Fields)?["slot"] as? String
            let overrides = config["overrides"] as? [String: Bool] ?? [:]
            var seen = Set<String>()
            for row in order {
                guard let id = row["identifier"] as? String, seen.insert(id).inserted,
                      overrides[id] ?? (row["enabled"] as? Bool ?? false),
                      let item = items.first(where: { ($0["identifier"] as? String) == id }) else { continue }
                if recipe.styles.contains(where: { $0.id == id }) { activeStyles.insert(id) }
                if (item["marker"] as? Bool) == true && id != history {
                    slots.append(PresetSlot(id: id, label: item["name"] as? String ?? id))
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private enum PresetToolRule: String, CaseIterable {
    case auto, ask, off
    var title: String {
        switch self {
        case .auto: return "自动"
        case .ask: return "询问"
        case .off: return "关闭"
        }
    }
}

@MainActor
private struct PresetEditor: View {
    let recipe: Recipe
    let info: PresetDetails
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft: ProfileSettings
    @State private var modelLimit: String
    @State private var toolLimit: String
    @State private var problem: String?
    @State private var confirmReset = false

    init(recipe: Recipe, settings: ProfileSettings) {
        self.recipe = recipe
        self.info = PresetDetails(recipe)
        _draft = State(initialValue: settings)
        _modelLimit = State(initialValue: settings.maxModels.map { String($0) } ?? "")
        _toolLimit = State(initialValue: settings.maxTools.map { String($0) } ?? "")
    }

    private var ink: Color { Ink.accent(scheme) }

    private func slot(_ id: String) -> Binding<String> {
        Binding(get: { draft.slots[id] ?? "" }, set: { draft.slots[id] = $0.isEmpty ? nil : $0 })
    }

    private var titles: some View {
        Section {
            HStack(spacing: 13) {
                StudioGlyph(icon: presetIcon(recipe), highlight: true)
                Text(recipe.label)
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(StudioPalette.title(scheme))
            }.padding(.vertical, 8)
            NavigationLink {
                PresetTextArea(title: "身份与指令", contents: $draft.persona,
                               hint: info.identity.isEmpty ? "可留空，或写入身份、语气和工作方式。" : info.identity)
            } label: {
                summary("身份与指令", value: draft.persona.isEmpty ? info.identity : draft.persona)
            }
            HStack {
                Text("我的称呼")
                TextField("user", text: $draft.user).multilineTextAlignment(.trailing)
            }
            HStack {
                Text("角色称呼")
                TextField("char", text: $draft.character).multilineTextAlignment(.trailing)
            }
        } header: {
            StudioSectionTitle(title: "身份")
        } footer: {
            Text("称呼对应 {{user}} 和 {{char}}。身份留空时沿用预设。")
        }
    }

    private func summary(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(verbatim: value.isEmpty ? "未填写" : value)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.padding(.vertical, 4)
    }

    @ViewBuilder
    private var dataSlots: some View {
        if !info.slots.isEmpty {
            Section {
                ForEach(info.slots) { field in
                    NavigationLink {
                        PresetTextArea(title: field.label, contents: slot(field.id),
                                       hint: "粘贴\(field.label)内容。留空时不发送这部分资料。")
                    } label: {
                        summary(field.label, value: draft.slots[field.id] ?? "")
                    }
                }
            } header: {
                StudioSectionTitle(title: "角色与世界")
            } footer: {
                Text("按启用的位置插入原文。聊天历史由当前会话提供。")
            }
        }
    }

    private var styleDefault: String {
        if let id = info.defaultStyle { return recipe.styles.first(where: { $0.id == id })?.title ?? id }
        return "保留全部已启用的候选"
    }

    @ViewBuilder
    private var styles: some View {
        if !recipe.styles.isEmpty {
            Section {
                Picker("主文风", selection: $draft.style) {
                    Text("预设默认").tag(Optional<String>.none)
                    ForEach(recipe.styles.indices, id: \.self) { index in
                        let style = recipe.styles[index]
                        if info.activeStyles.contains(style.id) {
                            Text(style.title).tag(Optional(style.id))
                        }
                    }
                }
                .pickerStyle(.navigationLink)
            } header: {
                StudioSectionTitle(title: "文风")
            } footer: {
                Text("默认设置为「\(styleDefault)」。指定一种文风后，其他主文风候选不参与请求，原文不变。")
            }
        }
    }

    private func rule(_ name: String) -> Binding<String> {
        Binding(get: { draft.permissions[name] ?? "" },
                set: { draft.permissions[name] = $0.isEmpty ? nil : $0 })
    }

    private func toolIcon(_ name: String) -> String {
        switch name {
        case "web_search": return "globe.asia.australia"
        case "current_time": return "clock"
        case "text_count": return "textformat.123"
        case "memory_search": return "magnifyingglass"
        case "memory_save": return "bookmark"
        default: return "bolt.horizontal"
        }
    }

    private var tools: some View {
        Section {
            ForEach(Toolbox.entries.indices, id: \.self) { index in
                let entry = Toolbox.entries[index]
                let base = recipe.bases[entry.0] ?? recipe.baseDefault
                let title = PresetToolRule(rawValue: base)?.title ?? base
                Picker(selection: rule(entry.0)) {
                    Text("默认 · \(title)").tag("")
                    ForEach(PresetToolRule.allCases, id: \.rawValue) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: toolIcon(entry.0))
                            .font(.body.weight(.medium)).foregroundStyle(ink)
                            .frame(width: 22).accessibilityHidden(true)
                        Text(entry.1)
                    }
                }.pickerStyle(.menu)
            }
        } header: {
            StudioSectionTitle(title: "工具权限")
        } footer: {
            Text("选择「询问」会在调用前请你确认。关闭联网搜索后，「先搜再答」也会停用。")
        }
    }

    private var memory: some View {
        Section {
            Toggle("请求时读取长期记忆", isOn: Binding(
                get: { draft.readMemory ?? recipe.baseReads },
                set: { draft.readMemory = $0 }
            )).tint(ink)
            if draft.readMemory ?? recipe.baseReads {
                Picker("读取范围", selection: Binding(
                    get: { draft.includeAllMemories == true },
                    set: { draft.includeAllMemories = $0 }
                )) {
                    Text("仅相关与置顶").tag(false)
                    Text("全部可见记忆").tag(true)
                }
                .pickerStyle(.menu)
            }
        } header: {
            StudioSectionTitle(title: "记忆")
        } footer: {
            if draft.readMemory ?? recipe.baseReads {
                Text("默认只带入与当前输入有关键词匹配的记忆和置顶内容。全部模式会带入当前对话的所有记忆和个人偏好，可能增加用量。检索工具始终只返回相关与置顶内容。")
            } else {
                Text("已关闭记忆读取和检索。自动保存还需开启「长期记忆」中的自动记忆和下方工具权限。")
            }
        }
    }

    private func limitField(_ title: String, _ value: Binding<String>, base: Int?) -> some View {
        HStack {
            Text(title)
            TextField(base.map { "默认 \($0) 次" } ?? "默认不限", text: value)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numberPad)
        }
    }

    private var limits: some View {
        Section {
            limitField("模型调用次数", $modelLimit, base: info.modelLimit)
            limitField("工具调用次数", $toolLimit, base: info.toolLimit)
        } header: {
            StudioSectionTitle(title: "每轮用量")
        } footer: {
            Text("留空沿用预设。填 0 会阻止对应调用，正整数表示每轮最多可调用的次数。")
        }
    }

    private func parseLimit(_ text: String) throws -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let count = Int(trimmed), count >= 0 else { throw UserProblem("调用次数请填写非负整数，或留空。") }
        return count
    }

    private func save() {
        guard store.recipe(recipe.id) != nil else { problem = "此预设已被移除。"; return }
        if let id = draft.style, !info.activeStyles.contains(id) {
            problem = "当前文风未启用。请选择预设默认或其他可用文风。"
            return
        }
        do {
            var value = draft
            value.maxModels = try parseLimit(modelLimit)
            value.maxTools = try parseLimit(toolLimit)
            store.save(value, for: recipe.id)
            dismiss()
        } catch { problem = error.localizedDescription }
    }

    var body: some View {
        Form {
            if let issue = info.error {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            titles
            styles
            dataSlots
            memory
            tools
            limits
            Section {
                Button("恢复此预设的默认值", role: .destructive) { confirmReset = true }
            } footer: {
                Text("保存后，使用此预设的对话将从下一轮采用新设置。")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
        .tint(ink)
        .navigationTitle("编辑预设")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
        }
        .alert("恢复默认值？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) {
                draft = ProfileSettings()
                modelLimit = ""
                toolLimit = ""
            }
        } message: { Text("清空本页的自定义内容。点保存后才会生效。") }
        .alert("无法保存", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }
}

private struct PresetTextArea: View {
    let title: String
    @Binding var contents: String
    let hint: String

    var body: some View {
        Form {
            Section {
                TextEditor(text: $contents)
                    .frame(minHeight: 270)
                    .autocorrectionDisabled()
            } footer: {
                Text("返回编辑页后点保存生效。")
            }
            if contents.isEmpty && !hint.isEmpty {
                Section("留空时") {
                    Text(verbatim: hint).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
