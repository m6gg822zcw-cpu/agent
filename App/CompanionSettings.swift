import SwiftUI
import PhotosUI

struct CompanionSettings: View {
    @AppStorage("pet.enabled") private var enabled = true
    @AppStorage("pet.skin") private var skin = CompanionModel.initial
    @AppStorage("pet.size") private var size = 84.0
    @AppStorage("pet.rightEdge") private var right = false
    @AppStorage("pet.heightRatio") private var ratio = 0.96
    @AppStorage("pet.showStatus") private var showStatus = true
    @AppStorage("pet.reduceMotion") private var quietMotion = false
    @AppStorage("pet.photoRevision") private var revision = ""
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var previewMotion = CompanionMotion.idle
    @State private var importing = false
    @State private var confirmRemoval = false
    @State private var failure: String?

    private var jade: Color {
        scheme == .dark ? Color(red: 0.42, green: 0.85, blue: 0.72)
                        : Color(red: 0.07, green: 0.40, blue: 0.32)
    }

    private var model: Binding<String> {
        Binding(get: {
            CompanionModel.model(for: skin)?.rawValue ?? (skin == "custom" ? "custom" : "deepseek")
        }, set: { choice in
            if choice == "custom" {
                skin = "custom"
            } else {
                skin = choice + (skin.hasSuffix("-standard") ? "-standard" : "-chibi")
            }
        })
    }

    private var isChibi: Binding<Bool> {
        Binding(get: { !skin.hasSuffix("-standard") }, set: { chibi in
            if let character = CompanionModel.model(for: skin) {
                skin = character.rawValue + (chibi ? "-chibi" : "-standard")
            }
        })
    }

    var body: some View {
        Form {
            Section {
                portrait
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                Toggle("在应用内显示桌宠", isOn: $enabled)
            } footer: {
                Text("轻点打开快捷菜单，拖动后贴近屏幕两侧。桌宠只显示任务状态，不会切换聊天模型或发起请求。")
            }
            Section("外观") {
                Picker("形象", selection: model) {
                    ForEach(CompanionModel.allCases) { item in
                        Text(item.title).tag(item.rawValue)
                    }
                    if !revision.isEmpty || skin == "custom" {
                        Text("自选图片").tag("custom")
                    }
                }
                if skin != "custom" {
                    Picker("造型", selection: isChibi) {
                        Text("Q 版").tag(true)
                        Text("标准版").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Picker("预览动作", selection: $previewMotion) {
                        ForEach(CompanionMotion.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }
                VStack(spacing: 8) {
                    HStack {
                        Text("大小")
                        Spacer()
                        Text("\(Int(size)) pt").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $size, in: 48...144, step: 4)
                        .accessibilityLabel("桌宠大小")
                        .accessibilityValue("\(Int(size)) 点")
                }
                .padding(.vertical, 4)
            }
            Section {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    HStack {
                        Label(revision.isEmpty ? "选取照片" : "更换照片", systemImage: "photo.on.rectangle")
                        Spacer()
                        if importing { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(importing)
                if !revision.isEmpty {
                    if skin != "custom" {
                        Button("使用已保存的照片") { skin = "custom" }
                    }
                    Button("移除已保存的照片", role: .destructive) { confirmRemoval = true }
                        .disabled(importing)
                }
            } header: {
                Text("自选图片")
            } footer: {
                Text("照片以静态形象显示。只在应用目录保存一张缩小的副本，更换时覆盖旧副本，不修改相册原图。")
            }
            Section {
                Toggle("显示任务状态", isOn: $showStatus)
                Toggle("减弱动态效果", isOn: $quietMotion)
                Button("恢复默认位置与大小") {
                    right = false
                    ratio = 0.96
                    size = 84
                }
            } footer: {
                if systemReduceMotion {
                    Text("系统已启用减弱动态效果，当前只显示各动作的首帧。")
                }
            }
            attribution
        }
        .tint(jade)
        .navigationTitle("桌宠")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: selectedPhoto) {
            guard let selectedPhoto else { return }
            await importPhoto(selectedPhoto)
        }
        .confirmationDialog("移除自选图片？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除应用内副本", role: .destructive) { Task { await removePhoto() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不会删除相册原图。")
        }
        .alert("桌宠图片", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var portrait: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [jade.opacity(0.035), jade.opacity(0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color.orange.opacity(scheme == .dark ? 0.12 : 0.1))
                .frame(width: 120, height: 120)
                .offset(x: 18, y: -25)
            Ellipse()
                .fill(jade.opacity(0.14))
                .frame(width: CGFloat(size) * 0.84, height: 8)
                .blur(radius: 3)
                .padding(.bottom, 14)
            CompanionSprite(skin: skin, motion: previewMotion, preview: true)
                .frame(width: CGFloat(size), height: CGFloat(size))
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 174)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("桌宠预览")
        .accessibilityValue(CompanionModel.model(for: skin)?.title ?? "自选图片")
    }

    private var attribution: some View {
        Section("画师与授权") {
            VStack(alignment: .leading, spacing: 7) {
                Text("内置形象绘制　ZipZipPipe").font(.subheadline.weight(.medium))
                Text("仅限个人非商业使用。DeepSeek 的鲸鱼原设来自上善，相关素材另遵循 CC BY-NC-SA 4.0。各形象均为同人作品，与对应模型厂商无官方关联。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            if let url = URL(string: "https://github.com/savanna0425/llm-pet/blob/main/NOTICE.md") {
                Link("查看素材来源与使用条件", destination: url)
            }
        }
    }

    @MainActor
    private func importPhoto(_ item: PhotosPickerItem) async {
        importing = true
        defer {
            importing = false
            selectedPhoto = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Task.checkCancellation()
            let token = try await CompanionMedia.shared.saveAvatar(data)
            revision = token
            skin = "custom"
        } catch {
            if !Task.isCancelled { failure = "未能读取或保存照片，请换一张图片再试。" }
        }
    }

    @MainActor
    private func removePhoto() async {
        do {
            try await CompanionMedia.shared.removeAvatar()
            if skin == "custom" { skin = CompanionModel.initial }
            revision = ""
        } catch {
            failure = "无法移除图片，请稍后再试。"
        }
    }
}

private extension CompanionMotion {
    var title: String {
        switch self {
        case .idle: return "待机"
        case .right: return "向右跑"
        case .left: return "向左跑"
        case .wave: return "挥手"
        case .jump: return "跳跃"
        case .failed: return "失败"
        case .waiting: return "等待"
        case .work: return "工作"
        case .review: return "审查"
        }
    }
}
