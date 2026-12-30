import Foundation
import XCTest
import WujiePreset

final class WujiePresetTests: XCTestCase {
    func testBlankContext() throws {
        let preset = Data("""
        {"schema":"wujie.presets/1.1","activeProfile":"plain","profiles":{"plain":{
        "identity":"","instructions":[],"source":null,"memory":{"read":false,"write":"off"},
        "history":{"previous":"{{text}}","current":"{{text}}"},"tools":{"default":"auto","overrides":{}},
        "limits":{},"retry":{}}}}
        """.utf8)
        let request = Data("""
        {"model":"mock","current":{"role":"user","id":"C1","content":"保留我的原话"}}
        """.utf8)
        let data = try PresetAssembler.compile(preset: preset, input: request)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let body = try XCTUnwrap(object["request"] as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String:String]])
        XCTAssertEqual(messages, [["role":"user","content":"保留我的原话"]])
    }

    func testPlan() throws {
        let p = Data(#"{"tools":[{"name":"demo","mode":"ask"}],"limits":{}}"#.utf8)
        let f = Data(#"{"kind":"tool","name":"demo"}"#.utf8)
        XCTAssertEqual(try PresetAssembler.plan(policy: p, facts: f), "ask")
    }

    func testMalformedInput() {
        XCTAssertThrowsError(try PresetAssembler.compile(preset: Data("{".utf8), input: Data("{}".utf8)))
    }
}
