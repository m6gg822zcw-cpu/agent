import SwiftUI
import UIKit

enum Ink {
    static let paper = Color(red:0.966,green:0.966,blue:0.993)
    static let night = Color(red:0.061,green:0.066,blue:0.118)
    static let ruby = Color(red:0.84,green:0.22,blue:0.35)
    static func accent(_ scheme:ColorScheme) -> Color {
        scheme == .dark ? Color(red:0.75,green:0.72,blue:1.0) : StudioPalette.violet
    }
}

enum HomeIllustration {
    static let wisteria = load("Wisteria")
    static let waterside = load("Waterside")
    private static func load(_ name:String) -> UIImage? {
        guard let url = Bundle.main.url(forResource:name,withExtension:"jpg") else {return nil}
        return UIImage(contentsOfFile:url.path)
    }
}

@main @MainActor
struct WujieApp: App {
    @StateObject private var archive = Archive()
    @StateObject private var connections = Connections()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var run = RunController()
    @StateObject private var external = ExternalTool()
    @StateObject private var webSearch = WebSearch()

    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(archive)
                .environmentObject(connections)
                .environmentObject(profiles)
                .environmentObject(external)
                .environmentObject(run)
                .environmentObject(webSearch)
        }
    }
}

@MainActor
struct Home: View {
    @EnvironmentObject private var archive: Archive
    @EnvironmentObject private var run: RunController
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var profiles: ProfileStore
    @State private var tab = 0
    @State private var fileNotice: String?
    @State private var received: Recipe?
    @State private var loading = false

    private func openDocument(_ url:URL) {
        guard url.isFileURL else { return }
        guard !loading else { return }
        fileNotice = nil
        received = nil
        guard !run.busy else {
            fileNotice = "请等待当前操作结束，再打开预设文件。"
            return
        }
        loading = true
        tab = 0
        Task { @MainActor in
            defer { loading = false }
            do {
                let id = try await profiles.importDocument(url)
                received = profiles.recipe(id)
            } catch {
                fileNotice = error.localizedDescription
            }
        }
    }

    // A system Open In request can arrive above a sheet or a tool prompt.
    // Keep the receipt until the user has actually dismissed it.
    @ViewBuilder private var documentResult:some View {
        if !loading && (fileNotice != nil || received != nil) {
            HStack(spacing:12) {
                Image(systemName:fileNotice == nil ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(Ink.accent(scheme))
                if let fileNotice { Text(fileNotice).font(.footnote) }
                else if let item = received {
                    VStack(alignment:.leading,spacing:3) {
                        Text("已导入预设").font(.footnote.weight(.semibold))
                        Text(item.label).font(.caption).lineLimit(2)
                    }
                    Spacer(minLength:1)
                    Button("新对话"){
                        archive.newChat(profile:item.id)
                        received=nil
                    }.font(.footnote.weight(.semibold)).disabled(run.busy || archive.isReadOnly)
                }
                Button {
                    received=nil
                    fileNotice=nil
                } label: {
                    Image(systemName:"xmark.circle.fill").frame(width:32,height:36)
                }.foregroundStyle(.secondary).accessibilityLabel("关闭导入提示")
            }.padding(.horizontal,15).padding(.vertical,12)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                .shadow(color:.black.opacity(0.09),radius:10,y:5)
                .padding(.horizontal,14)
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            ChatRoom(tab: $tab).tabItem { Label("对话",systemImage:"bubble.left.and.bubble.right.fill") }.tag(0)
            NavigationStack { RunView() }.id(archive.selectedID).tabItem { Label("任务",systemImage:"waveform.path.ecg") }.tag(1)
            NavigationStack { MemoryView().disabled(run.busy) }
                .tabItem { Label("记忆",systemImage:"square.3.layers.3d") }.tag(2)
            NavigationStack { ConnectionsView().disabled(run.busy) }
                .tabItem { Label("连接",systemImage:"slider.horizontal.3") }.tag(3)
        }
        .onOpenURL(perform: openDocument)
        .overlay {
            if loading {
                ProgressView("导入中").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius:20))
            }
        }
        .overlay(alignment:.top) { documentResult }
        .onChange(of:archive.selectedID) { id in run.clearIfNeeded(for:id) }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-WujieConnections") { tab=3 } }
        #endif
        .tint(Ink.accent(scheme))
        .alert("允许调用工具？",isPresented:Binding(get:{run.confirmation != nil},set:{_ in})) {
            Button("拒绝",role:.cancel) { run.decide(false) }
            Button("允许这一次") { run.decide(true) }
        } message: { Text(run.confirmation ?? "") }
    }
}

private enum Panel: String, Identifiable {
    case history, presets, pet, note, search
    var id:String {rawValue}
}

@MainActor
struct ChatRoom: View {
    @Binding var tab:Int
    @EnvironmentObject private var run:RunController
    @EnvironmentObject private var archive:Archive
    @EnvironmentObject private var profiles:ProfileStore
    @EnvironmentObject private var connections:Connections
    @EnvironmentObject private var external:ExternalTool
    @EnvironmentObject private var search:WebSearch
    @AppStorage("home.art") private var artwork = "Wisteria"
    @AppStorage("search.mode.v1") private var mode:SearchMode = .auto
    @Environment(\.colorScheme) private var scheme
    @FocusState private var typing:Bool
    @State private var panel:Panel?
    @State private var text = ""
    @State private var drafts:[UUID:String] = [:]
    @State private var toast:String?
    @State private var petMenu = false
    @AppStorage("pet.enabled") private var petEnabled = true
    @AppStorage("pet.size") private var petSize = 84.0

    private var current:Conversation {archive.current}
    private var isCurrent:Bool { run.sessionID == current.id }
    private var welcome:Bool {current.messages.isEmpty && !typing}
    private var accent:Color { Ink.accent(scheme) }
    private var ink:Color { StudioPalette.title(scheme) }
    private var dim:Bool { scheme == .dark }
    private var webPermission: String {
        profiles.options(current.profile).permissions["web_search"] ?? profile?.bases["web_search"] ?? profile?.baseDefault ?? "off"
    }
    private var searchAvailable: Bool { search.config.enabled && webPermission != "off" }
    private var modeTitle: String {
        if !searchAvailable || mode == .off { return SearchMode.off.label }
        if mode == .first { return connections.active == nil ? "直接搜索" : mode.label }
        return connections.active?.toolsEnabled == true ? mode.label : "联网搜索"
    }
    private var placeholder: String {
        if searchAvailable && mode == .first {
            return connections.active == nil ? "输入关键词，直接查看网页" : "输入问题，先搜索再回答"
        }
        return "想聊点什么？"
    }
    private var profile:Recipe? { profiles.recipe(current.profile) }
    private var typed:Bool { !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var stage:String {
        guard isCurrent else {return "待机"}
        if run.busy {
            if run.searching {return "搜索中"}
            if run.confirmation != nil {return "等待确认"}
            if !run.streamText.isEmpty {return "生成中"}
            if run.stage.contains("工具") || run.stage.contains("调用") {return "调用工具"}
            return "思考中"
        }
        if run.issue != nil {return "出错了"}
        return run.stage == "已完成" ? "已完成" : "待机"
    }
    private func present(_ p:Panel) {
        typing = false
        panel = p
    }
    private func submit(preview:Bool) {
        guard typed && !run.busy else {return}
        typing = false
        if !preview && mode == .first && !searchAvailable {
            present(search.config.enabled ? .presets : .search)
            return
        }
        if !preview && mode != .first && connections.active == nil {
            toast = "先添加模型连接，输入内容会保留"
            tab = 3
            return
        }
        run.send(text,archive:archive,profiles:profiles,connections:connections,external:external,search:search,mode:mode,previewOnly:preview)
        if preview {tab = 1}
        else if run.busy {text = ""}
    }
    var body:some View {
        VStack(spacing:0) {
            header
            ZStack {
                if welcome { greeting }
                else { transcript }
                if !typing && tab == 0 && panel == nil {
                    CompanionOverlay(status:stage) { petMenu = true }.padding(.horizontal,10)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            if welcome { shortcuts }
            notice
            composer
        }
        .background(backdrop)
        .sheet(item:$panel) { item in
            NavigationStack {
                switch item {
                case .history: ConversationList()
                case .search:
                    WebSearchSettings()
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消"){panel=nil} } }
                case .presets: PresetsView()
                case .pet:
                    CompanionSettings()
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成"){panel=nil} } }
                case .note: QuickMemory(initial:text)
                }
            }.tint(accent)
        }
        .confirmationDialog("桌宠",isPresented:$petMenu,titleVisibility:.visible) {
            Button("切换形象与动作") {present(.pet)}.disabled(run.busy)
            Button("查看任务") {tab=1}
            Button("隐藏桌宠") {petEnabled=false}
            Button("取消",role:.cancel){}
        }
        .onChange(of:archive.selectedID) { id in
            text = drafts[id] ?? (current.messages.last?.draft == true ? current.messages.last?.text ?? "" : "")
            toast = nil
        }
        .onChange(of:text){ value in drafts[current.id]=value }
        .onChange(of:archive.sessions.count){ _ in
            let ids=Set(archive.sessions.map(\.id))
            drafts=drafts.filter{ ids.contains($0.key) }
        }
        .onChange(of:run.retryText){ value in
            if isCurrent,let value,text.isEmpty {text=value}
        }
        .onAppear {
            if text.isEmpty, !run.busy, let line=current.messages.last,line.draft {text=line.text}
        }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-WujieWaterside") {artwork="Waterside"}
            if args.contains("-WujieSearchSettings") { present(.search) }
            if args.contains("-WujiePresets") { present(.presets) }
            if args.contains("-WujieSearchCheck"), current.messages.isEmpty, connections.active == nil {
                mode = .first
                text = "SwiftUI"
                submit(preview:false)
            }
        }
        #endif
        .onChange(of:tab){ _ in typing=false }
        .task(id:toast) {
            guard toast != nil else{return}
            do {try await Task.sleep(nanoseconds:2_800_000_000);toast=nil} catch {}
        }
    }
    private var backdrop:some View {
        GeometryReader { box in
            let w = box.size.width
            let h = min(box.size.height * 0.83, w * 1.33)
            let base = dim ? Ink.night : Ink.paper
            ZStack(alignment:.top) {
                base
                if welcome && artwork != "Plain",
                   let art = artwork == "Waterside" ? HomeIllustration.waterside : HomeIllustration.wisteria {
                    Image(uiImage:art).renderingMode(.original).resizable()
                        .aspectRatio(contentMode:.fill)
                        .frame(width:w,height:h,alignment:artwork == "Waterside" ? .center : .trailing)
                        .clipped()
                        .overlay(dim ? Ink.night.opacity(0.34) : Color.clear)
                        .overlay(LinearGradient(colors:[dim ? Ink.night.opacity(0.83) : .white.opacity(0.24), .clear],
                                                startPoint:.leading,endPoint:UnitPoint(x:0.65,y:0.5)))
                        .overlay(LinearGradient(stops:[
                            .init(color:base.opacity(0),location:0),
                            .init(color:base.opacity(0),location:0.69),
                            .init(color:base,location:1)],
                            startPoint:.top,endPoint:.bottom))
                } else {
                    RadialGradient(colors:[accent.opacity(0.135),.clear],center:.topTrailing,startRadius:1,endRadius:360)
                }
                if welcome {
                    RadialGradient(colors:[Color(red:0.70,green:0.73,blue:1).opacity(dim ? 0.08 : 0.20),.clear],
                                   center:UnitPoint(x:0.15,y:0.81),startRadius:0,endRadius:w*0.80)
                }
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }

    private func headerButton(_ icon:String,_ label:String,action:@escaping ()->Void)->some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:17,weight:.medium))
                .frame(width:39,height:39)
                .background(.ultraThinMaterial,in:Circle())
                .overlay(Circle().stroke(.white.opacity(dim ? 0.15 : 0.72),lineWidth:0.8))
                .frame(width:46,height:46)
        }.accessibilityLabel(label)
    }

    private var header:some View {
        HStack(spacing:8) {
            headerButton("line.3.horizontal","历史对话"){present(.history)}
            Spacer(minLength:4)
            Button {present(.presets)} label: {
                HStack(spacing:7) {
                    Text(profile?.label ?? "预设已移除").lineLimit(1).font(.subheadline.weight(.semibold))
                    Image(systemName:"chevron.down").font(.system(size:10,weight:.bold))
                }
                .padding(.horizontal,15).frame(height:36)
                .background(.ultraThinMaterial,in:Capsule())
                .overlay(Capsule().stroke(.white.opacity(dim ? 0.16 : 0.68),lineWidth:0.8))
                .frame(minHeight:44)
            }
            Spacer(minLength:4)
            headerButton("square.and.pencil","新对话"){archive.newChat(profile:profile?.id ?? "blank")}
                .disabled(archive.isReadOnly)
        }
        .buttonStyle(.plain).foregroundStyle(ink)
        .padding(.horizontal,15).padding(.vertical,5).disabled(run.busy)
    }
    private var greeting:some View {
        GeometryReader { box in
            if box.size.height > 126 {
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:7) {
                        Text("WUJIE").font(.system(size:11,weight:.semibold,design:.serif)).tracking(4)
                        Rectangle().frame(width:24,height:0.7)
                        Image(systemName:"sparkle").font(.system(size:9))
                    }.foregroundStyle(accent).padding(.leading,4)
                    Text("无界").font(.custom("STSongti-SC-Bold",fixedSize:box.size.height < 215 ? 42 : 55))
                        .tracking(3).padding(.vertical,7)
                    if box.size.height > 206 {
                        Text("今天，想探索什么？")
                            .font(.system(size:15,weight:.medium,design:.serif))
                            .foregroundStyle(ink.opacity(0.81)).padding(.leading,2)
                    }
                }
                .foregroundStyle(ink).shadow(color:(dim ? .black : Color.white).opacity(0.72),radius:5)
                .padding(.leading,box.size.width*0.075)
                .padding(.top,min(69,box.size.height*0.127))
            }
        }.allowsHitTesting(false)
    }
    private func quick(_ title:String,_ icon:String,_ color:Color,_ glow:Color,action:@escaping ()->Void)->some View {
        Button(action:action) {
            VStack(spacing:9) {
                Image(systemName:icon).font(.system(size:22,weight:.medium))
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.white)
                    .frame(width:46,height:46)
                    .background(LinearGradient(colors:[glow,color],startPoint:.topLeading,endPoint:.bottomTrailing),
                                in:RoundedRectangle(cornerRadius:16,style:.continuous))
                    .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(.white.opacity(0.46),lineWidth:1))
                    .shadow(color:color.opacity(0.25),radius:8,y:4)
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(ink)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.frame(maxWidth:.infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func activateSearch() {
        guard search.config.enabled else {present(.search);return}
        guard webPermission != "off" else {present(.presets);return}
        mode = .first
        typing = true
    }

    private var shortcuts:some View {
        HStack(spacing:0) {
            quick("联网搜索","globe.asia.australia.fill",Color(red:0.24,green:0.45,blue:0.93),Color(red:0.43,green:0.84,blue:1)) {
                activateSearch()
            }
            quick("角色扮演","theatermasks.fill",StudioPalette.violet,Color(red:0.8,green:0.65,blue:1)) {
                if current.profile=="blank" {archive.setProfile("roleplay",in:current.id)}
                present(.presets)
            }
            quick("灵感写作","pencil.tip",Color(red:0.86,green:0.36,blue:0.57),Color(red:1,green:0.72,blue:0.75)) {
                if !typed {text="帮我写一段"}
                typing=true
            }
            quick("记一笔","bookmark.fill",Color(red:0.15,green:0.62,blue:0.65),Color(red:0.57,green:0.86,blue:0.78)) {
                present(.note)
            }
        }.padding(.horizontal,15).padding(.bottom,21).disabled(run.busy)
    }
    @ViewBuilder private var notice:some View {
        if let tip = archive.storageError ?? toast ?? (profile == nil ? "原预设已移除，请切换预设后再发送。" : nil) ?? (isCurrent ? run.issue : nil) {
            HStack(spacing:10) {
                Image(systemName:"info.circle")
                Text(tip).lineLimit(3).frame(maxWidth:.infinity,alignment:.leading)
                if archive.storageError != nil {Button("重试"){archive.retryStorage()}}
                else if profile == nil {Button("选择"){present(.presets)}}
                else {Button("关闭"){toast=nil;run.issue=nil}}
            }.font(.footnote).padding(11).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
                .padding(.horizontal,13).padding(.bottom,6)
        }
    }
    private var optionsMenu:some View {
        Menu {
            Button {submit(preview:true)} label:{Label("预览本轮请求",systemImage:"doc.text.magnifyingglass")}.disabled(!typed)
            Button {present(.presets)} label:{Label("身份、预设与工具",systemImage:"slider.horizontal.3")}
            Button {present(.pet)} label:{Label("桌宠设置",systemImage:"pawprint")}
            Button {present(.note)} label:{Label("记一笔",systemImage:"bookmark")}
            Picker("首页主题",selection:$artwork) {
                Text("紫藤月下").tag("Wisteria")
                Text("白狐水岸").tag("Waterside")
                Text("素色").tag("Plain")
            }.pickerStyle(.menu)
        } label:{
            Image(systemName:"plus").font(.system(size:17,weight:.medium))
                .frame(width:33,height:33).foregroundStyle(ink.opacity(0.74))
                .background(ink.opacity(0.06),in:Circle()).frame(minHeight:44)
        }.disabled(run.busy).accessibilityLabel("更多操作")
    }
    private var searchMenu:some View {
        Menu {
            Section("联网搜索 · " + search.config.label) {
                ForEach(SearchMode.allCases,id:\.self) { choice in
                    Button {
                        if choice == .first { activateSearch() }
                        else if choice == .auto && !searchAvailable {present(search.config.enabled ? .presets : .search)}
                        else { mode = choice }
                    } label:{
                        Label(choice == .auto ? "自动 · 由模型决定" : choice == .first ? "先搜再答 · 发送本条输入" : "关闭搜索",
                              systemImage:mode == choice ? "checkmark" : (choice == .off ? "minus.circle" : "globe"))
                    }
                }
            }
            if webPermission == "off" {
                Button("预设已禁用搜索 · 调整权限"){present(.presets)}
            }
            Button {present(.search)} label:{Label("搜索设置与测试",systemImage:"slider.horizontal.3")}
        } label:{
            HStack(spacing:4) {
                Image(systemName:"globe").font(.system(size:14,weight:.medium))
                Text(modeTitle).lineLimit(1)
                Image(systemName:"chevron.down").font(.system(size:8,weight:.bold))
            }
            .font(.caption.weight(.semibold)).fixedSize()
            .padding(.horizontal,9).frame(height:33)
            .foregroundStyle(modeTitle == SearchMode.off.label ? Color.secondary : accent)
            .background(accent.opacity(dim ? 0.15 : 0.095),in:Capsule()).frame(minHeight:44)
        }.disabled(run.busy).accessibilityLabel("联网搜索，"+modeTitle)
    }
    private var composer:some View {
        VStack(spacing:10) {
            TextField(placeholder,text:$text,axis:.vertical)
                .focused($typing).lineLimit(1...5)
                .foregroundStyle(ink).font(.body)
                .padding(.horizontal,6).padding(.top,7)
            if searchAvailable && mode == .first && typing {
                Text("本条输入将发往 " + search.config.label)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,6)
            }
            HStack(spacing:9) {
                optionsMenu
                searchMenu
                if !run.busy {
                    Button {tab=3} label:{
                        HStack(spacing:4) {
                            Image(systemName:"cube").font(.caption)
                            Text(connections.active?.model ?? "连接模型").lineLimit(1).truncationMode(.middle)
                                .minimumScaleFactor(0.8)
                        }.font(.caption.weight(.medium)).foregroundStyle(ink.opacity(0.71))
                            .frame(minHeight:44)
                    }
                }
                Spacer(minLength:0)
                if run.busy {
                    Button {tab=1} label:{ProgressView().controlSize(.small)}.accessibilityLabel("查看任务")
                    Button {run.cancel()} label:{Image(systemName:"stop.fill").frame(width:41,height:41).foregroundColor(.white).background(Ink.ruby,in:Circle())}
                        .accessibilityLabel("停止")
                } else {
                    Button {submit(preview:false)} label:{
                        Image(systemName:"arrow.up").font(.system(size:20,weight:.bold))
                            .frame(width:41,height:41).foregroundColor(.white)
                            .background(StudioPalette.gradient,in:Circle())
                            .shadow(color:StudioPalette.violet.opacity(0.27),radius:7,y:3)
                    }.disabled(!typed || profile==nil || archive.isReadOnly).accessibilityLabel("发送")
                }
            }
        }
        .buttonStyle(.plain).padding(.horizontal,13).padding(.top,10).padding(.bottom,9)
        .background(StudioPalette.row(scheme),in:RoundedRectangle(cornerRadius:25,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:25,style:.continuous)
            .stroke(LinearGradient(colors:[.white.opacity(dim ? 0.16 : 1),accent.opacity(0.16)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1))
        .shadow(color:StudioPalette.violet.opacity(dim ? 0.10 : 0.115),radius:18,y:6)
        .padding(.horizontal,15).padding(.bottom,13)
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:13) {
                    ForEach(current.messages) { line in
                        MessageView(line:line,isRunning:run.busy,onRemember:{
                            toast=archive.remember(line.text,in:current.id)
                        },onBranch:{ archive.branch(at:line.id) },
                        onReuse:{text=line.text;typing=true})
                    }
                    if isCurrent && !run.streamText.isEmpty {
                        Text(run.streamText).lineSpacing(6).textSelection(.enabled)
                        if !run.busy {Text("未完成的片段 · 未写入历史").font(.caption).foregroundStyle(.secondary)}
                    }
                    if isCurrent && !run.sources.isEmpty && (run.busy || run.retryText != nil) {
                        SourceList(sources:run.sources)
                    }
                    if run.busy {
                        Button {tab=1} label:{
                            HStack(spacing:8) {
                                Image(systemName:run.searching ? "globe" : "sparkles")
                                Text(run.stage).lineLimit(1)
                                Image(systemName:"chevron.right").font(.caption2)
                            }.font(.footnote.weight(.medium)).foregroundStyle(accent)
                        }
                    }
                    Color.clear.frame(height:petEnabled && !typing ? CGFloat(petSize)+6 : 10).id("latest")
                }.padding(.horizontal,19).padding(.top,9)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {proxy.scrollTo("latest",anchor:.bottom)}
            .onChange(of:current.messages.count) { _ in proxy.scrollTo("latest",anchor:.bottom) }
            .onChange(of:run.streamText.count/48) { _ in proxy.scrollTo("latest",anchor:.bottom) }
            .onChange(of:run.busy) { busy in
                if !busy, !typing, current.messages.last?.sources.isEmpty == false,
                   let question = current.messages.dropLast().last, question.role == "user" {
                    proxy.scrollTo(question.id,anchor:.top)
                } else { proxy.scrollTo("latest",anchor:.bottom) }
            }
            .onChange(of:typing) { _ in proxy.scrollTo("latest",anchor:.bottom) }
        }.id(current.id)
    }
}
