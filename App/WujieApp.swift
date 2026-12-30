import SwiftUI
import UIKit

enum Ink {
    static let jade = Color(red:0.045,green:0.35,blue:0.28)
    static let deep = Color(red:0.025,green:0.20,blue:0.17)
    static let paper = Color(red:0.979,green:0.973,blue:0.95)
    static let night = Color(red:0.054,green:0.087,blue:0.086)
    static let ruby = Color(red:0.72,green:0.22,blue:0.12)
    static func accent(_ scheme:ColorScheme) -> Color {
        scheme == .dark ? Color(red:0.52,green:0.85,blue:0.74) : jade
    }
}

@main @MainActor
struct WujieApp: App {
    @StateObject private var archive = Archive()
    @StateObject private var connections = Connections()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var run = RunController()
    @StateObject private var external = ExternalTool()

    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(archive)
                .environmentObject(connections)
                .environmentObject(profiles)
                .environmentObject(external)
                .environmentObject(run)
        }
    }
}

@MainActor
struct Home: View {
    @EnvironmentObject private var archive: Archive
    @EnvironmentObject private var run: RunController
    @Environment(\.colorScheme) private var scheme
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ChatRoom(tab: $tab).tabItem { Label("对话",systemImage:"bubble.left") }.tag(0)
            NavigationStack { RunView() }.id(archive.selectedID).tabItem { Label("任务",systemImage:"checkmark.square") }.tag(1)
            NavigationStack { MemoryView().disabled(run.busy) }
                .tabItem { Label("记忆",systemImage:"square.3.layers.3d") }.tag(2)
            NavigationStack { ConnectionsView().disabled(run.busy) }
                .tabItem { Label("连接",systemImage:"network") }.tag(3)
        }
        .onChange(of:archive.selectedID) { id in run.clearIfNeeded(for:id) }
        .tint(Ink.accent(scheme))
        .alert("允许调用工具？",isPresented:Binding(get:{run.confirmation != nil},set:{_ in})) {
            Button("拒绝",role:.cancel) { run.decide(false) }
            Button("允许这一次") { run.decide(true) }
        } message: { Text(run.confirmation ?? "") }
    }
}

private enum Panel: String, Identifiable {
    case history, presets, pet, note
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
    private var jade:Color { Ink.accent(scheme) }
    private var foreground:Color { welcome ? Ink.deep : jade }
    private var dim:Bool { scheme == .dark && !welcome }
    private var profile:Recipe? { profiles.recipe(current.profile) }
    private var typed:Bool { !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var stage:String {
        guard isCurrent else {return "待机"}
        if run.busy {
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
        if !preview && connections.active == nil {
            toast = "先添加模型连接，输入内容会保留"
            tab = 3
            return
        }
        run.send(text,archive:archive,profiles:profiles,connections:connections,external:external,previewOnly:preview)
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
                case .presets: PresetsView()
                case .pet:
                    CompanionSettings()
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成"){panel=nil} } }
                case .note: QuickMemory(initial:text)
                }
            }.tint(jade)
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
        .onChange(of:tab){ _ in typing=false }
        .task(id:toast) {
            guard toast != nil else{return}
            do {try await Task.sleep(nanoseconds:2_800_000_000);toast=nil} catch {}
        }
    }
    private var backdrop:some View {
        GeometryReader { box in
            ZStack {
                dim ? Ink.night : Ink.paper
                Image("Waterside.jpg").resizable().scaledToFill()
                    .frame(width:box.size.width,height:box.size.height,alignment:.center)
                    .clipped()
                    .opacity(welcome ? 1 : (dim ? 0.08 : 0.115))
                if welcome {
                    LinearGradient(stops:[
                        .init(color:Ink.paper.opacity(0.29),location:0),
                        .init(color:.clear,location:0.28),
                        .init(color:.clear,location:0.65),
                        .init(color:Ink.paper.opacity(0.96),location:0.92)],
                        startPoint:.top,endPoint:.bottom)
                }
            }
        }.ignoresSafeArea(edges:.top).allowsHitTesting(false)
    }
    private var header:some View {
        HStack(spacing:6) {
            Button {present(.history)} label: {
                Image(systemName:"line.3.horizontal").frame(width:44,height:44)
            }.accessibilityLabel("历史对话")
            Spacer(minLength:4)
            Button {present(.presets)} label:{
                HStack(spacing:6) {
                    Text(profile?.label ?? "预设已移除").lineLimit(1).font(.headline)
                    Image(systemName:"chevron.down").font(.caption.bold())
                }.frame(minHeight:44)
            }
            Spacer(minLength:4)
            Button {archive.newChat(profile:profile?.id ?? "blank")} label: {
                Image(systemName:"square.and.pencil").frame(width:44,height:44)
            }.disabled(archive.isReadOnly).accessibilityLabel("新对话")
        }
        .font(.title3).foregroundStyle(foreground)
        .padding(.horizontal,10).disabled(run.busy)
    }
    private var greeting:some View {
        GeometryReader { box in
            if box.size.height>130 {
                VStack(alignment:.leading,spacing:7) {
                    HStack(alignment:.lastTextBaseline,spacing:5) {
                        Text("无界").font(.custom("STSongti-SC-Bold",size:53)).tracking(2)
                        Text("无\n界").font(.system(size:9,weight:.semibold,design:.serif))
                            .foregroundColor(.white).padding(3).background(Ink.ruby,in:RoundedRectangle(cornerRadius:4))
                            .accessibilityHidden(true)
                    }
                    Text("今天，想做点什么？").font(.system(.body,design:.serif).weight(.medium))
                }
                .foregroundColor(Ink.deep).shadow(color:.white.opacity(0.85),radius:4)
                .padding(.leading,28).padding(.top,min(24,box.size.height*0.045))
            }
        }.allowsHitTesting(false)
    }
    private func chip(_ title:String,_ icon:String,action:@escaping ()->Void)->some View {
        Button(action:action) {
            Label(title,systemImage:icon)
                .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth:.infinity,minHeight:38)
                .foregroundColor(Ink.deep)
                .background(Color.white.opacity(0.79),in:Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.85)))
        }
    }
    private var shortcuts:some View {
        HStack(spacing:8) {
            chip("写作","pencil.tip") {
                if !typed {text="帮我写一段"}
                typing=true
            }
            chip("角色扮演","theatermasks") {
                if current.profile=="blank" {archive.setProfile("roleplay",in:current.id)}
                present(.presets)
            }
            chip("记一笔","square.and.pencil") {present(.note)}
        }
        .padding(.horizontal,17).padding(.bottom,11).disabled(run.busy)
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
    private var composer:some View {
        VStack(spacing:7) {
            TextField("输入消息或交代任务",text:$text,axis:.vertical)
                .focused($typing).lineLimit(1...6)
                .font(.body).padding(.horizontal,7).padding(.top,6)
            HStack(spacing:12) {
                Menu {
                    Button {submit(preview:true)} label:{Label("预览本轮请求",systemImage:"doc.text.magnifyingglass")}.disabled(!typed)
                    Button {present(.presets)} label:{Label("身份、预设与工具",systemImage:"slider.horizontal.3")}
                    Button {present(.pet)} label:{Label("桌宠设置",systemImage:"pawprint")}
                    Button {present(.note)} label:{Label("记一笔",systemImage:"bookmark")}
                } label:{Image(systemName:"plus").font(.title3).frame(width:35,height:35).background(jade.opacity(0.06),in:Circle())}
                    .disabled(run.busy).accessibilityLabel("更多操作")
                Button {tab=3} label:{
                    HStack(spacing:5) {
                        Image(systemName:"slider.horizontal.3")
                        Text(connections.active?.model ?? "连接模型").lineLimit(1).truncationMode(.middle)
                    }.font(.footnote.weight(.medium))
                }.disabled(run.busy)
                Spacer(minLength:0)
                if run.busy {
                    Button {tab=1} label:{ProgressView().controlSize(.small)}.accessibilityLabel("查看任务")
                    Button {run.cancel()} label:{Image(systemName:"stop.fill").frame(width:38,height:38).foregroundColor(.white).background(Ink.ruby,in:Circle())}
                        .accessibilityLabel("停止")
                } else {
                    Button {submit(preview:false)} label:{
                        Image(systemName:"arrow.up").font(.title3.bold()).frame(width:38,height:38)
                            .foregroundColor(.white).background(Ink.jade,in:Circle())
                    }.disabled(!typed || profile==nil || archive.isReadOnly).accessibilityLabel("发送")
                }
            }
        }
        .foregroundColor(jade).padding(11)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:24,style:.continuous).stroke(.white.opacity(0.42)))
        .shadow(color:Ink.deep.opacity(0.08),radius:14,y:5)
        .padding(.horizontal,12).padding(.bottom,12)
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:17) {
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
                    if run.busy { Button(run.stage+"  ›"){tab=1}.font(.footnote) }
                    Color.clear.frame(height:petEnabled && !typing ? CGFloat(petSize)+6 : 10).id("latest")
                }.padding(.horizontal,19).padding(.top,15)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {proxy.scrollTo("latest",anchor:.bottom)}
            .onChange(of:current.messages.count) { _ in proxy.scrollTo("latest",anchor:.bottom) }
            .onChange(of:run.streamText.count/48) { _ in proxy.scrollTo("latest",anchor:.bottom) }
            .onChange(of:typing) { _ in proxy.scrollTo("latest",anchor:.bottom) }
        }.id(current.id)
    }
}
