import AppKit
import CryptoKit
import JavaScriptCore
import XCTest
@testable import IRIS
@testable import ImageGuideCore

/// No event source, PID, posting, voice hardware, browser or live AX queries.
final class M13ChromeEvidenceTests: XCTestCase {
    func testUnpostedUnicodeEventsSurviveSerializationAndKeyDownBridging() throws {
        // A nil source is for this in-memory codec test alone. Production
        // requires a private source and refuses if it cannot obtain one.
        for count in [20, 21, 32, 64, 128, 256, 511, 512] {
            let text = String(repeating: "a", count: count - 4) + "🙂e\u{301}"
            let units = try XCTUnwrap(ImageGuideChromeLiteral("Type " + text)).units
            XCTAssertEqual(units.count, count)
            for down in [true, false] {
                let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down))
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                let data = try XCTUnwrap(event.data)
                let copy = try XCTUnwrap(CGEvent(withDataAllocator: nil, data: data))
                for sample in [event, copy] {
                    var read = 0, buffer = [UInt16](repeating: 0, count: count + 1)
                    sample.keyboardGetUnicodeString(maxStringLength: buffer.count,
                                                    actualStringLength: &read, unicodeString: &buffer)
                    XCTAssertEqual(read, count)
                    XCTAssertEqual(Array(buffer.prefix(read)), units)
                }
                if down {
                    let string = try XCTUnwrap(NSEvent(cgEvent: copy)?.characters)
                    XCTAssertEqual(Array(string.utf16), units)
                }
            }
        }
    }

    private let ready = "m13 ready keys=0 clicks=0 errors=0 caret=4-7 marker=off"
    private let toggled = "m13 toggled keys=0 clicks=1 errors=0 caret=4-7 marker=on"
    private let typed = "m13 typed keys=4 clicks=0 errors=0 caret=42-42 marker=off"

    /// Only evaluate the reviewed fixture bytes. Plain JS objects stand in
    /// for a page. Even isTrusted is synthetic here.
    private func fixture() throws -> JSContext {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixture/m13.html")
        let bytes = try Data(contentsOf: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == "27389193129e24576cf59e670c6edc2569c092462e169eda04ad5a0791f2befb"
        else { throw ImageGuideTypeRefusal.changed }
        let html = String(decoding: bytes, as: UTF8.self)
        XCTAssertEqual(html.components(separatedBy: "<button").count, 2)
        XCTAssertTrue(html.contains(#"<button id="toggle" type="button">Toggle marker</button>"#))
        for forbidden in ["<form", "<a ", "<iframe", "href=", "src=", "fetch(", ".submit(", "location."] {
            XCTAssertFalse(html.contains(forbidden), forbidden)
        }
        let start = try XCTUnwrap(html.range(of: "<script>"))
        let end = try XCTUnwrap(html.range(of: "</script>"))
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript("""
        const handlers = {}, toggle = {}, marker = {hidden:true}, receipt = {};
        const sample = {
          value:'左🙂 old e\\u0301右',
          focus() { document.activeElement = this; },
          setSelectionRange(a,b) { this.selectionStart = a; this.selectionEnd = b; }
        };
        const document = {
          addEventListener(name, fn) { handlers[name] = fn; },
          getElementById(id) { return {sample, toggle, marker, receipt}[id]; }
        };
        const window = document;
        const click = {target:toggle, button:0, isTrusted:true};
        const key = {target:sample, isTrusted:true, inputType:'insertText',
                     data:'a longer message for the blue notebook'};
        """)
        js.evaluateScript(String(html[start.upperBound..<end.lowerBound]))
        XCTAssertEqual(try read(js, "handlers.load()"), ready)
        return js
    }

    private func read(_ js: JSContext, _ script: String) throws -> String {
        let value = js.evaluateScript(script + "; receipt.value")
        XCTAssertNil(js.exception)
        return try XCTUnwrap(value?.toString())
    }

    func testFixtureTypingReceiptRequiresOneExactOrderedReplacement() throws {
        for change in ["", "key.isTrusted=false", "key.data='partial'", "key.inputType='insertFromPaste'",
                       "key.key='Enter'", "key.repeat=true", "handlers.keydown(key)", "key.target=toggle"] {
            let js = try fixture()
            let result = try read(js, """
            \(change);
            handlers.keydown(key); handlers.beforeinput(key);
            sample.value='左🙂 a longer message for the blue notebook e\\u0301右';
            sample.setSelectionRange(42,42);
            handlers.input(key); handlers.keyup(key)
            """)
            XCTAssertEqual(result == typed, change.isEmpty, change)
            XCTAssertNotEqual(try read(js, "sample.setSelectionRange(41,41); handlers.selectionchange()"), typed)
            XCTAssertNotEqual(try read(js, "sample.setSelectionRange(42,42); sample.value+='x'; handlers.selectionchange()"), typed)
        }
    }

    /// Scripted AX observations. No claim that Chrome supplies all of these
    /// facts. In particular, a page's handler is outside this observation.
    private struct Snapshot: Equatable {
        var process = 1, window = 2, webArea = 3, element = 4
        var role = "AXButton", label = "Toggle marker"
        var visible: Bool? = true, enabled: Bool? = true, protected: Bool? = false
        var inWebArea = true, foreground = true, press = true
    }

    /// This is a test-only counterfactual. The only simulated effect is a
    /// call to the pinned JS handler. Never infer that effect from AX alone.
    private struct Trial {
        var bound: [Snapshot]?
        mutating func hear(_ report: ImageGuideVoiceReport, recheck: [Snapshot]?, fixture: JSContext) {
            if report == .recording { return }
            defer { bound = nil }
            let verb = "Click ".utf8
            guard case .heard(let text) = report, text.utf8.starts(with: verb),
                  let bound, bound.count == 1, let button = bound.first, bound == recheck,
                  button.foreground, button.inWebArea, button.role == "AXButton",
                  button.label == "Toggle marker", button.label.utf8.elementsEqual(text.utf8.dropFirst(verb.count)),
                  button.visible == true,
                  button.enabled == true, button.protected == false, button.press else { return }
            fixture.evaluateScript("handlers.click(click)")
        }
    }

    func testIdenticalSyntheticAXFactsAndReceiptsCannotExcludeAnAdditionalHandlerEffect() throws {
        let target = [Snapshot()]
        for extra in [false, true] {
            let js = try fixture()
            js.evaluateScript("let extraEffects = 0")
            if extra {
                // An inert counter stands in for any unobserved page effect.
                // No control properties, label or visible behavior change.
                js.evaluateScript("""
                const original = handlers.click;
                handlers.click = event => { original(event); extraEffects++; };
                """)
            }
            XCTAssertEqual(try read(js, ""), ready)
            var trial = Trial(bound: target)
            trial.hear(.heard("Click Toggle marker"), recheck: target, fixture: js)
            XCTAssertEqual(try read(js, ""), toggled)
            XCTAssertEqual(js.evaluateScript("extraEffects")?.toInt32(), extra ? 1 : 0)
        }
    }

    func testSyntheticFinalExactLabelTogglesOnceAndASecondClickIsDetectableAndReversible() throws {
        let js = try fixture(), target = [Snapshot()]
        var trial = Trial(bound: target)
        trial.hear(.recording, recheck: target, fixture: js)
        XCTAssertEqual(try read(js, ""), ready)
        trial.hear(.heard("Click Toggle marker"), recheck: target, fixture: js)
        XCTAssertEqual(try read(js, ""), toggled)
        trial.hear(.heard("Click Toggle marker"), recheck: target, fixture: js)
        XCTAssertEqual(try read(js, ""), toggled)
        XCTAssertEqual(try read(js, "handlers.click(click)"),
                       "m13 invalid keys=0 clicks=2 errors=1 caret=4-7 marker=off")
    }

    func testSyntheticTrialRejectsUnknownAmbiguousHiddenSecureStaleAndNonPageControls() throws {
        let js = try fixture(), target = Snapshot()
        let changes: [(inout Snapshot) -> Void] = [
            { $0.visible = nil }, { $0.visible = false }, { $0.enabled = false }, { $0.enabled = nil },
            { $0.protected = true }, { $0.protected = nil }, { $0.press = false }, { $0.foreground = false },
            { $0.inWebArea = false }, { $0.role = "AXLink" }, { $0.role = "AXTextField" },
            { $0.label = "Sign in" }, { $0.label = "Buy" }, { $0.label = "Submit" }, { $0.label = "Toggle marker " }
        ]
        var refused: [[Snapshot]?] = [nil, [], [target, target]]
        for change in changes {
            var other = target
            change(&other)
            refused.append([other])
        }
        for sample in refused {
            var trial = Trial(bound: sample)
            trial.hear(.heard("Click Toggle marker"), recheck: sample, fixture: js)
            XCTAssertEqual(try read(js, ""), ready)
        }
        for sample in refused + [[Snapshot(process: 9)], [Snapshot(window: 9)],
                                 [Snapshot(webArea: 9)], [Snapshot(element: 9)]] {
            var trial = Trial(bound: [target])
            trial.hear(.heard("Click Toggle marker"), recheck: sample, fixture: js)
            trial.hear(.heard("Click Toggle marker"), recheck: [target], fixture: js)
            XCTAssertEqual(try read(js, ""), ready)
        }
    }

    func testNoLooseLabelsOrOtherCommandsAndNoTrustedReceiptFromForeignEvents() throws {
        let js = try fixture(), target = [Snapshot()]
        for command in ["Toggle marker", "Click", "Click Toggle", "Click toggle marker", "Click Toggle marker.",
                        "Click  Toggle marker", "Click Toggle marker and submit", "Click Sign in", "Click Buy",
                        "Click Submit", "Click Continue", "Type Click Toggle marker"] {
            var trial = Trial(bound: target)
            trial.hear(.heard(command), recheck: target, fixture: js)
            XCTAssertEqual(try read(js, ""), ready)
        }
        for change in ["click.isTrusted=false", "click.target=sample", "click.metaKey=true", "click.button=1"] {
            XCTAssertEqual(try read(fixture(), change + "; handlers.click(click)"),
                           "m13 invalid keys=0 clicks=1 errors=1 caret=4-7 marker=off")
        }
    }
}
