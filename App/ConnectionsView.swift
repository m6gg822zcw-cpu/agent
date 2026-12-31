import Foundation
import SwiftUI

// Shared typography and light treatment for the library, connections and presets.
enum StudioPalette {
    static let violet = Color(red: 0.408, green: 0.325, blue: 0.851)
    static let indigo = Color(red: 0.282, green: 0.400, blue: 0.831)
    static let bright = Color(red: 0.551, green: 0.485, blue: 0.995)
    static let ink = Color(red: 0.114, green: 0.129, blue: 0.235)

    static func title(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.949, green: 0.944, blue: 1.0) : ink
    }

    static func row(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.128, green: 0.132, blue: 0.205) : .white.opacity(0.90)
    }

    static var gradient: LinearGradient {
        LinearGradient(colors: [bright, violet, indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct StudioBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack(alignment: .top) {
            dark ? Ink.night : Ink.paper
            RadialGradient(colors: [StudioPalette.bright.opacity(dark ? 0.22 : 0.17), .clear],
                           center: UnitPoint(x: 0.88, y: 0.02), startRadius: 0, endRadius: 310)
            RadialGradient(colors: [Color.blue.opacity(dark ? 0.11 : 0.085), .clear],
                           center: UnitPoint(x: 0.1, y: 0.15), startRadius: 0, endRadius: 250)
            Canvas { context, size in
                let x = size.width - 46
                let shade = Color.white.opacity(dark ? 0.15 : 0.68)
                for i in 0..<3 {
                    let y = CGFloat(i) * 17
                    var orbit = Path()
                    orbit.move(to: CGPoint(x: x - 218, y: y - 62))
                    orbit.addCurve(to: CGPoint(x: x + 78, y: y + 134),
                                   control1: CGPoint(x: x - 56, y: y - 85),
                                   control2: CGPoint(x: x - 196, y: y + 172))
                    context.stroke(orbit, with: .color(shade), lineWidth: 0.8)
                }
                context.fill(Path(ellipseIn: CGRect(x: x - 91, y: 107, width: 5, height: 5)),
                             with: .color(shade))
            }
            .frame(height: 210)
            .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct StudioHeader: View {
    let title: String
    let summary: String
    let actionLabel: String
    let action: () -> Void
    var disabled = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle(StudioPalette.title(scheme))
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(.subheadline).lineSpacing(3)
                    .foregroundStyle(.secondary).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: action) {
                Image(systemName: "plus").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(StudioPalette.gradient, in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.38), lineWidth: 0.8))
                    .shadow(color: StudioPalette.violet.opacity(0.24), radius: 11, y: 6)
            }
            .accessibilityLabel(actionLabel)
            .buttonStyle(.plain)
            .disabled(disabled)
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

struct StudioGlyph: View {
    let icon: String
    var highlight = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = Ink.accent(scheme)
        ZStack {
            if highlight {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(StudioPalette.gradient)
                    .shadow(color: StudioPalette.violet.opacity(0.14), radius: 5, y: 3)
            } else {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(tint.opacity(scheme == .dark ? 0.15 : 0.085))
            }
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium)).foregroundStyle(highlight ? Color.white : tint)
        }
        .frame(width: 39, height: 39)
        .accessibilityHidden(true)
    }
}

struct StudioSectionTitle: View {
    let title: String
    var detail: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StudioPalette.title(scheme))
            if let detail {
                Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.textCase(nil).padding(.bottom, 3)
    }
}

struct StudioPrimaryLabel: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(StudioPalette.gradient, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    }
}

@MainActor
struct ConnectionsView: View {
    @EnvironmentObject private var external: ExternalTool
    @EnvironmentObject private var search: WebSearch
    @EnvironmentObject private var connections: Connections
    @Environment(\.colorScheme) private var scheme
    @State private var newConnection = false
    @State private var deleteTarget: ModelEndpoint?
    @State private var deletionError: String?

    private var ink: Color { Ink.accent(scheme) }

    private var summary: String {
        guard let active = connections.active else {
            return connections.endpoints.isEmpty ? "添加模型，配置搜索与工具" : "选择一条连接用于对话"
        }
        return "当前模型 · \(active.model)"
    }

    private func toolRow(_ title: String, icon: String, caption: String, enabled: Bool) -> some View {
        HStack(spacing: 13) {
            StudioGlyph(icon: icon, highlight: enabled)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium))
                    .foregroundStyle(StudioPalette.title(scheme))
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 2)
            Text(enabled ? "已开启" : "关闭")
                .font(.caption.weight(.medium))
                .foregroundStyle(enabled ? ink : Color.secondary)
        }
        .padding(.vertical, 7)
    }

    private var utilities: some View {
        Section {
            NavigationLink {
                WebSearchSettings().toolbar(.visible, for: .navigationBar)
            } label: {
                toolRow("联网搜索", icon: "globe.asia.australia", caption: search.config.label,
                        enabled: search.config.enabled)
            }
            NavigationLink {
                ExternalToolView().toolbar(.visible, for: .navigationBar)
            } label: {
                toolRow("自定义 API 工具", icon: "bolt.horizontal", caption: "HTTPS  ·  POST  ·  JSON",
                        enabled: external.config.enabled)
            }
        } header: {
            StudioSectionTitle(title: "搜索与工具")
        } footer: {
            if !search.config.enabled {
                Text("联网搜索已关闭。点「联网搜索」可以重新开启或更换搜索服务。")
            } else if connections.active == nil {
                Text("还没连接模型也可使用「先搜再答」，直接查看搜索结果。")
            } else if connections.active?.toolsEnabled == false {
                Text("当前模型已关闭工具调用。在对话页选择「先搜再答」仍可联网。")
            } else {
                Text("搜索方式可在对话页切换。各项工具权限由当前预设管理。")
            }
        }
        .listRowBackground(StudioPalette.row(scheme))
    }

    @ViewBuilder
    private var services: some View {
        if connections.endpoints.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 13) {
                        StudioGlyph(icon: "cpu")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("接入聊天模型").font(.headline).foregroundStyle(StudioPalette.title(scheme))
                            Text("OpenAI 兼容  ·  Chat Completions").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("填写 API 地址与密钥后，可读取可用的模型列表，或手动指定模型。")
                        .font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { newConnection = true } label: {
                        StudioPrimaryLabel(title: "添加连接", icon: "plus")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 12)
                .listRowBackground(StudioPalette.row(scheme))
            }
        } else {
            Section {
                ForEach(connections.endpoints) { endpoint in
                    endpointRow(endpoint)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { deleteTarget = endpoint } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
                Button { newConnection = true } label: {
                    Label("添加连接", systemImage: "plus.circle")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }
            } header: {
                StudioSectionTitle(title: "模型服务", detail: "\(connections.endpoints.count)")
            } footer: {
                Text("点圆圈切换模型，点名称编辑，左滑删除。")
            }
            .listRowBackground(StudioPalette.row(scheme))
        }
    }

    var body: some View {
        List {
            StudioHeader(title: "连接", summary: summary, actionLabel: "添加连接",
                         action: { newConnection = true })
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3))
            services
            utilities
            Label("API 密钥单独保存在本机钥匙串", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
        .navigationTitle("连接")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .tint(ink)
        .navigationDestination(isPresented: $newConnection) {
            ConnectionEditor(endpoint: ModelEndpoint(), isExisting: false, isActive: connections.active == nil)
        }
        .confirmationDialog("删除连接", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), titleVisibility: .visible, presenting: deleteTarget) { target in
            Button("删除连接和密钥", role: .destructive) {
                do {
                    try connections.delete(target)
                } catch {
                    deletionError = error.localizedDescription
                }
            }
            Button("取消", role: .cancel) {}
        } message: { target in
            Text("将从本机移除“\(target.name)”和对应密钥，不影响聊天记录。")
        }
        .alert("删除失败", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(deletionError ?? "")
        }
    }

    private func endpointRow(_ endpoint: ModelEndpoint) -> some View {
        let isActive = endpoint.id == connections.activeID
        return HStack(spacing: 8) {
            Button {
                connections.select(endpoint)
            } label: {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isActive ? ink : Color.secondary)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isActive ? "当前连接，\(endpoint.name)" : "切换到\(endpoint.name)")
            NavigationLink {
                ConnectionEditor(endpoint: endpoint, isExisting: true, isActive: isActive)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(endpoint.name).font(.headline).lineLimit(2).foregroundStyle(StudioPalette.title(scheme))
                        if isActive {
                            Text("当前")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(ink.opacity(0.10), in: Capsule())
                        }
                    }
                    Text(endpoint.model)
                        .font(.subheadline)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        Image(systemName: "network")
                        Text((try? endpoint.apiRoot().host) ?? "地址待检查")
                            .lineLimit(1)
                        if endpoint.toolsEnabled {
                            Image(systemName: "wrench.and.screwdriver").accessibilityLabel("允许工具")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 7)
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 16))
    }
}

@MainActor
private struct ConnectionEditor: View {
    private enum Probe { case models, chat }
    private struct Notice {
        let message: String
        let failed: Bool
    }

    @EnvironmentObject private var connections: Connections
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft: ModelEndpoint
    @State private var secret = ""
    @State private var clear = false
    @State private var makeActive: Bool
    @State private var modelIDs: [String] = []
    @State private var operation: Probe?
    @State private var requestTask: Task<Void, Never>?
    @State private var notice: Notice?
    @State private var errorMessage: String?
    let isExisting: Bool
    let isActive: Bool

    init(endpoint: ModelEndpoint, isExisting: Bool, isActive: Bool) {
        _draft = State(initialValue: endpoint)
        _makeActive = State(initialValue: isActive)
        self.isExisting = isExisting
        self.isActive = isActive
    }

    private var ink: Color { Ink.accent(scheme) }
    private var busy: Bool { operation != nil }

    var body: some View {
        Form {
            serviceSection.disabled(busy)
            modelSection
            optionsSection.disabled(busy)
            testSection
        }
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(isExisting ? "编辑连接" : "添加连接")
        .toolbar(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .tint(ink)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存", action: save)
                    .fontWeight(.semibold)
                    .disabled(busy)
            }
        }
        .alert("连接设置", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: draft.baseURL) { _ in
            // A key typed for one address must not be reused after changing the target.
            secret = ""
            resetModels()
        }
        .onChange(of: secret) { _ in resetModels() }
        .onChange(of: clear) { _ in resetModels() }
        .onChange(of: draft.model) { _ in notice = nil }
        .onChange(of: draft.stream) { _ in notice = nil }
        .onDisappear { cancelProbe() }
    }

    private var serviceSection: some View {
        Section {
            LabeledContent("连接名称") {
                TextField("例如，主模型", text: $draft.name)
                    .multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 9) {
                Label("API 地址", systemImage: "link").font(.subheadline.weight(.medium))
                TextField("https://api.example.com/v1", text: $draft.baseURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API 地址")
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 9) {
                Label("API Key", systemImage: "key").font(.subheadline.weight(.medium))
                SecureField(isExisting ? "留空保留原密钥" : "输入密钥，本机可留空", text: $secret)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API 密钥")
                    .privacySensitive()
                    .disabled(clear)
                if isExisting {
                    Toggle("保存时移除原密钥", isOn: $clear)
                        .font(.subheadline)
                        .onChange(of: clear) { value in if value { secret = "" } }
                }
            }
            .padding(.vertical, 4)
        } header: {
            StudioSectionTitle(title: "模型服务")
        } footer: {
            Text("兼容 OpenAI 格式。请填写 HTTPS 根地址或完整聊天地址，HTTP 仅限本机。更换地址后需重新输入密钥。")
        }
    }

    private var modelSection: some View {
        Section {
            HStack {
                Text("模型").fontWeight(.medium)
                Spacer()
                if operation == .models {
                    ProgressView().controlSize(.small)
                    Button("取消", action: cancelProbe).buttonStyle(.borderless)
                } else {
                    Button { begin(.models) } label: {
                        Label("获取列表", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                }
            }
            if !modelIDs.isEmpty {
                NavigationLink {
                    ConnectionModelPicker(ids: modelIDs, model: $draft.model)
                } label: {
                    LabeledContent("选择模型", value: "共 \(modelIDs.count) 个")
                }
                .disabled(busy)
            }
            TextField("输入模型 ID", text: $draft.model)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel("模型 ID")
                .disabled(busy)
        } footer: {
            Text("如果服务没有提供模型列表，可以手动填写准确的模型 ID。")
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle(isOn: $draft.stream) { Label("流式输出", systemImage: "text.alignleft") }
            Toggle(isOn: $draft.toolsEnabled) { Label("允许调用工具", systemImage: "wrench") }
            if !isActive {
                Toggle("保存后设为当前连接", isOn: $makeActive)
            }
        } footer: {
            Text("关闭工具调用后，模型不会自动搜索。你仍可在对话页选择「先搜再答」。")
        }
    }

    private var testSection: some View {
        Section {
            if busy {
                HStack {
                    ProgressView()
                    Text(operation == .models ? "正在读取模型列表" : "正在测试连接")
                        .font(.subheadline)
                    Spacer()
                    Button("取消", action: cancelProbe).buttonStyle(.borderless)
                }
            } else {
                Button { begin(.chat) } label: {
                    StudioPrimaryLabel(title: "测试连接", icon: "bolt.horizontal.circle")
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if let notice {
                Label(notice.message, systemImage: notice.failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(notice.failed ? Color.red : ink)
                    .listRowBackground(Color.clear)
            }
        } footer: {
            Text("测试会向所选模型发送一条简短消息，可能消耗 API 额度。不会附带预设或聊天历史。")
        }
    }

    private func save() {
        do {
            try connections.save(draft, replacement: secret, clear: clear, makeActive: makeActive)
            secret = ""
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetModels() {
        modelIDs = []
        notice = nil
    }

    private func cancelProbe() {
        requestTask?.cancel()
        requestTask = nil
        operation = nil
    }

    private func begin(_ kind: Probe) {
        guard !busy else { return }
        notice = nil
        operation = kind
        requestTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    operation = nil
                    requestTask = nil
                }
            }
            do {
                switch kind {
                case .models:
                    let ids = try await connections.models(draft, replacement: secret, clear: clear)
                    try Task.checkCancellation()
                    modelIDs = ids
                    notice = Notice(message: "已获取 \(ids.count) 个模型，可在上方选择。", failed: false)
                case .chat:
                    try await connections.test(draft, replacement: secret, clear: clear)
                    try Task.checkCancellation()
                    notice = Notice(message: "模型已正常回复。", failed: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? ModelAPIError)?.errorDescription ?? "连接未完成，请检查设置。"
                notice = Notice(message: message, failed: true)
                if kind == .models { errorMessage = message }
            }
        }
    }
}

@MainActor
private struct ConnectionModelPicker: View {
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    @Binding var model: String
    @State private var filter = ""

    init(ids: [String], model: Binding<String>) {
        self.ids = ids
        _model = model
    }

    private var matches: [String] {
        filter.isEmpty ? ids : ids.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        List {
            if matches.isEmpty {
                Text("未找到匹配的模型。").foregroundStyle(.secondary)
            }
            ForEach(matches, id: \.self) { id in
                Button {
                    model = id
                    dismiss()
                } label: {
                    HStack {
                        Text(id).foregroundStyle(.primary)
                        Spacer()
                        if id == model { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .navigationTitle("选择模型")
        .toolbar(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(StudioBackdrop())
        .searchable(text: $filter, prompt: "搜索模型 ID")
    }
}
