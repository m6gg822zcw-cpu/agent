import Foundation
import SwiftUI
import UniformTypeIdentifiers

private enum PresetInk {
    static func jade(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.49, green: 0.85, blue: 0.75)
                        : Color(red: 0.06, green: 0.36, blue: 0.29)
    }

    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.052, green: 0.094, blue: 0.093)
                        : Color(red: 0.979, green: 0.975, blue: 0.951)
    }
}

private struct PresetBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            PresetInk.paper(scheme)
            GeometryReader { geo in
                Image("Waterside.jpg").resizable().scaledToFill()
                    .frame(width: geo.size.width, height: 290, alignment: .top)
                    .clipped()
                    .opacity(scheme == .dark ? 0.16 : 0.44)
                    .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            }
        }.ignoresSafeArea().allowsHitTesting(false)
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
    @State private var showingImporter = false
    @State private var imported: Recipe?
    @State private var editingID: String?
    @State private var removal: ImportRemoval?
    @State private var problem: String?

    private var jade: Color { PresetInk.jade(scheme) }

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

    private func importing(_ result: Result<URL, Error>) {
        do {
            let id = try store.importFile(result.get())
            imported = store.recipe(id)
        } catch let error as CocoaError where error.code == .userCancelled {
            return
        } catch {
            problem = "导入失败。\(error.localizedDescription)"
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("当前使用", systemImage: "leaf.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(jade)
            Text(store.recipe(archive.current.profile)?.label ?? "预设已移除")
                .font(.system(.title2, design: .serif).weight(.bold))
                .multilineTextAlignment(.leading)
            Text(archive.current.messages.isEmpty ? "选择预设后，在当前对话开始。" : "切换预设会另开对话，原对话保留在历史记录里。")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .listRowBackground(Color.clear)
    }

    private func row(_ recipe: Recipe) -> some View {
        let active = recipe.id == archive.current.profile
        return HStack(spacing: 6) {
            Button { choose(recipe) } label: {
                HStack(spacing: 12) {
                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(active ? jade : Color.secondary.opacity(0.6))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recipe.label).font(.body.weight(.medium)).foregroundStyle(.primary)
                        Text(recipe.hasSource ? "按预设顺序装入条目" : "使用身份与对话记录")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 54).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(active ? "当前预设" : "切换到此预设")
            Button { editingID = recipe.id } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(jade)
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel("编辑\(recipe.label)")
        }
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
                    Text("随应用提供")
                } footer: {
                    Text("点左侧名称切换，点右侧调节图标编辑。设置只影响所选预设。")
                }
            }
            Section {
                ForEach(files) { recipe in row(recipe) }
                Button { showingImporter = true } label: {
                    Label("从文件导入", systemImage: "square.and.arrow.down")
                        .frame(minHeight: 38)
                }
            } header: {
                Text("我的预设")
            } footer: {
                Text("支持无界 1.1 配套预设，以及含 prompt_order 的 Tavo JSON。向左滑动已导入的预设可删除整份导入文件。")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PresetBackdrop())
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
            .tint(jade)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingImporter = true } label: {
                        Image(systemName: "square.and.arrow.down")
                    }.accessibilityLabel("导入预设")
                }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json, .plainText, .data]) { result in
                Task { @MainActor in importing(result) }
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

    private var jade: Color { PresetInk.jade(scheme) }

    private func slot(_ id: String) -> Binding<String> {
        Binding(get: { draft.slots[id] ?? "" }, set: { draft.slots[id] = $0.isEmpty ? nil : $0 })
    }

    private var titles: some View {
        Section {
            Text(recipe.label).font(.system(.title3, design: .serif).weight(.bold)).foregroundStyle(jade)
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
            Text("身份")
        } footer: {
            Text("称呼用于替换 {{user}} 和 {{char}}。身份留空时沿用原预设，空白模板不追加人格。")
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
                Text("角色与世界")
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
                Text("文风")
            } footer: {
                Text("默认设置为「\(styleDefault)」。指定一种文风后，其他主文风候选不参与请求，原文不变。")
            }
        }
    }

    private func rule(_ name: String) -> Binding<String> {
        Binding(get: { draft.permissions[name] ?? "" },
                set: { draft.permissions[name] = $0.isEmpty ? nil : $0 })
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
                    Text(entry.1)
                }.pickerStyle(.menu)
            }
        } header: {
            Text("工具权限")
        } footer: {
            Text("仅对已开启工具的模型连接生效。自动按需调用，询问会等待你确认，关闭后不向模型提供该工具。")
        }
    }

    private var memory: some View {
        Section {
            Toggle("请求时读取长期记忆", isOn: Binding(
                get: { draft.readMemory ?? recipe.baseReads },
                set: { draft.readMemory = $0 }
            )).tint(jade)
            if draft.readMemory ?? recipe.baseReads {
                Picker("注入范围", selection: Binding(
                    get: { draft.includeAllMemories == true },
                    set: { draft.includeAllMemories = $0 }
                )) {
                    Text("仅相关与置顶").tag(false)
                    Text("全部可见记忆").tag(true)
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text("记忆")
        } footer: {
            if draft.readMemory ?? recipe.baseReads {
                Text("默认只带入与当前输入有关键词匹配的记忆和置顶内容。全部模式会带入当前对话的所有记忆和个人偏好，可能增加用量。检索工具始终只返回相关与置顶内容。")
            } else {
                Text("已关闭记忆注入和检索工具。自动保存还需开启「长期记忆」页的自动记忆和下方工具权限。")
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
            Text("每轮用量")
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
        .background(PresetBackdrop())
        .tint(jade)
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
        .background(PresetBackdrop())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
