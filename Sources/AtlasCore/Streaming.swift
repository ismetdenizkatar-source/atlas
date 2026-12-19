import Foundation

/// What a streamed reply tells the voice loop while Claude is still writing.
public enum StreamEvent: Equatable {
    /// A new model request began; earlier sentences belonged to a turn that is not the final answer.
    case turnStarted
    /// A complete sentence of the current turn, safe to say out loud.
    case sentence(String)
}

/// Cuts streamed text into complete sentences. A sentence ends at . ! ? … followed by whitespace, or at a newline.
public struct SentenceSplitter {
    private var pending: [Character] = []
    private var base = 0
    /// Characters of the raw text up to the end of the last emitted sentence.
    public private(set) var consumed = 0

    public init() {}

    public mutating func feed(_ delta: String) -> [String] {
        pending.append(contentsOf: delta)
        var sentences: [String] = []
        var index = 0
        while index < pending.count {
            let character = pending[index]
            var cut: Int?
            var skip = 0
            if character == "\n" {
                cut = index
                skip = 1
            } else if ".!?…".contains(character), index + 1 < pending.count, pending[index + 1].isWhitespace {
                cut = index + 1
            }
            guard let end = cut else { index += 1; continue }
            let sentence = String(pending[0..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty {
                sentences.append(sentence)
                consumed = base + end
            }
            pending.removeFirst(end + skip)
            base += end + skip
            index = 0
        }
        return sentences
    }
}

/// Decides which streamed sentences are spoken at once, and what is left to say when the full reply arrives.
/// Mirrors `SpeechText.spokenReply`: the first sentence, plus the second when both fit in 160 characters.
public struct StreamedSpeech {
    private let request: String
    private let detailed: Bool
    private var turn: [String] = []
    private var closed = false

    public init(request: String) {
        self.request = request
        detailed = SpeechText.wantsDetail(request)
    }

    public mutating func turnStarted() {
        turn = []
        closed = false
    }

    /// The text to say now, or nil when this sentence is outside the spoken preview.
    public mutating func accept(_ raw: String) -> String? {
        guard !closed else { return nil }
        let sentence = SpeechText.forSpeech(raw)
        guard !sentence.isEmpty else { return nil }
        if detailed {
            turn.append(sentence)
            return sentence
        }
        if turn.isEmpty {
            turn.append(sentence)
            if sentence.count >= 160 { closed = true }
            return sentence
        }
        closed = true
        guard (turn[0] + " " + sentence).count <= 160 else { return nil }
        turn.append(sentence)
        return sentence
    }

    /// What still has to be said once the final reply is known. A reply that does not continue
    /// what was already said (for example a safety correction) is spoken in full.
    public func remainder(for reply: String) -> String {
        let target = SpeechText.spokenReply(reply, request: request)
        let said = turn.joined(separator: " ").split(separator: " ")
        let words = target.split(separator: " ")
        guard !said.isEmpty else { return target }
        guard said.count <= words.count,
              zip(said, words).allSatisfy({ Self.fold($0) == Self.fold($1) }) else { return target }
        return words.dropFirst(said.count).joined(separator: " ")
    }

    private static func fold(_ word: Substring) -> String {
        String(word.lowercased(with: Locale(identifier: "tr_TR")).filter { $0.isLetter || $0.isNumber })
    }
}

/// Rebuilds one assistant response from Messages API server-sent events.
struct SSEAccumulator {
    private var blocks: [Int: [String: JSONValue]] = [:]
    private var partialJSON: [Int: String] = [:]
    private var stopReason = ""
    private var inputTokens = 0
    private var outputTokens = 0

    /// Applies one event; returns streamed text, if the event carried any.
    mutating func handle(_ event: JSONValue) throws -> String? {
        let index = Int(event["index"]?.doubleValue ?? -1)
        switch event["type"]?.stringValue ?? "" {
        case "message_start":
            inputTokens = Int(event["message"]?["usage"]?["input_tokens"]?.doubleValue ?? 0)
        case "content_block_start":
            if case .object(let block)? = event["content_block"] { blocks[index] = block }
        case "content_block_delta":
            guard var block = blocks[index], let delta = event["delta"] else { return nil }
            defer { blocks[index] = block }
            switch delta["type"]?.stringValue ?? "" {
            case "text_delta":
                let text = delta["text"]?.stringValue ?? ""
                block["text"] = .string((block["text"]?.stringValue ?? "") + text)
                return text
            case "input_json_delta":
                partialJSON[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
            case "citations_delta":
                if let citation = delta["citation"] {
                    block["citations"] = .array((block["citations"]?.arrayValue ?? []) + [citation])
                }
            case "thinking_delta":
                block["thinking"] = .string((block["thinking"]?.stringValue ?? "") + (delta["thinking"]?.stringValue ?? ""))
            case "signature_delta":
                block["signature"] = .string((block["signature"]?.stringValue ?? "") + (delta["signature"]?.stringValue ?? ""))
            default:
                break
            }
        case "content_block_stop":
            if let json = partialJSON.removeValue(forKey: index), !json.isEmpty, blocks[index] != nil {
                blocks[index]?["input"] = (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? [:]
            }
        case "message_delta":
            if let reason = event["delta"]?["stop_reason"]?.stringValue { stopReason = reason }
            if let output = event["usage"]?["output_tokens"]?.doubleValue { outputTokens = Int(output) }
        case "error":
            let body = (try? JSONEncoder().encode(JSONValue.object(["error": event["error"] ?? [:]]))) ?? Data()
            throw AtlasError.from(status: 0, body: body)
        default:
            break
        }
        return nil
    }

    func turn() -> AssistantTurn {
        let content = blocks.keys.sorted().compactMap { blocks[$0] }.map { JSONValue.object($0) }
        return ClaudeClient.assistantTurn(content: content, stopReason: stopReason,
                                          inputTokens: inputTokens, outputTokens: outputTokens)
    }
}
