import SwiftUI
import UIKit

/// Keep the original reply for history, selection and copying. Only paired text blocks
/// are rendered with optional folding. No imported HTML or scripts are evaluated.
struct ReplyBlock: Identifiable {
    let id: Int
    var heading: String?
    var body: String
    static func split(_ text:String) -> [ReplyBlock] {
        guard text.contains("</"),
              let regex = try? NSRegularExpression(pattern: #"<([\p{L}\p{N}_·-]{1,64})>([\s\S]*?)</\1>"#) else {
            return [ReplyBlock(id:0,body:text)]
        }
        let source = text as NSString
        var blocks = [ReplyBlock]()
        var cursor = 0
        func append(_ t:String,heading:String?=nil) {
            let value=t.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty else {return}
            blocks.append(ReplyBlock(id:blocks.count,heading:heading,body:value))
        }
        for pair in regex.matches(in:text,range:NSRange(location:0,length:source.length)) {
            append(source.substring(with:NSRange(location:cursor,length:pair.range.location-cursor)))
            let heading = source.substring(with:pair.range(at:1))
            let content = source.substring(with:pair.range(at:2))
            let main = heading.hasSuffix("正文") || ["content","main","story","reply","answer","response"].contains(heading.lowercased())
            append(content,heading:main ? nil : heading)
            cursor=NSMaxRange(pair.range)
        }
        append(source.substring(from:cursor))
        return blocks.isEmpty ? [ReplyBlock(id:0,body:text)] : blocks
    }
}

struct MessageView:View {
    let line: ChatLine
    let isRunning: Bool
    let onRemember: ()->Void
    let onBranch: ()->Void
    let onReuse: ()->Void
    private var mine:Bool {line.role=="user"}
    var body:some View {
        VStack(alignment:mine ? .trailing : .leading,spacing:6) {
            if mine {
                Text(line.text).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal,15).padding(.vertical,12)
                    .foregroundColor(.white)
                    .background(Ink.jade.opacity(0.94),in:RoundedRectangle(cornerRadius:18,style:.continuous))
                    .padding(.leading,42)
                if line.draft {
                    Text(isRunning ? "处理中" : "草稿 · 点按可重新编辑")
                        .font(.caption).foregroundStyle(.secondary).onTapGesture {if !isRunning {onReuse()}}
                }
            } else {
                ForEach(ReplyBlock.split(line.text)) { piece in
                    if let name = piece.heading {
                        DisclosureGroup {
                            Text(piece.body).textSelection(.enabled).lineSpacing(5)
                                .frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                        } label:{
                            Text(name).font(.subheadline.weight(.semibold))
                        }.padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:13))
                    } else {
                        Text(piece.body).font(.system(.body,design:.serif)).lineSpacing(7).textSelection(.enabled)
                    }
                }
                HStack(spacing:18) {
                    Button {UIPasteboard.general.string=line.text} label:{Image(systemName:"doc.on.doc")}
                        .accessibilityLabel("复制原文")
                    Button(action:onRemember) {Image(systemName:"bookmark")}.disabled(isRunning)
                        .accessibilityLabel("存入记忆")
                    Button(action:onBranch) {Image(systemName:"arrow.triangle.branch")}.disabled(isRunning)
                        .accessibilityLabel("从这里分支")
                }.font(.footnote).foregroundStyle(.secondary).padding(.vertical,6)
            }
        }
        .frame(maxWidth:.infinity,alignment:mine ? .trailing : .leading)
        .contextMenu {
            Button {UIPasteboard.general.string=line.text} label:{Label("复制原文",systemImage:"doc.on.doc")}
            Button(action:onReuse){Label("带入输入框",systemImage:"square.and.pencil")}
            if !line.draft && !isRunning {
                Button(action:onRemember){Label("存入记忆",systemImage:"bookmark")}
                Button(action:onBranch){Label("从这里分支",systemImage:"arrow.triangle.branch")}
            }
        }
    }
}

@MainActor
struct ConversationList:View {
    @EnvironmentObject private var archive:Archive
    @EnvironmentObject private var profiles:ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var query=""
    @State private var deleting:Conversation?
    private var filtered:[Conversation] {
        archive.sessions.filter { item in
            query.isEmpty || item.title.localizedStandardContains(query)
                || item.messages.contains(where:{$0.text.localizedStandardContains(query)})
        }
    }
    var body:some View {
        List {
            Button {
                archive.newChat(profile:"blank")
                dismiss()
            } label:{Label("新建空白对话",systemImage:"square.and.pencil")}
                .disabled(archive.isReadOnly)
            ForEach(filtered) { item in
                Button {
                    archive.select(item.id)
                    dismiss()
                } label:{
                    HStack {
                        VStack(alignment:.leading,spacing:6) {
                            Text(item.title).foregroundStyle(.primary).lineLimit(1)
                            Text((profiles.recipe(item.profile)?.label ?? "原预设已移除")+" · \(item.messages.count) 条")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if archive.selectedID == item.id {Image(systemName:"checkmark")}
                    }.padding(.vertical,6)
                }.swipeActions(allowsFullSwipe:false) {
                    Button("删除",role:.destructive){deleting=item}.disabled(archive.isReadOnly)
                }
            }
        }
        .navigationTitle("历史对话").searchable(text:$query,prompt:"查找对话或正文")
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成"){dismiss()} } }
        .alert("删除这段对话？",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting=nil}}),presenting:deleting) { item in
            Button("删除",role:.destructive) {archive.deleteChat(item.id)}
            Button("取消",role:.cancel){}
        } message: { _ in Text("这段对话和它的专属记忆将一起删除。其他分支与共享偏好会保留。") }
    }
}

@MainActor
struct QuickMemory:View {
    @EnvironmentObject private var archive:Archive
    @Environment(\.dismiss) private var dismiss
    @State private var value:String
    @State private var shared=false
    @State private var pinned=false
    @State private var problem:String?
    init(initial:String){_value=State(initialValue:initial)}
    var body:some View {
        Form {
            Section("记住这件事") {
                TextEditor(text:$value).frame(minHeight:140)
            }
            Section {
                Toggle("作为所有对话共享的偏好",isOn:$shared)
                Toggle("置顶",isOn:$pinned)
            } footer:{
                Text("以后开启记忆读取时，与话题相关的记忆可随请求发送到选定的模型。")
            }
            if let problem {Text(problem).foregroundColor(.red)}
        }
        .navigationTitle("记一笔").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction){Button("取消"){dismiss()}}
            ToolbarItem(placement:.confirmationAction){
                Button("保存"){
                    problem=archive.saveMemory(text:value,in:shared ? nil : archive.selectedID,pinned:pinned)
                    if problem == nil {dismiss()}
                }.disabled(value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

/// A native, selectable viewer avoids laying out an entire long preset in the task list.
private struct PlainRequest:UIViewRepresentable {
    var content:String
    func makeUIView(context:Context)->UITextView {
        let view=UITextView()
        view.isEditable=false
        view.isSelectable=true
        view.textContainerInset=UIEdgeInsets(top:15,left:12,bottom:26,right:12)
        view.font=UIFont.monospacedSystemFont(ofSize:12,weight:.regular)
        view.adjustsFontForContentSizeCategory=true
        return view
    }
    func updateUIView(_ view:UITextView,context:Context) {
        if view.text != content {view.text=content}
    }
}

@MainActor
struct RunView:View {
    @EnvironmentObject private var run:RunController
    @EnvironmentObject private var archive:Archive
    @Environment(\.colorScheme) private var scheme
    private var jade:Color {Ink.accent(scheme)}
    private var hasTask:Bool {run.sessionID == archive.selectedID && !run.logs.isEmpty}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text(hasTask ? archive.current.title : "等待新任务")
                    .font(.system(.title,design:.serif).weight(.bold)).lineLimit(3)
                if hasTask {
                    HStack {
                        if run.busy {ProgressView().tint(jade)}
                        Text(run.stage).foregroundColor(jade).font(.headline)
                        Spacer()
                        if run.busy {Button("停止",role:.destructive){run.cancel()}.buttonStyle(.bordered)}
                    }
                    Divider()
                    ForEach(Array(run.logs.indices),id:\.self) { i in
                        HStack(alignment:.top,spacing:13) {
                            Image(systemName:i == run.logs.count-1 ? "circle.inset.filled" : "checkmark.circle.fill")
                                .foregroundColor(jade)
                            Text(run.logs[i]).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                    if let issue=run.issue { Text(issue).font(.callout).foregroundColor(Ink.ruby) }
                    if !run.preview.isEmpty {
                        Divider()
                        NavigationLink {
                            PlainRequest(content:run.preview).privacySensitive()
                                .navigationTitle("请求与来源").navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement:.navigationBarTrailing){
                                        Button("复制"){UIPasteboard.general.string=run.preview}
                                    }
                                }
                        } label:{
                            HStack {
                                Label("查看请求与来源",systemImage:"doc.text.magnifyingglass")
                                Spacer()
                                Image(systemName:"chevron.right")
                            }
                        }
                        Text("仅保留最近一次组装的请求体和来源，可能含预设原文、上下文、相关记忆及工具结果。复制前请核对内容。")
                            .font(.footnote).lineSpacing(4).foregroundStyle(.secondary)
                    }
                } else {
                    Text("在对话中输入任务后，这里会显示本轮模型请求和工具调用。")
                    Label("可先在输入框左下角点「＋」，选择「预览本轮请求」。无需联网，也不会写入对话。",systemImage:"doc.text.magnifyingglass")
                        .foregroundStyle(.secondary).font(.callout).lineSpacing(5)
                }
            }.padding(24).frame(maxWidth:.infinity,alignment:.leading)
        }
        .background {
            ZStack(alignment:.top) {
                scheme == .dark ? Ink.night : Ink.paper
                GeometryReader { box in
                    Image("Waterside.jpg").resizable().scaledToFill()
                        .frame(width:box.size.width,height:335,alignment:.center).clipped()
                        .opacity(0.19)
                        .mask(LinearGradient(colors:[.black,.clear],startPoint:.top,endPoint:.bottom))
                }
            }.ignoresSafeArea()
        }
        .navigationTitle("任务详情").navigationBarTitleDisplayMode(.inline)
    }
}
