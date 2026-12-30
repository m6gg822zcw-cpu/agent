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
private final class Fixture {
    let path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let domain="test."+UUID().uuidString
    let arc: Archive
    let profiles: ProfileStore
    let model=ScriptedModel()
    let tool=ScriptedAction()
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
}
