import Foundation
import Security

/// Non-secret settings live in a JSON file; the secret key lives in the Keychain.
struct Config: Codable {
    var endpoint = "storage.googleapis.com"   // or s3.amazonaws.com
    var region = "auto"                        // GCS: "auto"; S3: e.g. "us-east-1"
    var bucket = ""
    var prefix = ""                            // e.g. "recordings"
    var accessKey = ""
    var askConsent = true                      // "tell everyone you're recording" prompt
    var transcribe = true                      // transcribe on this Mac after each call
    var offerCalls = true                      // offer to record when a call app starts using the mic
    var hotkeyKey = 15                         // Carbon virtual key code of the record shortcut (15 = R)
    var hotkeyMods = 6144                      // Carbon modifiers: control 4096 + option 2048 (+ shift 512, command 256)
    var hotkeyLabel = "⌃⌥R"                    // how the shortcut is shown to the user
    var videoQuality = "sharp"                 // "sharp" (up to 1920 wide) or "light" (1280 wide, smaller files)
    var autoUpload = true                      // upload right after the call is transcribed; off = upload by hand
    var model = "auto"                         // speech engine id: auto, parakeet-v3, parakeet-v2, whisper:<variant>
    var languages = ["en"]                     // languages you speak on calls (Automatic uses them to pick a model)
    var indicModel = "whisper:openai_whisper-large-v3_947MB"   // what Automatic uses for languages Parakeet can't do
    var hindiScript = "devanagari"             // "devanagari" or "latin" (Hinglish)
    var aiProvider = "openai"                  // AI notes: "openai" or "openrouter" (the key itself lives in the Keychain)
    var aiModel = "gpt-4o-mini"                // OpenRouter ids look like "openai/gpt-4o-mini"
    var aiAuto = false                         // write notes after every call; off = only when you press Generate notes

    init() {}
    // tolerant decode so adding a field never wipes saved settings
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? endpoint
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? region
        bucket = try c.decodeIfPresent(String.self, forKey: .bucket) ?? bucket
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? prefix
        accessKey = try c.decodeIfPresent(String.self, forKey: .accessKey) ?? accessKey
        askConsent = try c.decodeIfPresent(Bool.self, forKey: .askConsent) ?? askConsent
        transcribe = try c.decodeIfPresent(Bool.self, forKey: .transcribe) ?? transcribe
        offerCalls = try c.decodeIfPresent(Bool.self, forKey: .offerCalls) ?? offerCalls
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? model
        languages = try c.decodeIfPresent([String].self, forKey: .languages) ?? languages
        indicModel = try c.decodeIfPresent(String.self, forKey: .indicModel) ?? indicModel
        hindiScript = try c.decodeIfPresent(String.self, forKey: .hindiScript) ?? hindiScript
        autoUpload = try c.decodeIfPresent(Bool.self, forKey: .autoUpload) ?? autoUpload
        videoQuality = try c.decodeIfPresent(String.self, forKey: .videoQuality) ?? videoQuality
        hotkeyKey = try c.decodeIfPresent(Int.self, forKey: .hotkeyKey) ?? hotkeyKey
        hotkeyMods = try c.decodeIfPresent(Int.self, forKey: .hotkeyMods) ?? hotkeyMods
        hotkeyLabel = try c.decodeIfPresent(String.self, forKey: .hotkeyLabel) ?? hotkeyLabel
        aiProvider = try c.decodeIfPresent(String.self, forKey: .aiProvider) ?? aiProvider
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? aiModel
        aiAuto = try c.decodeIfPresent(Bool.self, forKey: .aiAuto) ?? aiAuto
    }

    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SkimaRecorder")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static var file: URL { dir.appendingPathComponent("config.json") }

    static func load() -> Config {
        (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: file))) ?? Config()
    }
    func save() { try? JSONEncoder().encode(self).write(to: Config.file) }
}

enum Keychain {
    private static let service = "ai.skima.recorder"
    private static let account = "secret-key"
    private static let aiAccount = "ai-notes-key"   // your OpenAI / OpenRouter key

    static func secret(_ account: String = account) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func aiKey() -> String? { secret(aiAccount) }
    static func setAIKey(_ s: String) { setSecret(s, aiAccount) }

    static func setSecret(_ s: String, _ account: String = account) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !s.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(s.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
