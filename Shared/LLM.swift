import CryptoKit
import Foundation

/// Large-model next-word association configuration, shared between the
/// host app and the keyboard extension through the App Group.
struct LLMConfig {
    var enabled = false
    var baseURL = ""
    var apiKey = ""
    var model = ""
    /// User-editable prompts (empty = built-in default). Edited in the
    /// host app, carried to the keyboard with the rest of the config
    /// (App Group, or clipboard import when the group does not meet),
    /// so prompt tuning never needs an app update.
    var associationPrompt = ""
    var correctionPrompt = ""
    var sentencePrompt = ""

    var isReady: Bool {
        enabled
            && !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Sideload re-signing (BariStore) may substitute the App Group id,
    /// so discover the group actually granted to this process from its
    /// own entitlements instead of trusting the hardcoded name. The app
    /// and keyboard get the same substituted id, so they still meet.
    static let groupID: String = {
        typealias CreateFromSelf = @convention(c) (CFAllocator?) -> CFTypeRef?
        typealias CopyEntitlement = @convention(c) (
            CFTypeRef, CFString, UnsafeMutablePointer<CFError?>?) -> CFTypeRef?
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let createSym = dlsym(rtldDefault, "SecTaskCreateFromSelf"),
           let copySym = dlsym(rtldDefault, "SecTaskCopyValueForEntitlement") {
            let create = unsafeBitCast(createSym, to: CreateFromSelf.self)
            let copy = unsafeBitCast(copySym, to: CopyEntitlement.self)
            if let task = create(nil),
               let value = copy(task,
                                "com.apple.security.application-groups" as CFString,
                                nil),
               let groups = value as? [String],
               let first = groups.first, !first.isEmpty {
                return first
            }
        }
        return "group.com.bianyuan.shuangpin"
    }()

    private static var shared: UserDefaults {
        UserDefaults(suiteName: groupID) ?? .standard
    }

    /// True for our own exported config JSON. It contains the API key,
    /// so clipboard history and paste candidates must never retain it.
    static func isExportedConfig(_ text: String) -> Bool {
        // Prefix gate first: this runs on every clipboard
        // capture / paste candidate, and a multi-MB paste
        // must not be scanned whole (contains) and copied
        // whole (data(using:)) just to learn it is not our
        // config. An exported config is a JSON object whose
        // marker key sits at the top level near the start;
        // anything whose first 8KB has no marker is not it.
        // No size limit is imposed on clipboard content --
        // this only avoids the copies.
        guard text.prefix(8192).contains("shuangpin_llm_config"),
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return false }
        return object["shuangpin_llm_config"] != nil
    }

    @discardableResult
    static func importJSON(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              object["shuangpin_llm_config"] != nil else { return false }
        var config = LLMConfig()
        config.enabled = object["enabled"] as? Bool ?? true
        config.baseURL = object["baseURL"] as? String ?? ""
        config.apiKey = object["apiKey"] as? String ?? ""
        config.model = object["model"] as? String ?? ""
        config.associationPrompt = object["associationPrompt"] as? String ?? ""
        config.correctionPrompt = object["correctionPrompt"] as? String ?? ""
        config.sentencePrompt = object["sentencePrompt"] as? String ?? ""
        guard !config.baseURL.isEmpty, !config.model.isEmpty else { return false }
        config.save()
        return true
    }

    static func load() -> LLMConfig {
        func read(_ defaults: UserDefaults) -> LLMConfig {
            LLMConfig(
                enabled: defaults.bool(forKey: "llm_enabled"),
                baseURL: defaults.string(forKey: "llm_base_url") ?? "",
                apiKey: defaults.string(forKey: "llm_api_key") ?? "",
                model: defaults.string(forKey: "llm_model") ?? "",
                associationPrompt: defaults.string(
                    forKey: "llm_prompt_association") ?? "",
                correctionPrompt: defaults.string(
                    forKey: "llm_prompt_correction") ?? "",
                sentencePrompt: defaults.string(
                    forKey: "llm_prompt_sentence") ?? "")
        }
        let fromShared = read(shared)
        if !fromShared.baseURL.isEmpty || !fromShared.model.isEmpty {
            return fromShared
        }
        // Fallback: config saved inside the keyboard itself, in case the
        // App Group container is unavailable after sideload re-signing.
        return read(.standard)
    }

    func save() {
        for defaults in [Self.shared, UserDefaults.standard] {
            defaults.set(enabled, forKey: "llm_enabled")
            defaults.set(baseURL, forKey: "llm_base_url")
            defaults.set(apiKey, forKey: "llm_api_key")
            defaults.set(model, forKey: "llm_model")
            defaults.set(associationPrompt, forKey: "llm_prompt_association")
            defaults.set(correctionPrompt, forKey: "llm_prompt_correction")
            defaults.set(sentencePrompt, forKey: "llm_prompt_sentence")
        }
    }
}

enum LLMError: LocalizedError {
    case badURL
    case http(Int, String)
    case empty

    var errorDescription: String? {
        switch self {
        case .badURL: return "接口地址不对"
        case .http(let code, let body): return "请求失败（\(code)）\(body)"
        case .empty: return "模型没有返回联想词"
        }
    }
}

enum LLMClient {
    /// Ephemeral, cacheless session: association/sentence
    /// responses are per-context and never reusable, so the
    /// shared URLCache only accumulated them in the
    /// extension for the process lifetime. No disk cache,
    /// no cookie/credential storage either.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// Role lock: the model is an input-method association engine, not a
    /// chat assistant. Short, strict output keeps it fast and on-task.
    // Few-shot examples are load-bearing, not decoration: with a
    // bare "next word" instruction the model answers generic
    // fillers (…也不过这样 → 就好) instead of continuations that
    // collocate with the ending and match the tone (而已/罢了).
    // Examples teach ending-collocation, tone-matching and
    // sentence-closing; keep them short, prompt length is latency.
    static let defaultAssociationPrompt = """
    输入法联想引擎：续写上文光标处紧接着的下一个词或短语，像真人打字一样自然，必须贴合上文话题、语气和结尾搭配；上文已成句时给收尾词，不要硬接无关的通用词；上文以句号结尾时给下一句的开头；上文是歌词、诗句、名言或固定搭配时，优先按原文往下接。只输出 JSON 字符串数组，最多5个，每项1-8字，按可能性排序，不重复上文结尾已有的词，无标点，不解释。无法预测输出 []。
    例：上文「折腾半天也就这样」→["而已","罢了","没什么意思"]
    例：上文「我明天上午去」→["公司","医院","机场","学校"]
    例：上文「这件事我觉得」→["没问题","可以","不太行","再想想"]
    例：上文「你这话说的」→["太见外了","我可不爱听","什么意思"]
    """

    static let defaultCorrectionPrompt =
        "你是输入法纠错引擎。只修正错别字、同音字错误和明显标点错误，不改写、不润色、不增删内容，保持原意和语气。只输出修正后的全文，不要解释。"
    static let defaultSentencePrompt =
        "你是输入法整句引擎。根据拼音给出最可能的一句中文，优先常用语、成语、诗句。只输出这句中文，不要标点，不要解释。"

    /// Baseline first, always: the built-in role
    /// definition is the floor and cannot be
    /// replaced. The App setting is a supplement
    /// appended after it -- flexible, it may add
    /// preferences and style, it just cannot
    /// override the baseline (user decision
    /// 2026-12-29: 基准保底、灵活补充, not a
    /// straitjacket). A stored copy of the old
    /// default counts as no supplement.
    static func prompt(custom: String, fallback: String,
                       guardrail: String) -> String {
        let trimmed = custom.trimmingCharacters(
            in: .whitespacesAndNewlines)
        var result = fallback
        if !trimmed.isEmpty, trimmed != fallback {
            result += "\n用户补充（在基准之上灵活发挥，"
                + "与基准冲突时以基准为准）：\n" + trimmed
        }
        return result + "\n" + guardrail
    }

    /// Immutable baseline for cloud candidate
    /// prediction: role, full-text context, words
    /// and associations first, long sentences
    /// never promoted to the front.
    static let candidateBaselinePrompt = """
    你是输入法候选词预测引擎。根据输入框全部文字（光标前后）和当前拼音，从给定候选词中选最贴合上文语义、搭配和语气的词并排序。以出词和联想词为准：短词、常用词优先；长句子不往前排。只在给定候选中选，不造词、不改词。只输出 JSON 整数数组（候选序号，从0起，按可能性排序），不解释。
    """

    private static func associationPrompt(_ config: LLMConfig) -> String {
        prompt(custom: config.associationPrompt,
               fallback: defaultAssociationPrompt,
               guardrail: "硬性限定：只输出 JSON 字符串数组，最多5个，每项1-8字，无标点，不解释。")
    }

    /// Fetch the model list from an OpenAI-compatible /models endpoint.
    static func fetchModels(config: LLMConfig) async throws -> [String] {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        }
        guard let url = URL(string: base + "/models"),
              url.scheme == "https" || url.scheme == "http" else {
            throw LLMError.badURL
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await Self.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.http(http.statusCode, String(text.prefix(120)))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else {
            throw LLMError.empty
        }
        let models = items.compactMap { $0["id"] as? String }
            .filter { !$0.isEmpty }
            .sorted()
        if models.isEmpty { throw LLMError.empty }
        return models
    }

    static func predict(context: String, config: LLMConfig) async throws -> [String] {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions")
            ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint),
              url.scheme == "https" || url.scheme == "http" else {
            throw LLMError.badURL
        }
        func send(includeSafetyID: Bool) async throws -> (Data, URLResponse) {
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let key = config.apiKey.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            var body: [String: Any] = [
                "model": config.model.trimmingCharacters(in: .whitespaces),
                "messages": [
                    ["role": "system", "content": associationPrompt(config)],
                    ["role": "user", "content": "上文「\(context)」"]
                ],
                "temperature": 0.3,
                // Thinking models spend small budgets on
                // reasoning and return empty content
                // (CF gemma/glm verified 2026-12-29:
                // 48 tokens -> "", 512 -> words).
                "max_tokens": 1024,
                "stream": false
            ]
            if includeSafetyID {
                body["safety_identifier"] = safetyIdentifier()
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await Self.session.data(for: request)
        }
        // Kado requires a stable anonymous safety_identifier on every
        // request; other providers get it only if they ask for it.
        var (data, response) = try await send(
            includeSafetyID: url.host?.contains("kado.so") == true)
        if let http = response as? HTTPURLResponse, http.statusCode == 400,
           String(data: data, encoding: .utf8)?.contains("safety_identifier") == true {
            (data, response) = try await send(includeSafetyID: true)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.http(http.statusCode, String(text.prefix(200)))
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.empty
        }
        let suggestions = parse(content)
        if suggestions.isEmpty { throw LLMError.empty }
        return suggestions
    }

    /// One-tap correction of already-typed text: fix typos and
    /// punctuation only, keep wording and tone.
    static func correct(text: String, config: LLMConfig) async throws -> String {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions")
            ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint),
              url.scheme == "https" || url.scheme == "http"
        else { throw LLMError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespaces),
            "messages": [
                ["role": "system", "content": prompt(
                    custom: config.correctionPrompt,
                    fallback: defaultCorrectionPrompt,
                    guardrail: "硬性限定：只输出修正后的全文，不要解释，不要增删内容。")],
                ["role": "user", "content": text]
            ],
            "temperature": 0.1,
            "max_tokens": 2048,
            "stream": false
        ]
        if url.host?.contains("kado.so") == true {
            body["safety_identifier"] = safetyIdentifier()
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, "")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.empty
        }
        var corrected = content.trimmingCharacters(
            in: .whitespacesAndNewlines)
        for prefix in ["修正后：", "修正后:", "纠正后：", "纠正后:"]
        where corrected.hasPrefix(prefix) {
            corrected = String(corrected.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Rewrite-amplitude guard: a correction roughly keeps length.
        // Anything far off is a rewrite/explanation, not a correction.
        let originalCount = text.count
        let correctedCount = corrected.count
        guard correctedCount > 0,
              correctedCount <= Int(Double(originalCount) * 1.3) + 10,
              correctedCount >= Int(Double(originalCount) * 0.7) - 10
        else { throw LLMError.empty }
        return corrected
    }

    /// Most likely sentence for a full-pinyin string, used when the
    /// local dictionary segmentation cannot know phrases like
    /// 白日依山尽.
    static func sentence(pinyin: String, config: LLMConfig) async throws -> String {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions")
            ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint),
              url.scheme == "https" || url.scheme == "http"
        else { throw LLMError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespaces),
            "messages": [
                ["role": "system", "content": prompt(
                    custom: config.sentencePrompt,
                    fallback: defaultSentencePrompt,
                    guardrail: "硬性限定：只输出这句中文，不要标点，不要解释。")],
                ["role": "user", "content": pinyin]
            ],
            "temperature": 0.1,
            "max_tokens": 1024,
            "stream": false
        ]
        if url.host?.contains("kado.so") == true {
            body["safety_identifier"] = safetyIdentifier()
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, "")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.empty
        }
        let sentence = content.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines
                .union(CharacterSet(charactersIn: "\"'“”‘’《》")))
        // Length guard: one character per syllable, give or take.
        // Explanations and runaway output never reach the candidate bar.
        let syllables = max(pinyin.count / 2, 1)
        guard !sentence.isEmpty,
              sentence.count <= syllables + 2,
              sentence.count >= max(syllables - 2, 1),
              !sentence.contains("\n"),
              !sentence.contains("："), !sentence.contains(":")
        else { throw LLMError.empty }
        return sentence
    }

    /// Cloud candidate rerank: full input-box text
    /// as context, model only reorders the given
    /// candidates (indices out). Any failure throws
    /// and the caller keeps the local order.
    static func rerankCandidates(
        before: String, after: String, pinyin: String,
        candidates: [String], config: LLMConfig
    ) async throws -> [Int] {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions")
            ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint),
              url.scheme == "https" || url.scheme == "http"
        else { throw LLMError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let list = candidates.enumerated()
            .map { "\($0.offset).\($0.element)" }
            .joined(separator: " ")
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespaces),
            "messages": [
                ["role": "system", "content": prompt(
                    custom: config.associationPrompt,
                    fallback: candidateBaselinePrompt,
                    guardrail: "硬性限定：只输出 JSON 整数数组，不解释。")],
                ["role": "user", "content":
                    "输入框全文：\(before)【光标】\(after)\n"
                    + "拼音：\(pinyin)\n候选：\(list)"]
            ],
            "temperature": 0,
            "max_tokens": 1024,
            "stream": false,
            "reasoning_effort": "minimal",
            "enable_thinking": false,
            "thinking": ["type": "disabled"]
        ]
        if url.host?.contains("kado.so") == true {
            body["safety_identifier"] = safetyIdentifier()
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, "")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.empty
        }
        let order = parseIndices(content, count: candidates.count)
        if order.isEmpty { throw LLMError.empty }
        return order
    }

    static func parseIndices(_ content: String, count: Int) -> [Int] {
        var seen = Set<Int>()
        return content
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap { Int($0) }
            .filter { $0 >= 0 && $0 < count && seen.insert($0).inserted }
    }

    /// Streaming prediction: each word is handed over as soon as its
    /// closing quote arrives, so the first suggestion is usable long
    /// before the model finishes. Thinking is disabled where the
    /// provider supports it; a 400 falls back to plain predict().
    static func predictStream(context: String, config: LLMConfig,
                              onWord: @escaping (String) -> Void) async throws -> [String] {
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        let endpoint = base.hasSuffix("/chat/completions")
            ? base : base + "/chat/completions"
        guard let url = URL(string: endpoint),
              url.scheme == "https" || url.scheme == "http" else {
            throw LLMError.badURL
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespaces),
            "messages": [
                ["role": "system", "content": associationPrompt(config)],
                ["role": "user", "content": "上文「\(context)」"]
            ],
            "temperature": 0.3,
            "max_tokens": 1024,
            "stream": true,
            // No thinking: association needs reflexes, not reasoning.
            "reasoning_effort": "minimal",
            "enable_thinking": false,
            "thinking": ["type": "disabled"]
        ]
        if url.host?.contains("kado.so") == true {
            body["safety_identifier"] = safetyIdentifier()
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await Self.session.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            // 400 = provider rejected stream/no-think params: plain
            // fallback. Other errors would just fail twice, slower.
            guard http.statusCode == 400 else {
                throw LLMError.http(http.statusCode, "")
            }
            let suggestions = try await predict(context: context, config: config)
            suggestions.forEach(onWord)
            return suggestions
        }
        var accumulated = ""
        var emitted: [String] = []
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let piece = delta["content"] as? String else { continue }
            accumulated += piece
            // Emit every completed quoted word in the JSON array so far.
            let words = accumulated
                .components(separatedBy: "\"")
                .enumerated()
                .filter { $0.offset % 2 == 1 }
                .map { $0.element }
            // Last fragment may be an unfinished word; only emit words
            // whose closing quote has arrived (odd index with a
            // following separator present in the raw text).
            let completeCount = accumulated.filter { $0 == "\"" }.count / 2
            for raw in words.prefix(completeCount) {
                guard emitted.count < 5,
                      let word = clean([raw]).first,
                      !emitted.contains(word) else { continue }
                emitted.append(word)
                onWord(word)
            }
        }
        if emitted.isEmpty {
            let suggestions = parse(accumulated)
            suggestions.forEach(onWord)
            return suggestions
        }
        return emitted
    }

    /// Stable anonymous ID for providers that require safety_identifier:
    /// SHA-256 of a random per-install UUID, no personal information.
    private static func safetyIdentifier() -> String {
        let defaults = UserDefaults(suiteName: LLMConfig.groupID)
            ?? .standard
        var seed = defaults.string(forKey: "llm_safety_seed") ?? ""
        if seed.isEmpty {
            seed = UUID().uuidString
            defaults.set(seed, forKey: "llm_safety_seed")
            UserDefaults.standard.set(seed, forKey: "llm_safety_seed")
        }
        return SHA256.hash(data: Data(seed.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func parse(_ content: String) -> [String] {
        if let start = content.firstIndex(of: "["),
           let end = content.lastIndex(of: "]"), start < end,
           let data = String(content[start...end]).data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return clean(array)
        }
        let parts = content
            .components(separatedBy: CharacterSet(charactersIn: "\n,，、"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'[]")) }
        return clean(parts)
    }

    private static func clean(_ items: [String]) -> [String] {
        var seen = Set<String>()
        let junk = CharacterSet(charactersIn: "，。！？、；：,.!?;:\"'[]()（）《》…—· ")
        return items
            .map { $0.trimmingCharacters(in: junk) }
            .filter {
                !$0.isEmpty && $0.count <= 8
                    && $0.rangeOfCharacter(from: junk) == nil
                    && seen.insert($0).inserted
            }
            .prefix(5)
            .map { $0 }
    }
}
