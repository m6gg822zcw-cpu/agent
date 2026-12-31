import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Artwork labels are local preferences. They never select a model or connection.
enum CompanionModel: String, CaseIterable, Identifiable {
    case deepseek, gemini, claude, chatgpt, grok, kimi, qwen, doubao

    var id: String { rawValue }
    var title: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .grok: return "Grok"
        case .kimi: return "Kimi"
        case .qwen: return "通义千问"
        case .doubao: return "豆包"
        }
    }

    static let initial = "deepseek-chibi"
    static func model(for skin: String) -> CompanionModel? {
        allCases.first { skin == $0.rawValue + "-chibi" || skin == $0.rawValue + "-standard" }
    }
}

enum CompanionMotion: Int, CaseIterable {
    case idle, right, left, wave, jump, failed, waiting, work, review

    // Codex 8 × 9 atlas. Empty cells must not be played as frames.
    var milliseconds: [UInt64] {
        switch self {
        case .idle: return [280, 110, 110, 140, 140, 320]
        case .right, .left: return [120, 120, 120, 120, 120, 120, 120, 220]
        case .wave: return [140, 140, 140, 280]
        case .jump: return [140, 140, 140, 140, 280]
        case .failed: return [140, 140, 140, 140, 140, 140, 140, 240]
        case .waiting: return [150, 150, 150, 150, 150, 260]
        case .work: return [120, 120, 120, 120, 120, 220]
        case .review: return [150, 150, 150, 150, 150, 280]
        }
    }

    static func from(_ status: String) -> Self {
        if status.contains("失败") || status.contains("出错") { return .failed }
        if status.contains("等待") || status.contains("确认") || status.contains("暂停") { return .waiting }
        if status.contains("完成") { return .jump }
        if status.contains("思考") || status.contains("审查") || status.contains("核对") { return .review }
        if status.contains("搜索") || status.contains("调用") || status.contains("生成") || status.contains("执行") { return .work }
        return .idle
    }
}

// CGImage is immutable. One shared atlas is retained, never a full set of models.
struct CompanionImage: @unchecked Sendable {
    let cgImage: CGImage
    let isSheet: Bool

    func cell(_ motion: CompanionMotion, _ column: Int) -> CGImage? {
        if !isSheet { return cgImage }
        let w = cgImage.width / 8
        let h = cgImage.height / 9
        return cgImage.cropping(to: CGRect(x: CGFloat(column * w), y: CGFloat(motion.rawValue * h),
                                           width: CGFloat(w), height: CGFloat(h)))
    }
}

actor CompanionMedia {
    static let shared = CompanionMedia()
    private var last: (key: String, image: CompanionImage)?

    private func avatarURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        return dir.appendingPathComponent("WujieCompanion.png")
    }

    func load(skin: String, revision: String) -> CompanionImage? {
        let key = skin == "custom" ? "custom-" + revision : skin
        if let last, last.key == key { return last.image }
        last = nil
        let url: URL?
        if skin == "custom" {
            url = try? avatarURL()
        } else {
            guard CompanionModel.model(for: skin) != nil else { return nil }
            url = Bundle.main.url(forResource: skin, withExtension: "webp")
                ?? Bundle.main.url(forResource: skin, withExtension: "webp", subdirectory: "Pets")
                ?? Bundle.main.url(forResource: skin, withExtension: "webp", subdirectory: "Resources/Pets")
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        if skin != "custom", (cg.width % 8 != 0 || cg.height % 9 != 0) { return nil }
        let image = CompanionImage(cgImage: cg, isSheet: skin != "custom")
        last = (key, image)
        return image
    }

    /// Keep only a downsampled, orientation-corrected PNG, without the source photo metadata.
    func saveAvatar(_ data: Data) throws -> String {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        try (output as Data).write(to: avatarURL(), options: [.atomic, .completeFileProtection])
        last = nil
        return UUID().uuidString
    }

    func removeAvatar() throws {
        let path = try avatarURL()
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        last = nil
    }
}

struct CompanionSprite: View {
    let skin: String
    let motion: CompanionMotion
    var preview = false

    @AppStorage("pet.photoRevision") private var revision = ""
    @AppStorage("pet.reduceMotion") private var quietMotion = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var frame: CGImage?
    @State private var error = false

    private var animated: Bool { !systemReduceMotion && !quietMotion }
    private var key: String {
        [skin, revision, String(motion.rawValue), String(animated), String(scene == .active)].joined(separator: ":")
    }

    var body: some View {
        Group {
            if let frame {
                Image(decorative: frame, scale: 1, orientation: .up)
                    .resizable().interpolation(.high).scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: skin == "custom" ? 16 : 0))
            } else if error {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title2).foregroundStyle(.secondary)
                    .padding(8).background(.regularMaterial, in: Circle())
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: key) {
            guard scene == .active else { return }
            let art = await CompanionMedia.shared.load(skin: skin, revision: revision)
            guard !Task.isCancelled else { return }
            error = art == nil
            guard let art else { frame = nil; return }
            guard animated && art.isSheet else { frame = art.cell(motion, 0); return }
            var row = motion
            while !Task.isCancelled {
                for (index, delay) in row.milliseconds.enumerated() {
                    guard !Task.isCancelled else { return }
                    frame = art.cell(row, index)
                    do { try await Task.sleep(nanoseconds: delay * 1_000_000) }
                    catch { return }
                }
                if !preview && (row == .jump || row == .wave || row == .failed) { row = .idle }
            }
        }
    }
}

/// Attach to the chat viewport, excluding toolbars, the composer and its popovers.
struct CompanionOverlay: View {
    let status: String
    let onTap: () -> Void

    @AppStorage("pet.enabled") private var enabled = true
    @AppStorage("pet.skin") private var skin = CompanionModel.initial
    @AppStorage("pet.size") private var size = 84.0
    @AppStorage("pet.rightEdge") private var right = false
    @AppStorage("pet.heightRatio") private var ratio = 0.96
    @AppStorage("pet.showStatus") private var showStatus = true
    @AppStorage("pet.reduceMotion") private var quietMotion = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @GestureState private var delta: CGSize? = nil
    @State private var tapped = false
    @State private var tapCount = 0

    var body: some View {
        if enabled {
            GeometryReader { geo in
                if min(geo.size.width, geo.size.height) >= 48 {
                    stage(geo.size)
                }
            }
        }
    }

    private func stage(_ bounds: CGSize) -> some View {
        let margin: CGFloat = 2
        let side = min(max(CGFloat(size), 48), min(bounds.width, bounds.height) - 2 * margin)
        let dx = max(0, bounds.width - side - 2 * margin)
        let dy = max(0, bounds.height - side - 2 * margin)
        let originX = right ? dx : 0
        let originY = min(max(0, CGFloat(ratio)), 1) * dy
        let x = min(dx, max(0, originX + (delta?.width ?? 0)))
        let y = min(dy, max(0, originY + (delta?.height ?? 0)))
        let motion: CompanionMotion = {
            if let delta { return delta.width >= 0 ? .right : .left }
            if tapped { return .wave }
            return .from(status)
        }()
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($delta) { movement, offset, _ in offset = movement.translation }
            .onEnded { movement in
                right = originX + movement.translation.width >= dx / 2
                if dy > 0 { ratio = Double(min(1, max(0, (originY + movement.translation.height) / dy))) }
            }
        let tap = TapGesture().onEnded { _ in
            tapped = true
            tapCount += 1
            onTap()
        }
        let reduce = quietMotion || systemReduceMotion
        return ZStack(alignment: .topLeading) {
            if showStatus && !status.isEmpty && status != "待机" && delta == nil && dx > 76 {
                Text(status)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(width: min(180, dx - 6), height: side, alignment: right ? .trailing : .leading)
                    .clipped()
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .offset(x: right ? dx - min(180, dx - 6) - 2 : side + margin + 4, y: y + margin)
            }
            CompanionSprite(skin: skin, motion: motion)
                .frame(width: side, height: side)
                .contentShape(Ellipse())
                .gesture(drag.exclusively(before: tap))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("桌宠，" + (CompanionModel.model(for: skin)?.title ?? "自选图片"))
                .accessibilityValue(status)
                .accessibilityHint("轻点打开快捷菜单，拖动可以换位置")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onTap() }
                .accessibilityAction(named: Text(right ? "移到左侧" : "移到右侧")) { right.toggle() }
                .task(id: tapCount) {
                    guard tapped else { return }
                    do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
                    tapped = false
                }
                .offset(x: margin + x, y: margin + y)
                .animation(reduce || delta != nil ? nil : .easeOut(duration: 0.22), value: delta == nil)
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
    }
}
