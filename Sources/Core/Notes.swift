import Foundation

/// AI notes for one call: title, summary, minutes of the meeting (discussed, decisions) and action items per person.
/// Made from the transcript with the user's own OpenAI or OpenRouter key, and only when they ask (or turn on automatic).
struct Notes: Codable {
    struct Action: Codable { var who: String; var item: String }
    var title: String
    var summary: String
    var discussed: [String]
    var decisions: [String]
    var actions: [Action]
    var model: String
    var made: Date
}

struct NotesError: LocalizedError { let errorDescription: String? }

enum NotesAI {
    private static let system = """
    You write meeting notes from a call transcript. Each line looks like "[mm:ss] Speaker: text".
    Rules:
    - Refer to people exactly by the speaker labels in the transcript ("You", "Speaker 1", or a real name if the transcript has one). Never guess a real name.
    - Only use what was said. Do not invent facts, dates, numbers or owners. If something is unclear, leave it out.
    - Write in English, even if the call mixes Hindi and English. Keep names and product terms as spoken.
    - An action item is something a person clearly agreed to do or was asked to do. If there are none, return an empty list.
    Reply with JSON only, no markdown fences, in this shape:
    {"title": "at most 8 words", "summary": "3 to 5 sentences", "discussed": ["short bullet", ...], "decisions": ["short bullet", ...], "actions": [{"who": "<speaker label>", "item": "what they will do, with the date if one was said"}]}
    """

    /// Calls the provider and returns the notes. Throws a NotesError with a message fit to show the user.
    static func generate(_ tf: TFile, provider: String, model: String, key: String) async throws -> Notes {
        var text = Transcript.turns(tf).map { "[\(Transcript.stamp($0.start))] \($0.label): \($0.text)" }.joined(separator: "\n")
        if text.count > 300_000 { text = String(text.prefix(300_000)) }   // ponytail: very long calls lose their tail; chunking if it ever matters
        let url = URL(string: provider == "openrouter" ? "https://openrouter.ai/api/v1/chat/completions" : "https://api.openai.com/v1/chat/completions")!
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": [["role": "system", "content": system], ["role": "user", "content": text]]])

        let data: Data, code: Int
        do {
            let (d, r) = try await URLSession.shared.data(for: req)
            data = d; code = (r as? HTTPURLResponse)?.statusCode ?? 0
        } catch { throw NotesError(errorDescription: "Couldn't reach \(provider == "openrouter" ? "OpenRouter" : "OpenAI"). Check your internet and try again.") }

        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard code == 200 else {
            let msg = ((body?["error"] as? [String: Any])?["message"] as? String) ?? String(data: data.prefix(140), encoding: .utf8) ?? ""
            logLine("notes failed: \(provider) \(model) HTTP \(code): \(msg)")   // never the key or the transcript
            throw NotesError(errorDescription: code == 401 ? "The key was rejected. Check it in Settings." : "\(provider == "openrouter" ? "OpenRouter" : "OpenAI") said no (\(code)). \(String(msg.prefix(140)))")
        }
        let usage = (body?["usage"] as? [String: Any])?["total_tokens"] as? Int ?? 0
        guard let content = ((body?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String,
              let open = content.firstIndex(of: "{"), let close = content.lastIndex(of: "}"),
              let raw = try? JSONDecoder().decode(Raw.self, from: Data(content[open...close].utf8)) else {
            logLine("notes failed: \(provider) \(model) answer was not the expected JSON")
            throw NotesError(errorDescription: "The model's answer wasn't in the expected format. Try again, or pick another model.")
        }
        logLine("notes made: \(provider) \(model), \(usage) tokens, \(text.count) chars sent")
        return Notes(title: (raw.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines), summary: raw.summary ?? "",
                     discussed: raw.discussed ?? [], decisions: raw.decisions ?? [],
                     actions: (raw.actions ?? []).filter { !$0.item.isEmpty }, model: model, made: Date())
    }

    /// The provider's own list of models that can write notes. OpenAI needs the key to list; OpenRouter's list is public.
    static func models(provider: String, key: String) async throws -> [String] {
        let openrouter = provider == "openrouter"
        var req = URLRequest(url: URL(string: openrouter ? "https://openrouter.ai/api/v1/models" : "https://api.openai.com/v1/models")!, timeoutInterval: 30)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { throw NotesError(errorDescription: "Couldn't reach \(openrouter ? "OpenRouter" : "OpenAI") to load its models.") }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let rows = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["data"] as? [[String: Any]] else {
            throw NotesError(errorDescription: code == 401 ? "The key was rejected, so the model list couldn't load." : "Couldn't load the model list (\(code)).")
        }
        let ids: [String] = rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            if openrouter {   // text in, text out
                let arch = row["architecture"] as? [String: Any]
                let outs = arch?["output_modalities"] as? [String] ?? ["text"], ins = arch?["input_modalities"] as? [String] ?? ["text"]
                return outs == ["text"] && ins.contains("text") ? id : nil
            }
            let chat = ["gpt", "o1", "o3", "o4", "chatgpt"].contains { id.hasPrefix($0) }
            let notChat = ["audio", "realtime", "tts", "transcribe", "image", "embedding", "search", "moderation", "instruct", "codex", "vision"].contains { id.contains($0) }
            return chat && !notChat ? id : nil
        }
        return ids.sorted()
    }

    private struct Raw: Decodable {
        var title: String?, summary: String?, discussed: [String]?, decisions: [String]?, actions: [Notes.Action]?
    }
}

extension Notes {
    /// The notes as a block for the replay page. Everything the model wrote is escaped.
    func html(attendees: [String]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func list(_ title: String, _ items: [String]) -> String {
            items.isEmpty ? "" : "<div><h3>\(title)</h3><ul>" + items.map { "<li>\(esc($0))</li>" }.joined() + "</ul></div>"
        }
        var who: [String] = []
        for a in actions where !who.contains(a.who) { who.append(a.who) }
        let acts = who.isEmpty ? "" : "<div><h3>Action items</h3>" + who.map { w in
            "<div class=\"who\">\(esc(w))</div><ul>" + actions.filter { $0.who == w }.map { "<li>\(esc($0.item))</li>" }.joined() + "</ul>"
        }.joined() + "</div>"
        let people = attendees.isEmpty ? "" : "<div class=\"att\">Attendees: \(esc(attendees.joined(separator: ", ")))</div>"
        return "<section class=\"notes\"><div class=\"nh\"><h2>Notes</h2><span class=\"ai\">Written by AI (\(esc(model))). Check it against the transcript.</span></div>"
            + people + (summary.isEmpty ? "" : "<p class=\"sum\">\(esc(summary))</p>")
            + "<div class=\"cols\">" + list("Discussed", discussed) + list("Decisions", decisions) + acts + "</div></section>"
    }
}
