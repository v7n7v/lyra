#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import LyraCore

/// B1: AI providers (OpenAI-compatible + Anthropic), error mapping, URL validation, factory. No network:
/// every request goes through a stub transport.
final class AIProviderTests: XCTestCase {
    // MARK: - Stub transport

    final class StubTransport: AIHTTPTransport, @unchecked Sendable {
        enum Step {
            case response(AIHTTPResponse)
            case failure(Error)
        }
        private let lock = NSLock()
        private var steps: [Step]
        private var recorded: [URLRequest] = []

        init(_ steps: [Step]) { self.steps = steps }

        var requests: [URLRequest] { lock.withLock { recorded } }

        func send(_ request: URLRequest) async throws -> AIHTTPResponse {
            let step: Step = lock.withLock {
                recorded.append(request)
                return steps.count > 1 ? steps.removeFirst() : steps[0]
            }
            switch step {
            case .response(let r): return r
            case .failure(let e): throw e
            }
        }
    }

    private let secretKey = "sk-test-SECRET-1234567890"
    private let schema = #"{"type":"object","properties":{"picks":{"type":"array","items":{"type":"string"}}},"required":["picks"]}"#

    private func aiRequest(timeout: Double = 30) -> AIRequest {
        AIRequest(system: "You are a DJ.", user: "Pick songs.", schemaName: "set plan!", jsonSchema: schema,
                  maxOutputTokens: 500, timeoutSeconds: timeout)
    }

    private func chatBody(content: String, model: String = "gpt-test", prompt: Int = 12, completion: Int = 7) -> Data {
        let object: [String: Any] = [
            "model": model,
            "choices": [["index": 0, "message": ["role": "assistant", "content": content]]],
            "usage": ["prompt_tokens": prompt, "completion_tokens": completion]
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    private func ok(_ content: String = #"{"picks":["a"]}"#) -> StubTransport.Step {
        .response(AIHTTPResponse(status: 200, body: chatBody(content: content)))
    }

    private func status(_ code: Int, _ message: String, headers: [String: String] = [:]) -> StubTransport.Step {
        let body = try! JSONSerialization.data(withJSONObject: ["error": ["message": message]])
        return .response(AIHTTPResponse(status: code, headers: headers, body: body))
    }

    private func json(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
    }

    private func provider(_ kind: AIProviderKind = .openAI, base: String = "", model: String = "m1", key: String? = nil,
                          steps: [StubTransport.Step], memory: AIProviderMemory = AIProviderMemory()) -> (OpenAICompatibleProvider, StubTransport) {
        let transport = StubTransport(steps)
        let p = OpenAICompatibleProvider(config: AIProviderConfig(kind: kind, baseURL: base, model: model),
                                         apiKey: key ?? secretKey, transport: transport, memory: memory)
        return (p, transport)
    }

    // MARK: - Request building

    func testOpenAIRequestShape() async throws {
        let (p, t) = provider(.openAI, steps: [ok()])
        let response = try await p.complete(aiRequest())
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer \(secretKey)")
        XCTAssertNil(req.value(forHTTPHeaderField: "HTTP-Referer"))
        XCTAssertEqual(req.timeoutInterval, 30)
        let body = json(req)
        XCTAssertEqual(body["model"] as? String, "m1")
        XCTAssertEqual(body["max_tokens"] as? Int, 500)
        XCTAssertEqual(body["temperature"] as? Double, 0.7)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages[0]["content"], "You are a DJ.")
        XCTAssertEqual(messages[1]["content"], "Pick songs.")
        let format = try XCTUnwrap(body["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let inner = try XCTUnwrap(format["json_schema"] as? [String: Any])
        XCTAssertEqual(inner["name"] as? String, "setplan")
        XCTAssertEqual(inner["strict"] as? Bool, false)
        XCTAssertNotNil(inner["schema"] as? [String: Any])
        XCTAssertEqual(response.model, "gpt-test")
        XCTAssertEqual(response.usage, AIUsage(inputTokens: 12, outputTokens: 7))
        XCTAssertEqual(String(decoding: response.json, as: UTF8.self), #"{"picks":["a"]}"#)
    }

    func testOpenRouterSendsAttributionHeaders() async throws {
        let (p, t) = provider(.openRouter, steps: [ok()])
        _ = try await p.complete(aiRequest())
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(req.value(forHTTPHeaderField: "HTTP-Referer"), "https://github.com/v7n7v/lyra")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Title"), "Lyra")
    }

    func testBaseURLJoinWorksWithAndWithoutTrailingSlash() async throws {
        for base in ["https://example.com/v1", "https://example.com/v1/", "  https://example.com/v1//  "] {
            let (p, t) = provider(.custom, base: base, steps: [ok()])
            _ = try await p.complete(aiRequest())
            XCTAssertEqual(t.requests.first?.url?.absoluteString, "https://example.com/v1/chat/completions", base)
        }
        // Gemini's preset ends in a slash.
        let (g, gt) = provider(.gemini, steps: [ok()])
        _ = try await g.complete(aiRequest())
        XCTAssertEqual(gt.requests.first?.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
    }

    func testLocalServerWithoutKeySendsNoAuthorizationHeader() async throws {
        let (p, t) = provider(.ollama, key: "", steps: [ok()])
        _ = try await p.complete(aiRequest())
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
    }

    func testEmptyModelIsOmittedFromBody() async throws {
        let (p, t) = provider(.openRouter, model: "", steps: [ok()])
        _ = try await p.complete(aiRequest())
        XCTAssertNil(json(try XCTUnwrap(t.requests.first))["model"])
    }

    // MARK: - JSON mode fallback

    func testFallsBackFromJSONSchemaToJSONObject() async throws {
        let (p, t) = provider(steps: [status(400, "Unsupported response_format json_schema"), ok()])
        let response = try await p.complete(aiRequest())
        XCTAssertEqual(t.requests.count, 2)
        let second = json(t.requests[1])
        XCTAssertEqual((second["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        let system = ((second["messages"] as? [[String: String]])?.first?["content"]) ?? ""
        XCTAssertTrue(system.contains("JSON Schema"), "json_object mode still tells the model the schema")
        XCTAssertEqual(String(decoding: response.json, as: UTF8.self), #"{"picks":["a"]}"#)
    }

    func testFallsBackToNoResponseFormatWithExtraSystemLine() async throws {
        let (p, t) = provider(steps: [status(422, "schema not supported"), status(400, "response_format is invalid"), ok()])
        _ = try await p.complete(aiRequest())
        XCTAssertEqual(t.requests.count, 3)
        let third = json(t.requests[2])
        XCTAssertNil(third["response_format"])
        let system = ((third["messages"] as? [[String: String]])?.first?["content"]) ?? ""
        XCTAssertTrue(system.contains("Reply with one JSON object only."))
    }

    func testStopsAfterLastFallbackAndReportsHTTPError() async {
        let (p, t) = provider(steps: [status(400, "bad response_format")])
        do {
            _ = try await p.complete(aiRequest())
            XCTFail("expected an error")
        } catch let error as AIProviderError {
            guard case .http(let code, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, 400)
            XCTAssertEqual(t.requests.count, 3, "json_schema, json_object, none")
        } catch { XCTFail("\(error)") }
    }

    func testUnrelated400IsNotRetried() async {
        let (p, t) = provider(steps: [status(400, "context length exceeded")])
        do {
            _ = try await p.complete(aiRequest())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(t.requests.count, 1)
        }
    }

    func testRemembersTheModeThatWorked() async throws {
        let memory = AIProviderMemory()
        let (p, t) = provider(steps: [status(400, "json_schema unsupported"), ok(), ok()], memory: memory)
        _ = try await p.complete(aiRequest())
        _ = try await p.complete(aiRequest())
        XCTAssertEqual(t.requests.count, 3, "the second call goes straight to json_object")
        XCTAssertEqual((json(t.requests[2])["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        // A different model on the same server starts over at json_schema.
        let (other, ot) = provider(model: "m2", steps: [ok()], memory: memory)
        _ = try await other.complete(aiRequest())
        XCTAssertEqual((json(ot.requests[0])["response_format"] as? [String: Any])?["type"] as? String, "json_schema")
    }

    func testSwitchesToMaxCompletionTokensAndDropsTemperatureWhenRefused() async throws {
        let (p, t) = provider(steps: [
            status(400, "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."),
            status(400, "Unsupported value: 'temperature' does not support 0.7 with this model."),
            ok()])
        _ = try await p.complete(aiRequest())
        let last = json(t.requests[2])
        XCTAssertNil(last["max_tokens"])
        XCTAssertEqual(last["max_completion_tokens"] as? Int, 500)
        XCTAssertNil(last["temperature"])
    }

    // MARK: - Parsing

    func testParsesFencedAndChattyContent() async throws {
        let cases: [(String, String)] = [
            ("```json\n{\"picks\":[\"a\",\"b\"]}\n```", #"{"picks":["a","b"]}"#),
            ("Sure! Here is the plan:\n```\n{\"picks\":[\"x\"]}\n```\nEnjoy.", #"{"picks":["x"]}"#),
            ("Here you go {\"picks\":[\"q}\"]} thanks {ignored}", #"{"picks":["q}"]}"#),
            ("  \n{\"picks\":[]}\n", #"{"picks":[]}"#),
            ("```json{\"a\":1}```\n", #"{"a":1}"#),
            ("```json {\"a\":1} ```\nEnjoy!", #"{"a":1}"#),
            ("```\nnothing to see\n``` but here: {\"a\":2}", #"{"a":2}"#)
        ]
        for (content, expected) in cases {
            let (p, _) = provider(steps: [ok(content)])
            let response = try await p.complete(aiRequest())
            XCTAssertEqual(String(decoding: response.json, as: UTF8.self), expected, content)
        }
    }

    func testDefaultTransportIsOneSharedSession() {
        // Every default path uses `URLSessionAITransport.shared`, so a long set reuses one URLSession.
        XCTAssertTrue(URLSessionAITransport.shared === URLSessionAITransport.shared)
    }

    func testRejectsNonObjectContent() async {
        for content in ["[1,2,3]", "no json here at all", "{\"unterminated\": ", ""] {
            let (p, _) = provider(steps: [ok(content)])
            do {
                _ = try await p.complete(aiRequest())
                XCTFail("expected invalidJSON for \(content)")
            } catch let error as AIProviderError {
                guard case .invalidJSON = error else { return XCTFail("\(error)") }
            } catch { XCTFail("\(error)") }
        }
    }

    func testContentGivenAsPartsIsJoined() async throws {
        let object: [String: Any] = ["choices": [["message": ["content": [["type": "text", "text": "{\"picks\":"], ["type": "text", "text": "[\"z\"]}"]]]]]]
        let body = try JSONSerialization.data(withJSONObject: object)
        let (p, _) = provider(steps: [.response(AIHTTPResponse(status: 200, body: body))])
        let response = try await p.complete(aiRequest())
        XCTAssertEqual(String(decoding: response.json, as: UTF8.self), #"{"picks":["z"]}"#)
        XCTAssertEqual(response.model, "m1", "falls back to the configured model")
        XCTAssertEqual(response.usage, AIUsage())
    }

    // MARK: - Anthropic

    private func anthropic(model: String = "", steps: [StubTransport.Step]) -> (AnthropicProvider, StubTransport) {
        let transport = StubTransport(steps)
        return (AnthropicProvider(config: AIProviderConfig(kind: .anthropic, model: model), apiKey: secretKey, transport: transport), transport)
    }

    private func anthropicBody(_ blocks: [[String: Any]]) -> StubTransport.Step {
        let object: [String: Any] = ["model": "claude-haiku-5-5-20261001", "content": blocks,
                                     "usage": ["input_tokens": 90, "output_tokens": 33]]
        return .response(AIHTTPResponse(status: 200, body: try! JSONSerialization.data(withJSONObject: object)))
    }

    func testAnthropicRequestAndToolUseParsing() async throws {
        let step = anthropicBody([["type": "text", "text": "thinking"],
                                  ["type": "tool_use", "id": "t1", "name": "setplan", "input": ["picks": ["a", "b"]]]])
        let (p, t) = anthropic(steps: [step])
        let response = try await p.complete(aiRequest())
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), secretKey)
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual(req.value(forHTTPHeaderField: "content-type"), "application/json")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        let body = json(req)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5", "default model when none is set")
        XCTAssertEqual(body["max_tokens"] as? Int, 500)
        XCTAssertEqual(body["system"] as? String, "You are a DJ.")
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages, [["role": "user", "content": "Pick songs."]])
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["name"] as? String, "setplan")
        XCTAssertNotNil(tools.first?["description"])
        XCTAssertNotNil((tools.first?["input_schema"] as? [String: Any])?["properties"])
        let choice = try XCTUnwrap(body["tool_choice"] as? [String: String])
        XCTAssertEqual(choice, ["type": "tool", "name": "setplan"])

        let decoded = try JSONSerialization.jsonObject(with: response.json) as? [String: Any]
        XCTAssertEqual(decoded?["picks"] as? [String], ["a", "b"])
        XCTAssertEqual(response.usage, AIUsage(inputTokens: 90, outputTokens: 33))
        XCTAssertEqual(response.model, "claude-haiku-5-5-20261001")
    }

    func testAnthropicUsesConfiguredModelAndFallsBackToTextJSON() async throws {
        let (p, t) = anthropic(model: "claude-custom", steps: [anthropicBody([["type": "text", "text": "```json\n{\"picks\":[\"t\"]}\n```"]])])
        let response = try await p.complete(aiRequest())
        XCTAssertEqual(json(try XCTUnwrap(t.requests.first))["model"] as? String, "claude-custom")
        XCTAssertEqual(String(decoding: response.json, as: UTF8.self), #"{"picks":["t"]}"#)
    }

    func testAnthropicWithoutToolOrJSONIsInvalid() async {
        let (p, _) = anthropic(steps: [anthropicBody([["type": "text", "text": "I cannot help."]])])
        do {
            _ = try await p.complete(aiRequest())
            XCTFail("expected an error")
        } catch let error as AIProviderError {
            guard case .invalidJSON = error else { return XCTFail("\(error)") }
        } catch { XCTFail("\(error)") }
    }

    // MARK: - Error mapping

    private func failure(_ step: StubTransport.Step, key: String? = nil) async -> AIProviderError? {
        let (p, _) = provider(key: key, steps: [step])
        do {
            _ = try await p.complete(aiRequest())
            return nil
        } catch let error as AIProviderError {
            return error
        } catch {
            return .network("unexpected \(error)")
        }
    }

    func testAuthFailuresMapToKeyRejected() async {
        for code in [401, 403] {
            let error = await failure(status(code, "Invalid API key sk-test-SECRET-1234567890"))
            XCTAssertEqual(error, .http(status: code, message: "The provider rejected the key"))
        }
    }

    func testRateLimitCarriesRetryAfter() async {
        let seconds = await failure(status(429, "slow down", headers: ["Retry-After": "12"]))
        XCTAssertEqual(seconds, .rateLimited(retryAfterSeconds: 12))
        let date = await failure(status(429, "slow down", headers: ["retry-after": "Wed, 21 Oct 2026 07:28:00 GMT"]))
        XCTAssertEqual(date, .rateLimited(retryAfterSeconds: nil))
        let none = await failure(status(429, "slow down"))
        XCTAssertEqual(none, .rateLimited(retryAfterSeconds: nil))
    }

    func testOtherStatusesAreShortAndRedacted() async throws {
        let long = String(repeating: "x", count: 900) + " sk-test-SECRET-1234567890 " + String(repeating: "y", count: 50)
        let error = await failure(status(500, "upstream failed: \(long)"))
        guard case .http(let code, let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(code, 500)
        XCTAssertLessThanOrEqual(message.count, 300)

        let echoed = await failure(status(502, "bad gateway for Bearer \(secretKey) and key \(secretKey)"))
        guard case .http(_, let text)? = echoed else { return XCTFail("\(String(describing: echoed))") }
        XCTAssertFalse(text.contains(secretKey))
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertTrue(text.contains("[redacted]"))
    }

    func testPlainTextErrorBodyIsUsed() async {
        let step = StubTransport.Step.response(AIHTTPResponse(status: 503, body: Data("Service\nUnavailable".utf8)))
        let error = await failure(step)
        XCTAssertEqual(error, .http(status: 503, message: "Service Unavailable"))
    }

    func testTransportErrorMapping() async {
        let timeout = await failure(.failure(URLError(.timedOut)))
        XCTAssertEqual(timeout, .timeout)
        let cancelled = await failure(.failure(URLError(.cancelled)))
        XCTAssertEqual(cancelled, .cancelled)
        let cancellation = await failure(.failure(CancellationError()))
        XCTAssertEqual(cancellation, .cancelled)
        let offline = await failure(.failure(URLError(.notConnectedToInternet)))
        guard case .network? = offline else { return XCTFail("\(String(describing: offline))") }
    }

    func testKeyNeverAppearsInAnyErrorString() async {
        let steps: [StubTransport.Step] = [
            status(401, "bad key \(secretKey)"), status(403, secretKey), status(429, "x \(secretKey)"),
            status(500, "oops \(secretKey)"), status(400, "invalid \(secretKey)"),
            .failure(URLError(.cannotFindHost)), .failure(URLError(.timedOut)),
            .response(AIHTTPResponse(status: 200, body: Data("not json \(secretKey)".utf8))),
            ok("no object, only the key \(secretKey)")
        ]
        for step in steps {
            guard let error = await failure(step) else { continue }
            let all = "\(error) \(String(describing: error)) \(error.userMessage) \(error as NSError)"
            XCTAssertFalse(all.contains(secretKey), all)
            XCTAssertFalse(all.contains("SECRET"), all)
        }
    }

    func testHardDeadlineProducesTimeout() async {
        final class Hanging: AIHTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> AIHTTPResponse {
                try await Task.sleep(for: .seconds(30))
                return AIHTTPResponse(status: 200)
            }
        }
        let p = OpenAICompatibleProvider(config: AIProviderConfig(kind: .openAI, model: "m"), apiKey: "k", transport: Hanging(), memory: AIProviderMemory())
        let started = Date()
        do {
            _ = try await p.complete(aiRequest(timeout: 1))
            XCTFail("expected a timeout")
        } catch let error as AIProviderError {
            XCTAssertEqual(error, .timeout)
            XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        } catch { XCTFail("\(error)") }
    }

    // MARK: - URL validation

    func testBaseURLValidation() throws {
        XCTAssertNoThrow(try AIProviderSupport.validatedBaseURL("https://api.example.com/v1"))
        XCTAssertNoThrow(try AIProviderSupport.validatedBaseURL("http://localhost:11434/v1"))
        XCTAssertNoThrow(try AIProviderSupport.validatedBaseURL("http://127.0.0.1:1234/v1"))
        XCTAssertNoThrow(try AIProviderSupport.validatedBaseURL("http://[::1]:8080/v1"))
        for bad in ["http://api.example.com/v1", "ftp://example.com", "api.example.com/v1", "", "   ", "https://",
                    "https://user:pass@example.com/v1", "https://example.com/v1?key=abc", "http://localhost.evil.com/v1",
                    "file:///etc/passwd"] {
            XCTAssertThrowsError(try AIProviderSupport.validatedBaseURL(bad), bad) { error in
                guard case AIProviderError.invalidBaseURL(let reason) = error else { return XCTFail("\(error)") }
                XCTAssertFalse(reason.contains("pass"), "the message never echoes the URL")
            }
        }
    }

    func testProvidersRejectInsecureBaseURLBeforeAnyRequest() async {
        let (p, t) = provider(.custom, base: "http://api.example.com/v1", steps: [ok()])
        do {
            _ = try await p.complete(aiRequest())
            XCTFail("expected invalidBaseURL")
        } catch let error as AIProviderError {
            guard case .invalidBaseURL = error else { return XCTFail("\(error)") }
            XCTAssertTrue(t.requests.isEmpty)
        } catch { XCTFail("\(error)") }
        let transport = StubTransport([ok()])
        let a = AnthropicProvider(config: AIProviderConfig(kind: .anthropic, baseURL: "http://evil.example.com/v1"), apiKey: secretKey, transport: transport)
        do {
            _ = try await a.complete(aiRequest())
            XCTFail("expected invalidBaseURL")
        } catch {
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    // MARK: - Factory

    func testFactoryWithoutKeyIsUnconfigured() async {
        let secrets = FakeSecretStore()
        for kind in AIProviderKind.allCases where kind.requiresKey {
            let p = AIProviderFactory.make(config: AIProviderConfig(kind: kind, model: "m"), secrets: secrets, transport: StubTransport([ok()]))
            XCTAssertTrue(p is UnconfiguredAIProvider, "\(kind)")
            do {
                _ = try await p.complete(aiRequest())
                XCTFail("expected missingKey")
            } catch let error as AIProviderError {
                XCTAssertEqual(error, .missingKey)
            } catch { XCTFail("\(error)") }
        }
        // The two-argument entry point the app uses behaves the same.
        XCTAssertTrue(AIProviderFactory.make(config: AIProviderConfig(kind: .openAI), secrets: secrets) is UnconfiguredAIProvider)
    }

    func testFactoryPicksProviderPerKind() {
        let secrets = FakeSecretStore([.aiProvider(.openAI): "  k1  ", .aiProvider(.anthropic): "k2"])
        let t = StubTransport([ok()])
        XCTAssertTrue(AIProviderFactory.make(config: AIProviderConfig(kind: .openAI), secrets: secrets, transport: t) is OpenAICompatibleProvider)
        XCTAssertTrue(AIProviderFactory.make(config: AIProviderConfig(kind: .anthropic), secrets: secrets, transport: t) is AnthropicProvider)
        // Local servers need no key.
        XCTAssertTrue(AIProviderFactory.make(config: AIProviderConfig(kind: .ollama), secrets: secrets, transport: t) is OpenAICompatibleProvider)
        XCTAssertTrue(AIProviderFactory.make(config: AIProviderConfig(kind: .lmStudio), secrets: secrets, transport: t) is OpenAICompatibleProvider)
    }

    func testFactoryTrimsTheStoredKey() async throws {
        let secrets = FakeSecretStore([.aiProvider(.openAI): "  k1\n"])
        let t = StubTransport([ok()])
        let p = AIProviderFactory.make(config: AIProviderConfig(kind: .openAI, model: "m"), secrets: secrets, transport: t, memory: AIProviderMemory())
        _ = try await p.complete(aiRequest())
        XCTAssertEqual(t.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer k1")
    }

    func testConnectionReportsModelOrError() async {
        let secrets = FakeSecretStore([.aiProvider(.openAI): secretKey])
        let good = StubTransport([.response(AIHTTPResponse(status: 200, body: chatBody(content: #"{"ok":true}"#, model: "gpt-reported")))])
        let result = await AIProviderFactory.testConnection(config: AIProviderConfig(kind: .openAI, model: "gpt"), secrets: secrets,
                                                            transport: good, memory: AIProviderMemory())
        XCTAssertEqual(result, .success("gpt-reported"))
        let body = good.requests.first.map(json)
        let user = ((body?["messages"] as? [[String: String]])?.last?["content"]) ?? ""
        XCTAssertTrue(user.contains("ok"))

        let bad = StubTransport([status(401, "nope")])
        let failed = await AIProviderFactory.testConnection(config: AIProviderConfig(kind: .openAI, model: "gpt"), secrets: secrets,
                                                            transport: bad, memory: AIProviderMemory())
        XCTAssertEqual(failed, .failure(.http(status: 401, message: "The provider rejected the key")))

        let none = await AIProviderFactory.testConnection(config: AIProviderConfig(kind: .openAI), secrets: FakeSecretStore(),
                                                          transport: good, memory: AIProviderMemory())
        XCTAssertEqual(none, .failure(.missingKey))
    }

    func testListModels() async {
        let body = try! JSONSerialization.data(withJSONObject: ["data": [["id": "b-model"], ["id": "a-model"], ["id": "a-model"]]])
        let t = StubTransport([.response(AIHTTPResponse(status: 200, body: body))])
        let secrets = FakeSecretStore([.aiProvider(.openRouter): secretKey])
        let result = await AIProviderFactory.listModels(config: AIProviderConfig(kind: .openRouter), secrets: secrets, transport: t)
        XCTAssertEqual(result, .success(["a-model", "b-model"]))
        XCTAssertEqual(t.requests.first?.httpMethod, "GET")
        XCTAssertEqual(t.requests.first?.url?.absoluteString, "https://openrouter.ai/api/v1/models")
        let missing = await AIProviderFactory.listModels(config: AIProviderConfig(kind: .openAI), secrets: FakeSecretStore(), transport: t)
        XCTAssertEqual(missing, .failure(.missingKey))
    }

    func testPresetHints() {
        XCTAssertEqual(AIProviderKind.anthropic.modelHint, "claude-haiku-5-5")
        XCTAssertEqual(AIProviderKind.openAI.modelHint, "provider's model name, e.g. from its website")
        XCTAssertTrue(AIProviderKind.custom.baseURLIsPrimary)
        XCTAssertFalse(AIProviderKind.openAI.baseURLIsPrimary)
    }
}
