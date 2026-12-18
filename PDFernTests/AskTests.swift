import PDFKit
import SwiftUI
import XCTest

@testable import PDFern

private final class SimulatedProvider: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = #"{"answer":"The total is 400 euros.","citations":[{"page":1,"text":"400 euros"}]}"#
        let payload = try! JSONSerialization.data(withJSONObject: [
            "output": [["content": [["type": "output_text", "text": reply]]]]
        ])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class AskTests: XCTestCase {
    private func reader(_ name: String) throws -> Reader {
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Northbank-" + name, withExtension: "pdf"))
        let reader = Reader(access: FileAccess(url), document: try Application.load(url))
        reader.editor = try Editor(url: url, view: reader.view, store: DraftStore(url: url))
        return reader
    }

    func testProviderRequestsAndValidCitations() throws {
        for provider in [Provider.openAI, .gemini, .anthropic] {
            let item = ReadingRequest(
                provider: provider, model: "test-model", action: .summary, question: "",
                sources: [Passage(page: 3, text: "The total was 400 euros.")], coverage: "1 page")
            let request = try provider.request(prompt: item.prompt, model: item.model, key: "fake-key")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertFalse(request.url!.absoluteString.contains("fake-key"))
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("fake-key"))
            let answer = #"{"answer":"400 euros","citations":[{"page":3,"text":"400 euros"}]}"#
            let response: [String: Any]
            switch provider {
            case .openAI:
                XCTAssertEqual(request.url?.host, "api.openai.com")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake-key")
                response = ["output": [["content": [["type": "output_text", "text": answer]]]]]
            case .anthropic:
                XCTAssertEqual(request.url?.host, "api.anthropic.com")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fake-key")
                response = ["content": [["type": "text", "text": answer]]]
            default:
                XCTAssertEqual(request.url?.host, "generativelanguage.googleapis.com")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fake-key")
                response = ["candidates": [["content": ["parts": [["text": answer]]]]]]
            }
            let text = try provider.response(JSONSerialization.data(withJSONObject: response))
            XCTAssertEqual(try item.checked(text).answer, "400 euros")
            XCTAssertThrowsError(try item.checked(answer.replacingOccurrences(of: "400", with: "500")))
            XCTAssertThrowsError(try item.checked(answer.replacingOccurrences(of: "3", with: "8")))
            XCTAssertThrowsError(try item.checked(#"{"answer":"guess","citations":[]}"#))
            XCTAssertThrowsError(try provider.request(prompt: "", model: "../evil?id", key: "fake-key"))
        }
    }

    func testOfflineAndScope() async throws {
        let r = try reader("Form")
        defer { r.close() }
        let access = CloudAccess()
        let cloud = try ReadingRequest.make(
            reader: r, provider: .openAI, model: "test", action: .summary, question: "", selection: false,
            range: "1")
        XCTAssertFalse(access.enabled)
        do {
            _ = try await access.send(cloud, key: "fake")
            XCTFail("Offline request was allowed")
        } catch AskError.offline {}
        r.view.currentSelection = r.document.findString("Annual pass application", withOptions: []).first
        r.ask()
        let before = r.selectionRequest
        r.askAboutSelection()
        XCTAssertEqual(r.panel, .ask)
        XCTAssertGreaterThan(r.selectionRequest, before)
        let request = try ReadingRequest.make(
            reader: r, provider: .excerpts, model: "", action: .question, question: "annual", selection: true,
            range: "1")
        XCTAssertEqual(request.sources, [Passage(page: 1, text: "Annual pass application")])
        XCTAssertFalse(request.prompt.contains("License plate"))
        let local = try await request.local()
        XCTAssertEqual(local.citations.first?.page, 1)
        XCTAssertThrowsError(
            try ReadingRequest.make(
                reader: r, provider: .openAI, model: "test", action: .summary, question: "", selection: false,
                range: "2"))
    }

    func testSplitWindowKeepsTwoReadersAndCommandsIndependent() async throws {
        let a = try reader("Form")
        let b = try reader("Scan")
        let workspace = ReadingWindow(a)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1140, height: 720), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: ReaderScreen(reader: a, recents: {}, choose: {}, workspace: workspace))
        window.orderFront(nil)
        defer {
            window.close()
            a.close()
            b.close()
        }
        workspace.attach(b)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(workspace.active === b)
        XCTAssertTrue(a.view.window === window && b.view.window === window)
        XCTAssertGreaterThan(a.view.frame.width, 100)
        XCTAssertLessThan(a.view.frame.width, 950)
        b.view.autoScales = false
        b.view.scaleFactor = 1.5
        b.ask()
        workspace.activate(a)
        XCTAssertNil(b.panel)
        a.showSearch()
        XCTAssertEqual(a.panel, .search)
        XCTAssertEqual(b.view.scaleFactor, 1.5, accuracy: 0.01)
        workspace.detach()
        XCTAssertNil(workspace.secondary)
        XCTAssertTrue(workspace.active === a)
    }

    func testInterceptedProviderIsGatedAndValidatesQuote() async throws {
        var created = 0
        let cloud = CloudAccess {
            created += 1
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [SimulatedProvider.self]
            return config
        }
        let item = ReadingRequest(
            provider: .openAI, model: "test", action: .question, question: "Total?",
            sources: [Passage(page: 1, text: "The total was 400 euros.")], coverage: "1 page")
        do {
            _ = try await cloud.send(item, key: "synthetic")
            XCTFail("Cloud calls must be disabled initially")
        } catch AskError.offline {}
        XCTAssertEqual(created, 0)
        cloud.enabled = true
        let answer = try await cloud.send(item, key: "synthetic")
        XCTAssertEqual(answer.citations.first?.text, "400 euros")
        cloud.enabled = false
        do {
            _ = try await cloud.send(item, key: "synthetic")
            XCTFail("No more requests after disabling access")
        } catch AskError.offline {}
        XCTAssertEqual(created, 1)
    }

    func testPromptDirectivesPreservedLineBreaksAndWhitespaceValidation() throws {
        let cleaned = ReadingRequest.cleanText("  INGREDIENTS \r\n\r\n\r\n 1/4   cup\tflour \r\n 3 tbsp oil \n\n ")
        XCTAssertEqual(cleaned, "INGREDIENTS\n\n1/4 cup flour\n3 tbsp oil")

        let question = ReadingRequest(
            provider: .device, model: "", action: .question, question: "ingredients in metric",
            sources: [Passage(page: 1, text: cleaned)], coverage: "1 pages with text")
        XCTAssertTrue(question.prompt.hasPrefix("Answer the user's question: ingredients in metric\n\n<sources>\n"))
        XCTAssertFalse(question.prompt.contains("Ask a question"))
        XCTAssertTrue(question.prompt.contains("[Page 1]\nINGREDIENTS\n\n1/4 cup flour\n3 tbsp oil"))

        let translation = ReadingRequest(
            provider: .openAI, model: "test", action: .translate, question: "Spanish",
            sources: [Passage(page: 2, text: "Hello\nWorld")], coverage: "1 pages with text")
        XCTAssertTrue(translation.prompt.hasPrefix("Translate the supplied pages into Spanish.\n\n<sources>\n"))

        XCTAssertFalse(ReadingRequest.localInstructions.contains("Return only JSON"))
        XCTAssertTrue(ReadingRequest.instructions.contains("Return only JSON"))

        let replyAcrossLines =
            #"{"answer":"30 g flour, 45 ml oil","citations":[{"page":1,"text":"1/4 cup flour 3 tbsp oil"}]}"#
        XCTAssertEqual(try question.checked(replyAcrossLines).answer, "30 g flour, 45 ml oil")

        let altered =
            #"{"answer":"30 g flour","citations":[{"page":1,"text":"1/2 cup flour"}]}"#
        XCTAssertThrowsError(try question.checked(altered))
    }
}
