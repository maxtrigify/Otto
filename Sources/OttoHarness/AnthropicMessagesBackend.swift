import Foundation
import OttoTools

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct AnthropicMessagesBackend: HarnessModelBackend {
  public let providerID = "anthropic"
  private let apiKey: String
  private let endpoint: URL
  private let session: URLSession
  private let maximumOutputTokens: Int

  public init(
    apiKey: String,
    endpoint: URL = URL(string: "https://api.anthropic.com/v1/messages")!,
    session: URLSession = .shared,
    maximumOutputTokens: Int = 16_000
  ) {
    self.apiKey = apiKey
    self.endpoint = endpoint
    self.session = session
    self.maximumOutputTokens = maximumOutputTokens
  }

  public func complete(_ request: HarnessBackendRequest) async throws -> HarnessBackendResponse {
    let messages = try requestMessages(for: request)
    let urlRequest = try makeURLRequest(
      body: requestBody(for: request, messages: messages, stream: false))
    let (data, response) = try await session.data(for: urlRequest)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw HarnessError.providerRequestFailed(
        "Anthropic request failed: \(HarnessSSE.errorMessage(data))")
    }
    return try parseResponse(data, priorMessages: messages)
  }

  public func complete(
    _ request: HarnessBackendRequest, onTextDelta: @Sendable (String) -> Void
  ) async throws -> HarnessBackendResponse {
    let messages = try requestMessages(for: request)
    let urlRequest = try makeURLRequest(
      body: requestBody(for: request, messages: messages, stream: true))
    var accumulator = AnthropicStreamAccumulator()
    switch try await HarnessSSE.stream(
      urlRequest, session: session,
      onObject: { object in
        if let delta = try accumulator.ingest(object) { onTextDelta(delta) }
      })
    {
    case .completed:
      let data = try JSONSerialization.data(withJSONObject: accumulator.responseObject)
      return try parseResponse(data, priorMessages: messages)
    case .unsupported:
      return try await complete(request)
    case .httpError(_, let body):
      throw HarnessError.providerRequestFailed(
        "Anthropic request failed: \(HarnessSSE.errorMessage(body))")
    }
  }

  private func makeURLRequest(body: Data) -> URLRequest {
    var urlRequest = URLRequest(url: endpoint)
    urlRequest.httpMethod = "POST"
    urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
    urlRequest.httpBody = body
    return urlRequest
  }

  private static let ephemeralCacheControl: JSONValue = .object([
    "type": .string("ephemeral")
  ])

  func requestBody(
    for request: HarnessBackendRequest, messages: [JSONValue]? = nil, stream: Bool = false
  ) throws -> Data {
    let rawMessages = try messages ?? requestMessages(for: request)
    let cachedMessages = Self.applyingCacheBreakpoint(to: rawMessages)
    let systemValue: JSONValue =
      request.systemInstructions.isEmpty
      ? .string("")
      : .array([
        .object([
          "type": .string("text"),
          "text": .string(request.systemInstructions),
          "cache_control": Self.ephemeralCacheControl,
        ])
      ])
    var body: [String: JSONValue] = [
      "model": .string(request.modelID),
      "max_tokens": .number(Double(maximumOutputTokens)),
      "system": systemValue,
      "messages": .array(cachedMessages),
    ]
    if stream { body["stream"] = .bool(true) }
    if !request.tools.isEmpty {
      let names = HarnessToolNaming.safeNames(request.tools)
      var toolObjects: [[String: JSONValue]] = request.tools.compactMap { tool in
        guard let name = names.first(where: { $0.value == tool.name })?.key else { return nil }
        return [
          "name": .string(name),
          "description": .string(String(tool.description.prefix(1_024))),
          "input_schema": tool.inputSchema,
        ]
      }
      if !toolObjects.isEmpty {
        toolObjects[toolObjects.count - 1]["cache_control"] = Self.ephemeralCacheControl
        body["tools"] = .array(toolObjects.map(JSONValue.object))
      }
    }
    if let effort = request.reasoningEffort {
      body["thinking"] = .object(["type": .string("adaptive")])
      body["output_config"] = .object(["effort": .string(effort)])
    }
    return try HarnessJSON.stableEncoder.encode(JSONValue.object(body))
  }

  /// Attaches a single ephemeral cache breakpoint to the latest cacheable block in `messages`,
  /// stripping any stale `cache_control` markers from earlier turns so multi-turn tool loops stay
  /// within Anthropic's 4-breakpoint ceiling.
  private static func applyingCacheBreakpoint(to messages: [JSONValue]) -> [JSONValue] {
    guard !messages.isEmpty else { return messages }
    var result = messages.map(strippingCacheControl(from:))
    for index in stride(from: result.count - 1, through: 0, by: -1) {
      if let marked = attachingCacheBreakpoint(to: result[index]) {
        result[index] = marked
        break
      }
    }
    return result
  }

  private static func strippingCacheControl(from message: JSONValue) -> JSONValue {
    guard case .object(var object) = message,
      case .array(let blocks) = object["content"]
    else { return message }
    object["content"] = .array(
      blocks.map { block in
        guard case .object(var dict) = block, dict["cache_control"] != nil else { return block }
        dict.removeValue(forKey: "cache_control")
        return .object(dict)
      })
    return .object(object)
  }

  private static func attachingCacheBreakpoint(to message: JSONValue) -> JSONValue? {
    guard case .object(var object) = message, let content = object["content"] else { return nil }
    switch content {
    case .string(let text):
      guard !text.isEmpty else { return nil }
      object["content"] = .array([
        .object([
          "type": .string("text"),
          "text": .string(text),
          "cache_control": ephemeralCacheControl,
        ])
      ])
      return .object(object)
    case .array(var blocks):
      for blockIndex in stride(from: blocks.count - 1, through: 0, by: -1) {
        guard case .object(var block) = blocks[blockIndex] else { continue }
        let type = block["type"]
        if type == .string("thinking") || type == .string("redacted_thinking") { continue }
        if type == .string("text"), case .string(let text) = block["text"], text.isEmpty {
          continue
        }
        block["cache_control"] = ephemeralCacheControl
        blocks[blockIndex] = .object(block)
        object["content"] = .array(blocks)
        return .object(object)
      }
      return nil
    default:
      return nil
    }
  }

  func parseResponse(_ data: Data, priorMessages: [JSONValue]) throws -> HarnessBackendResponse {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rawContent = object["content"] as? [[String: Any]]
    else { throw HarnessError.malformedProviderResponse("Anthropic returned malformed JSON.") }
    var text: [String] = []
    var toolCalls: [HarnessToolCall] = []
    for block in rawContent {
      switch block["type"] as? String {
      case "text":
        if let value = block["text"] as? String { text.append(value) }
      case "tool_use":
        guard let id = block["id"] as? String, let name = block["name"] as? String else {
          continue
        }
        toolCalls.append(
          HarnessToolCall(
            id: id,
            name: name,
            arguments: try HarnessJSON.value(block["input"] ?? [:])))
      default: continue
      }
    }
    let assistantContent = try rawContent.map(HarnessJSON.value)
    let continuationMessages =
      priorMessages + [
        .object(["role": .string("assistant"), "content": .array(assistantContent)])
      ]
    return HarnessBackendResponse(
      providerContinuation: .object(["messages": .array(continuationMessages)]),
      text: text.joined(separator: "\n"),
      toolCalls: toolCalls,
      usage: HarnessTokenUsage.parse(object["usage"]),
      stopReason: HarnessStopReason.normalize(object["stop_reason"] as? String))
  }

  private func requestMessages(for request: HarnessBackendRequest) throws -> [JSONValue] {
    switch request.input {
    case .conversation(let messages):
      return HarnessImages.messages(
        messages,
        textBlock: { .object(["type": .string("text"), "text": .string($0)]) },
        imageBlock: {
          .object([
            "type": .string("image"),
            "source": .object([
              "type": .string("base64"), "media_type": .string($0.mimeType),
              "data": .string($0.base64),
            ]),
          ])
        })
    case .toolResults(let results):
      guard case .object(let continuation) = request.providerContinuation,
        case .array(var messages) = continuation["messages"]
      else {
        throw HarnessError.malformedProviderResponse(
          "Anthropic tool continuation is missing its assistant message.")
      }
      messages.append(
        .object([
          "role": .string("user"),
          "content": .array(
            results.map {
              .object([
                "type": .string("tool_result"),
                "tool_use_id": .string($0.callID),
                "content": .string($0.output),
              ])
            }),
        ]))
      return messages
    }
  }
}
