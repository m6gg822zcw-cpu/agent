import Foundation
import XCTest
@testable import Wujie

@MainActor
private final class ScriptedModel: ModelService {
    var active: ModelEndpoint? = ModelEndpoint(name:"Test",model:"local-fixture")
    var queue: [ModelAnswer] = []
    var sent: [Data] = []
    func complete(endpoint:ModelEndpoint,body:Data,onText:@escaping @MainActor (String)->Void) async throws -> ModelAnswer {
        sent.append(body)
        guard !queue.isEmpty else {throw ModelAPIError.interrupted}
        let answer=queue.removeFirst()
        onText(answer.text)
        return answer
    }
}

@MainActor
private final class ScriptedAction: RemoteAction {
    var config=ExternalConfig()
    var inputs=[String]()
    init() {
        config.enabled=true
        config.url="https://tools.example.org/lookup"
        config.description="查询图书"
    }
    func invoke(text:String,expected:ExternalConfig) async throws -> String {
        inputs.append(text)
        return "检索结果"
    }
}

@MainActor
private final class ScriptedLookup: WebLookup {
    var config = SearchConfig()
    var inputs = [String]()
    var failure: SearchFailure?
    var followup: [WebSource]?
    let hits = [
        WebSource(title:"江南园林",url:"https://example.org/garden",snippet:"临水的回廊",provider:"测试"),
        WebSource(title:"江南古镇",url:"https://example.org/town",snippet:"古镇的石拱桥",provider:"测试")
    ]
    func query(_ text:String, expected:SearchConfig) async throws -> [WebSource] {
        inputs.append(text)
        XCTAssertEqual(expected,config)
        if let failure { throw failure }
        if inputs.count > 1, let followup { return followup }
        return hits
    }
}

@MainActor
private final class Fixture {
    let path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let domain="test."+UUID().uuidString
    let arc: Archive
    let profiles: ProfileStore
    let model=ScriptedModel()
    let tool=ScriptedAction()
    let lookup=ScriptedLookup()
    let run=RunController()
    let final=ModelAnswer(text:"已完成",calls:[],finishReason:"stop")
    init() {
        arc=Archive(directory:path)
        profiles=ProfileStore(preferences:UserDefaults(suiteName:domain)!,loadImports:false)
    }
    func dispose() {
        run.cancel()
        UserDefaults.standard.removePersistentDomain(forName:domain)
        try? FileManager.default.removeItem(at:path)
    }
    func step(_ name:String,_ number:String) -> ModelAnswer {
        let call=FunctionCall(id:number,name:name,arguments:#"{"text":"江南"}"#)
        return ModelAnswer(text:"",calls:[call],finishReason:"tool_calls")
    }
    func send(_ body:String="给我一条线索", preview:Bool=false) {
        run.send(body,archive:arc,profiles:profiles,connections:model,external:tool,previewOnly:preview)
    }
    func search(_ mode:SearchMode, permission:String? = nil, preview:Bool = false) {
        if let permission {
            var settings=profiles.options(arc.current.profile)
            settings.permissions["web_search"]=permission
            profiles.save(settings,for:arc.current.profile)
        }
        run.send("江南旅行",archive:arc,profiles:profiles,connections:model,
                 search:lookup,mode:mode,previewOnly:preview)
    }
    func lastMessages() throws -> [Fields] {
        let body=try JSONIO.object(XCTUnwrap(model.sent.last))
        return try XCTUnwrap(body["messages"] as? [Fields])
    }
    func lastTools() throws -> [String] {
        let body=try JSONIO.object(XCTUnwrap(model.sent.last))
        return (body["tools"] as? [Fields] ?? []).compactMap { ($0["function"] as? Fields)?["name"] as? String }
    }
    func wait(_ prompt:Bool=false) async throws {
        for _ in 0..<1000 {
            if prompt ? (run.confirmation != nil) : (!run.busy) {return}
            try await Task.sleep(nanoseconds:10_000_000)
        }
        throw UserProblem("等待测试阶段超时 \(run.logs)")
    }
}

final class RuntimeTests:XCTestCase {
    @MainActor func testPreviewDoesNotDispatchAndRespectsBothMemorySwitches() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.active=nil
        f.arc.autoMemory=false
        _=f.arc.remember("江南",in:f.arc.selectedID)
        var options=ProfileSettings()
        options.readMemory=false
        f.profiles.save(options,for:"blank")
        f.send("江南的风",preview:true)
        try await f.wait()
        XCTAssertTrue(f.model.sent.isEmpty && f.tool.inputs.isEmpty && f.arc.current.messages.isEmpty)
        XCTAssertTrue(f.run.preview.contains("external_api"))
        XCTAssertFalse(f.run.preview.contains("memory_search") || f.run.preview.contains("memory_save"))
        XCTAssertFalse(f.run.preview.contains("tools.example.org"))
        XCTAssertFalse(f.run.preview.contains("@memory"))
    }
    @MainActor func testApprovedExternalActionRunsOnceThenUsesToolReceipt() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("external_api","A"),f.final]
        f.send()
        try await f.wait(true)
        XCTAssertTrue(f.run.confirmation?.contains("tools.example.org") == true)
        XCTAssertEqual(f.tool.inputs,[])
        f.run.decide(true)
        try await f.wait()
        XCTAssertEqual(f.tool.inputs,["江南"])
        XCTAssertEqual(f.arc.current.messages.map(\.role),["user","assistant"])
        let sent=try XCTUnwrap(f.model.sent.last)
        let sequence=try XCTUnwrap(JSONIO.object(sent)["messages"] as? [Fields])
        XCTAssertEqual(sequence.compactMap{$0["role"] as? String},["user","assistant","tool"])
        XCTAssertEqual(sequence.last?["tool_call_id"] as? String,"A")
        XCTAssertEqual(sequence.last?["content"] as? String,"检索结果")
    }
    @MainActor func testDeniedActionNeverReachesExternalService() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("external_api","A"),f.final]
        f.send()
        try await f.wait(true)
        f.run.decide(false)
        try await f.wait()
        XCTAssertEqual(f.tool.inputs,[])
        XCTAssertEqual(f.arc.current.messages.last?.text,"已完成")
    }
    @MainActor func testInterruptedToolRoundLeavesOnlyOneReusableDraft() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("memory_save","B")]
        f.send()
        try await f.wait(true)
        f.run.decide(true)
        try await f.wait()
        XCTAssertTrue(f.arc.notes.isEmpty)
        XCTAssertEqual(f.arc.current.messages.count,1)
        let line=try XCTUnwrap(f.arc.current.messages.first)
        XCTAssertTrue(line.draft)
        f.model.queue=[f.final]
        f.send()
        try await f.wait()
        XCTAssertEqual(f.arc.current.messages.first?.id,line.id)
        XCTAssertEqual(f.arc.current.messages.count,2)
    }
    @MainActor func testCancelDuringApprovalDoesNotCallAgain() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("external_api","C"),f.final]
        f.send()
        try await f.wait(true)
        f.run.cancel()
        try await f.wait()
        XCTAssertNil(f.run.confirmation)
        XCTAssertEqual(f.model.sent.count,1)
        XCTAssertTrue(f.tool.inputs.isEmpty)
        XCTAssertEqual(f.arc.current.messages.last?.draft,true)
    }

    @MainActor func testAutomaticSearchUsesToolReceiptsAndDeduplicatesAcrossQueries() async throws {
        let f=Fixture()
        defer { f.dispose() }
        let next=FunctionCall(id:"Q2",name:"web_search",arguments:#"{"text":"园林"}"#)
        let another=WebSource(title:"江南建筑",url:"https://example.org/buildings",snippet:"白墙黛瓦",provider:"测试")
        let duplicate=WebSource(title:"园林",url:f.lookup.hits[0].url,snippet:"另一段摘要",provider:"测试")
        f.lookup.followup=[another,duplicate]
        f.model.queue=[f.step("web_search","Q1"),ModelAnswer(text:"",calls:[next],finishReason:"tool_calls"),f.final]
        f.search(.auto)
        try await f.wait()
        XCTAssertNil(f.run.issue)
        XCTAssertEqual(f.lookup.inputs,["江南","园林"])
        XCTAssertTrue(try f.lastTools().contains("web_search"))
        let receipts=try f.lastMessages().filter { $0["role"] as? String == "tool" }
        XCTAssertEqual(receipts.compactMap { $0["tool_call_id"] as? String },["Q1","Q2"])
        let result=try XCTUnwrap(receipts.first?["content"] as? String)
        XCTAssertTrue(result.contains(f.lookup.hits[0].snippet))
        let second=try XCTUnwrap(receipts.last?["content"] as? String)
        let rows=try XCTUnwrap(JSONIO.object(Data(second.utf8))["results"] as? [Fields])
        XCTAssertEqual(rows.compactMap { $0["index"] as? Int },[3,1])
        XCTAssertEqual(f.run.sources,f.lookup.hits+[another])
        XCTAssertEqual(f.arc.current.messages.last?.sources,f.lookup.hits+[another])
        XCTAssertEqual(f.arc.current.messages.map(\.text),["江南旅行",f.final.text])

        f.model.queue=[f.final]
        f.search(.off)
        try await f.wait()
        XCTAssertTrue(f.run.sources.isEmpty)
        XCTAssertEqual(f.arc.current.messages.last?.sources,[])
        XCTAssertFalse(try f.lastTools().contains("web_search"))
        XCTAssertFalse(try f.lastMessages().contains { ($0["content"] as? String)?.contains(f.lookup.hits[0].snippet) == true })
    }

    @MainActor func testSearchFirstSuppliesContextToAModelWithoutToolSupport() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.active?.toolsEnabled=false
        f.model.queue=[f.final]
        f.search(.first)
        try await f.wait()
        XCTAssertNil(f.run.issue)
        XCTAssertEqual(f.lookup.inputs,["江南旅行"])
        XCTAssertEqual(f.model.sent.count,1)
        XCTAssertTrue(try f.lastTools().isEmpty)
        let user=try XCTUnwrap(f.lastMessages().last { $0["role"] as? String == "user" })
        let content=try XCTUnwrap(user["content"] as? String)
        XCTAssertTrue(content.contains("江南旅行"))
        XCTAssertTrue(content.contains(f.lookup.hits[1].snippet))
        XCTAssertEqual(f.arc.current.messages.map(\.text),["江南旅行",f.final.text])
        XCTAssertEqual(f.arc.current.messages.first?.sources,[])
        XCTAssertEqual(f.arc.current.messages.last?.sources,f.lookup.hits)
    }

    @MainActor func testSearchFirstWithoutModelShowsSourcesDirectly() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.active=nil
        f.search(.first)
        try await f.wait()
        XCTAssertNil(f.run.issue)
        XCTAssertEqual(f.lookup.inputs,["江南旅行"])
        XCTAssertTrue(f.model.sent.isEmpty)
        XCTAssertEqual(f.run.sources,f.lookup.hits)
        XCTAssertEqual(f.arc.current.messages.last?.sources,f.lookup.hits)
        XCTAssertEqual(f.arc.current.messages.map(\.draft),[false,false])
    }

    @MainActor func testPreviewNeverDispatchesSearchOrModel() async throws {
        let f=Fixture()
        defer { f.dispose() }
        for mode in [SearchMode.auto,.first] {
            f.search(mode,permission:"ask",preview:true)
            try await f.wait()
            XCTAssertTrue(f.lookup.inputs.isEmpty && f.model.sent.isEmpty)
            XCTAssertTrue(f.arc.current.messages.isEmpty && f.run.sources.isEmpty)
            XCTAssertFalse(f.run.preview.isEmpty)
        }
    }

    @MainActor func testDisabledSearchCannotBeRequestedByTheModel() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("web_search","Q1")]
        f.search(.off)
        try await f.wait()
        XCTAssertFalse(try f.lastTools().contains("web_search"))
        XCTAssertTrue(f.lookup.inputs.isEmpty)
        XCTAssertNotNil(f.run.issue)
    }

    @MainActor func testPresetAndServiceCanEachDisableBothSearchPaths() async throws {
        for disabledInPreset in [true,false] {
            let f=Fixture()
            defer { f.dispose() }
            f.lookup.config.enabled=disabledInPreset
            f.model.queue=[f.final]
            f.search(.auto,permission:disabledInPreset ? "off" : "auto")
            try await f.wait()
            XCTAssertFalse(try f.lastTools().contains("web_search"))
            f.search(.first)
            try await f.wait()
            XCTAssertTrue(f.lookup.inputs.isEmpty)
            XCTAssertTrue(f.run.sources.isEmpty)
            XCTAssertEqual(f.model.sent.count,1)
            XCTAssertNotNil(f.run.issue)
        }
    }

    @MainActor func testDeniedSearchFirstKeepsDraftUntilApprovedRetry() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.final]
        f.search(.first,permission:"ask")
        try await f.wait(true)
        XCTAssertTrue(f.run.confirmation?.contains("江南旅行") == true)
        XCTAssertTrue(f.lookup.inputs.isEmpty && f.model.sent.isEmpty)
        f.run.decide(false)
        try await f.wait()
        XCTAssertNotNil(f.run.issue)
        XCTAssertTrue(f.lookup.inputs.isEmpty && f.model.sent.isEmpty)
        let draft=try XCTUnwrap(f.arc.current.messages.first)
        XCTAssertTrue(draft.draft)
        XCTAssertEqual(draft.text,"江南旅行")
        f.search(.first)
        try await f.wait(true)
        f.run.decide(true)
        try await f.wait()
        XCTAssertEqual(f.lookup.inputs,["江南旅行"])
        XCTAssertEqual(f.arc.current.messages.first?.id,draft.id)
        XCTAssertEqual(f.arc.current.messages.map(\.draft),[false,false])
        XCTAssertEqual(f.arc.current.messages.last?.sources,f.lookup.hits)
    }

    @MainActor func testDeniedAutomaticSearchReturnsReceiptToModel() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.model.queue=[f.step("web_search","Q1"),f.final]
        f.search(.auto,permission:"ask")
        try await f.wait(true)
        XCTAssertTrue(f.run.confirmation?.contains("江南") == true)
        XCTAssertTrue(f.lookup.inputs.isEmpty)
        f.run.decide(false)
        try await f.wait()
        XCTAssertTrue(f.lookup.inputs.isEmpty && f.run.sources.isEmpty)
        let receipt=try XCTUnwrap(f.lastMessages().last)
        XCTAssertEqual(receipt["role"] as? String,"tool")
        XCTAssertEqual(receipt["tool_call_id"] as? String,"Q1")
        XCTAssertTrue((receipt["content"] as? String)?.contains("拒绝") == true)
        XCTAssertEqual(f.arc.current.messages.last?.text,f.final.text)
    }

    @MainActor func testChangingSearchServiceWhileApprovalIsPendingCancelsDispatch() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.search(.first,permission:"ask")
        try await f.wait(true)
        f.lookup.config.provider = .wikipedia
        f.run.decide(true)
        try await f.wait()
        XCTAssertTrue(f.lookup.inputs.isEmpty && f.model.sent.isEmpty)
        XCTAssertNotNil(f.run.issue)
        XCTAssertEqual(f.arc.current.messages.last?.draft,true)
    }

    @MainActor func testSearchFirstFailureDoesNotSendAnUngroundedAnswerRequest() async throws {
        let f=Fixture()
        defer { f.dispose() }
        f.lookup.failure = .offline
        f.search(.first)
        try await f.wait()
        XCTAssertEqual(f.lookup.inputs,["江南旅行"])
        XCTAssertTrue(f.model.sent.isEmpty && f.run.sources.isEmpty)
        XCTAssertNotNil(f.run.issue)
        XCTAssertEqual(f.arc.current.messages.last?.draft,true)
    }
}
