import Foundation
import Combine
import WujiePreset

typealias Fields = [String: Any]
struct UserProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum JSONIO {
    static func object(_ data: Data) throws -> Fields {
        guard let value = try JSONSerialization.jsonObject(with: data) as? Fields else { throw UserProblem("文件根节点应为 JSON 对象。") }
        return value
    }
    static func encode(_ obj: Any) throws -> Data { try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) }
    static func pretty(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct ProfileSettings: Codable {
    var persona = ""
    var user = "入梦者"
    var character = "旅人"
    var slots: [String:String] = [:]
    var style: String?
    var readMemory: Bool?
    var includeAllMemories: Bool?
    var permissions: [String:String] = [:]
    var maxModels: Int?
    var maxTools: Int?
}

struct Recipe: Identifiable {
    let id: String
    let label: String
    let styles: [(id: String, title: String)]
    let source: Data
    let originalID: String
    let hasSource: Bool
    let baseReads: Bool
    let bases: [String:String]
    let baseDefault: String
}

@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var recipes: [Recipe] = []
    @Published private(set) var chosen: [String:ProfileSettings] = [:]
    @Published var issue: String?
    private let preferenceKey = "profile.adjustments.v1"
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wujie/Presets", isDirectory:true)
    }
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard, loadImports: Bool = true) {
        self.preferences=preferences
        if let data=preferences.data(forKey:preferenceKey),let values=try? JSONDecoder().decode([String:ProfileSettings].self, from:data) { chosen=values }
        do {
            guard let url=Bundle.main.url(forResource:"Default",withExtension:"json") else { throw UserProblem("缺少配套预设。") }
            recipes = try decode(Data(contentsOf:url), prefix:"", title:"")
            guard loadImports else {return}
            try FileManager.default.createDirectory(at:Self.directory, withIntermediateDirectories:true)
            for u in try FileManager.default.contentsOfDirectory(at:Self.directory, includingPropertiesForKeys:nil).sorted(by:{$0.lastPathComponent<$1.lastPathComponent}) where u.pathExtension=="json" {
                do { recipes += try decode(Data(contentsOf:u),prefix:u.deletingPathExtension().lastPathComponent+"/",title:"") }
                catch { issue="一份导入预设未能读取，其他预设仍可使用。" }
            }
        } catch { issue=error.localizedDescription }
    }
    func recipe(_ id: String) -> Recipe? { recipes.first{$0.id==id} }
    func options(_ id:String) -> ProfileSettings { chosen[id] ?? ProfileSettings() }
    func save(_ s:ProfileSettings, for id:String) {
        chosen[id]=s
        if let data=try? JSONEncoder().encode(chosen) { preferences.set(data, forKey:preferenceKey) }
    }
    func remove(_ id:String) throws {
        guard let split=id.firstIndex(of:"/") else { return }
        let uuid=String(id[..<split])
        guard UUID(uuidString:uuid) != nil else{return}
        try FileManager.default.removeItem(at:Self.directory.appendingPathComponent(uuid+".json"))
        for r in recipes where r.id.hasPrefix(uuid+"/") { chosen[r.id]=nil }
        recipes.removeAll{$0.id.hasPrefix(uuid+"/")}
        if let data=try? JSONEncoder().encode(chosen) { preferences.set(data, forKey:preferenceKey) }
    }
    func importFile(_ url:URL) throws -> String {
        let access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let id=UUID().uuidString
        var data=try Data(contentsOf:url)
        let raw=try JSONIO.object(data)
        if let order=(raw["prompt_order"] as? [Fields])?.first, let group=order["character_id"], raw["prompts"] is [Fields] {
            guard let blank=recipe("blank"),let profiles=try JSONIO.object(blank.source)["profiles"] as? [String:Fields], var p=profiles["blank"] else{ throw UserProblem("缺少空白模板。") }
            p["source"]="external"; p["orderId"]=group; p["styleCandidates"]=[String]();p["styleChoice"]=NSNull();p["overrides"]=Fields()
            p["label"]=url.deletingPathExtension().lastPathComponent
            data=try JSONIO.encode(["schema":"wujie.presets/1.1","activeProfile":"external","profiles":["external":p],"sources":["external":raw]] as Fields)
        }
        let set=try decode(data,prefix:id+"/",title:"导入")
        try data.write(to:Self.directory.appendingPathComponent(id+".json"),options:[.atomic,.completeFileProtection])
        recipes.append(contentsOf:set)
        let root=try JSONIO.object(data)
        return set.first(where:{$0.originalID == (root["activeProfile"] as? String)})?.id ?? set[0].id
    }
    private func decode(_ data:Data,prefix:String,title:String)throws->[Recipe]{
        let root=try JSONIO.object(data)
        guard root["schema"] as? String=="wujie.presets/1.1",let profiles=root["profiles"] as? [String:Fields],!profiles.isEmpty else{throw UserProblem("请选择无界 1.1 配套预设或带 prompt_order 的 Tavo JSON。")}
        return try profiles.keys.sorted().map{ key in
            guard let p=profiles[key],let tools=p["tools"] as? Fields,let memory=p["memory"] as? Fields,p["history"] is Fields else {throw UserProblem("配置缺少工具、历史或记忆部分。")}
            let src=p["source"] as? String
            let all=(root["sources"] as? [String:Fields])?[src ?? ""]?["prompts"] as? [Fields] ?? []
            let styles:[(id:String,title:String)]=(p["styleCandidates"] as? [String] ?? []).map{ sid in
                let name=all.first{($0["identifier"] as? String)==sid}?["name"] as? String ?? sid
                return (id:sid,title:name)
            }
            let label=(p["label"] as? String) ?? key
            var modes=tools["overrides"] as? [String:String] ?? [:]
            // Older preset bundles have no external API entry. Inherit the bundled
            // permission for a newly connected service until the user selects one.
            if modes["external_api"] == nil, tools["default"] as? String == "auto", !prefix.isEmpty {
                modes["external_api"]=recipe("blank")?.bases["external_api"]
            }
            return Recipe(id:prefix+key,label:prefix.isEmpty ? label : "导入 · "+label,styles:styles,source:data,originalID:key,hasSource:src != nil,baseReads:memory["read"] as? Bool ?? false,bases:modes,baseDefault:tools["default"] as? String ?? "off")
        }
    }
}

struct PreparedTurn: Sendable {
    let request:Data
    let policy:Data
    let audit:Data
}

enum TurnBuilder {
    static func assemble(recipe:Recipe, settings s:ProfileSettings, chat:Conversation, current:ChatLine, memories:[String], model:String, stream:Bool, toolNames:[String], externalDescription:String? = nil) throws -> PreparedTurn {
        var root=try JSONIO.object(recipe.source)
        guard var profiles=root["profiles"] as? [String:Fields],var profile=profiles[recipe.originalID] else{throw UserProblem("选定预设已移除。")}
        root["activeProfile"]=recipe.originalID
        if !s.persona.isEmpty {profile["identity"]=s.persona}
        if let style=s.style { profile["styleChoice"]=style }
        if var memory=profile["memory"] as? Fields,let read=s.readMemory {memory["read"]=read;profile["memory"]=memory}
        if var tools=profile["tools"] as? Fields {
            var values=tools["overrides"] as? [String:String] ?? [:]
            if let linked=recipe.bases["external_api"] {values["external_api"]=linked}
            values.merge(s.permissions){_,new in new}
            tools["overrides"]=values;profile["tools"]=tools
        }
        if var limits=profile["limits"] as? Fields {
            if let max=s.maxModels {limits["modelCalls"]=max}
            if let max=s.maxTools {limits["toolCalls"]=max}
            profile["limits"]=limits
        }
        profiles[recipe.originalID]=profile;root["profiles"]=profiles
        let scope=["project":chat.profile,"session":chat.id.uuidString,"branch":chat.id.uuidString,"audience":"host"]
        let records=memories.map{value in scope.merging(["content":value]){_,n in n}}
        func line(_ l:ChatLine) -> [String:String] { ["id":l.id.uuidString,"role":l.role,"content":l.text] }
        let input:Fields=[
            "model":model,"stream":stream,
            "macros":["user":s.user,"char":s.character],
            "slots":s.slots,"scope":scope,"memories":records,
            "history":chat.messages.filter{!$0.draft && $0.id != current.id && !$0.text.isEmpty}.map(line),
            "current":line(current),
            "authorizedTools":Toolbox.definitions(names:toolNames,externalDescription:externalDescription)
        ]
        let payload=try PresetAssembler.compile(preset:JSONIO.encode(root),input:JSONIO.encode(input))
        let result=try JSONIO.object(payload)
        guard let request=result["request"],let policy=result["policy"],let audit=result["audit"] else { throw UserProblem("组装失败，缺少请求、策略或来源。") }
        return PreparedTurn(request:try JSONIO.encode(request),policy:try JSONIO.encode(policy),audit:try JSONIO.encode(audit))
    }
}

enum Toolbox {
    static let entries=[
        ("current_time","本机时间","获取本机日期与时区。"),
        ("text_count","字数统计","统计给定文本去除空白后的 Unicode 码点数。"),
        ("memory_search","检索记忆","查询已获授权的当前会话记忆与共享偏好。"),
        ("memory_save","保存记忆","保存当前会话中值得长期保留的一条事实或偏好，不记录猜测。"),
        ("external_api","自定义 API","调用已配置的外部工具。")
    ]
    static func definitions(names:[String],externalDescription:String? = nil)->[Fields]{
        entries.filter{names.contains($0.0)}.map{ entry in
            let needsText=entry.0 != "current_time"
            var props:Fields=[:]
            if needsText {props["text"]=["type":"string","minLength":1] as Fields}
            let params:Fields=["type":"object","properties":props,"additionalProperties":false,"required":needsText ? ["text"] : [String]()]
            let description = entry.0 == "external_api" ? (externalDescription ?? entry.2) : entry.2
            let fun:Fields=["name":entry.0,"description":description,"parameters":params]
            return ["type":"function","function":fun]
        }
    }
    static func label(_ name:String)->String { entries.first{$0.0==name}?.1 ?? name }
}
