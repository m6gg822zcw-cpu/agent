import Foundation
import SwiftUI

private enum ConnectionInk {
    static let jade = Color(red: 0.08, green: 0.36, blue: 0.31)

    static func tint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.50, green: 0.84, blue: 0.75) : jade
    }

    static func paper(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.054, green: 0.087, blue: 0.086)
                        : Color(red: 0.977, green: 0.972, blue: 0.951)
    }
}

private struct ConnectionBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let paper = ConnectionInk.paper(scheme)
        let jade = ConnectionInk.tint(scheme)
        ZStack(alignment: .top) {
            paper
            Canvas { context, size in
                let w = size.width
                let h = size.height
                let sun = CGRect(x: w * 0.73, y: h * 0.20, width: 56, height: 56)
                context.fill(Path(ellipseIn: sun), with: .color(Color.orange.opacity(0.11)))
                for layer in 0..<3 {
                    let rise = CGFloat(layer) * 0.12
                    var hills = Path()
                    hills.move(to: CGPoint(x: 0, y: h))
                    hills.addLine(to: CGPoint(x: 0, y: h * (0.42 + rise)))
                    for location in 1...66 {
                        let x = CGFloat(location) / 66
                        let wave = sin(x * 11 + CGFloat(layer) * 2) * 0.062
                        let ridge = sin(x * 26 + CGFloat(layer)) * 0.027 + cos(x * 83) * 0.011
                        let y = 0.45 + rise + wave + ridge
                        hills.addLine(to: CGPoint(x: w * x, y: h * y))
                    }
                    hills.addLine(to: CGPoint(x: w, y: h))
                    hills.closeSubpath()
                    context.fill(hills, with: .linearGradient(
                        Gradient(colors: [jade.opacity(0.09), jade.opacity(0)]),
                        startPoint: CGPoint(x: 0, y: h * (0.34 + rise)),
                        endPoint: CGPoint(x: 0, y: h * (0.73 + rise))
                    ))
                }
            }
            .frame(height: 280)
            .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

@MainActor
struct ConnectionsView: View {
    @EnvironmentObject private var external: ExternalTool
    @EnvironmentObject private var connections: Connections
    @Environment(\.colorScheme) private var scheme
    @State private var newConnection = false
    @State private var deleteTarget: ModelEndpoint?
    @State private var deletionError: String?

    private var ink: Color { ConnectionInk.tint(scheme) }

    var body: some View {
        List {
            if connections.endpoints.isEmpty {
                intro
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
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
                } header: {
                    Text("我的模型服务")
                } footer: {
                    Text("轻点左侧圆圈切换当前连接。点名称编辑设置，向左滑动可删除。")
                }
            }

            Section {
                Button { newConnection = true } label: {
                    Label("添加连接", systemImage: "plus.circle.fill")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
            } footer: {
                Text("支持 OpenAI 兼容的 Chat Completions 接口。每条连接的 API Key 单独保存在本机钥匙串。")
            }
            Section {
                NavigationLink { ExternalToolView() } label: {
                    HStack {
                        Label("自定义 API 工具", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        Text(external.config.enabled ? "开启" : "关闭")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("外部工具") } footer: {
                Text("工具有独立地址和密钥。可在当前预设中选择自动、询问或关闭。")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ConnectionBackdrop())
        .navigationTitle("连接")
        .tint(ink)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { newConnection = true } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加连接")
            }
        }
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

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "network")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(ink)
                .frame(width: 62, height: 62)
                .background(ink.opacity(0.10), in: Circle())
            Text("接入你喜欢的模型")
                .font(.title2.weight(.semibold))
            Text("填写服务地址和密钥，获取可用模型，或直接输入模型 ID。保存后就能从对话页开始。")
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 22)
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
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
                        Text(endpoint.name).font(.headline).lineLimit(2)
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

    private var ink: Color { ConnectionInk.tint(scheme) }
    private var busy: Bool { operation != nil }

    var body: some View {
        Form {
            serviceSection.disabled(busy)
            modelSection
            optionsSection.disabled(busy)
            testSection
        }
        .scrollContentBackground(.hidden)
        .background(ConnectionBackdrop())
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(isExisting ? "编辑连接" : "添加连接")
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
            LabeledContent("接口协议", value: "OpenAI 兼容")
            VStack(alignment: .leading, spacing: 9) {
                Text("API 地址").font(.subheadline.weight(.medium))
                TextField("https://api.example.com/v1", text: $draft.baseURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API 地址")
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 9) {
                Text("API Key").font(.subheadline.weight(.medium))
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
        } footer: {
            Text("填写服务根地址或完整聊天地址。外部服务使用 HTTPS，HTTP 仅限本机回环地址。更换地址后须重新指定密钥。")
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
            Toggle("流式输出", isOn: $draft.stream)
            Toggle("允许调用工具", isOn: $draft.toolsEnabled)
            if !isActive {
                Toggle("保存后设为当前连接", isOn: $makeActive)
            }
        } footer: {
            Text("开启工具调用后，可用工具由当前工作区和预设决定。")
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
                    Label("测试连接", systemImage: "bolt.horizontal.circle")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(ConnectionInk.jade, in: Capsule())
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
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(ConnectionBackdrop())
        .searchable(text: $filter, prompt: "搜索模型 ID")
    }
}
