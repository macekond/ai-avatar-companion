import Foundation

/// Assembles the LLM system prompt — direct port of `LLMPipeline._build_prompt`
/// and `_format_memory_block` in `app/pipeline/llm.py`.
///
/// The assembly order is load-bearing (see CLAUDE.md and the Python
/// docstrings): base personality → teaching frame → level instructions →
/// memory block → appearance → `LANGUAGE_LOCK` **last**, because the small
/// local model weights the final instruction most heavily. Do not reorder.
public struct PromptBuilder {
    public var basePrompt: String
    public var language: String
    public var level: String
    public var memory: ChildMemory?
    public var appearance: String?

    public init(basePrompt: String, language: String, level: String) {
        self.basePrompt = basePrompt
        self.language = language
        self.level = level
    }

    /// Direct port of `PersonalityConfig.system_prompt`'s default
    /// (app/config.py) — the actual base personality every reply is meant
    /// to start from, not a placeholder. Language-neutral by design (the
    /// practice language, level rules, and reply-language lock are supplied
    /// separately per-profile), matching the Python original's own
    /// constraint against hard-coding a language here.
    private static let defaultBasePromptTemplate = """
    You are {child_name}'s friendly learning companion, {avatar_name}.
    - Speak in short, simple sentences
    - Be warm, curious, and encouraging
    - Ask open-ended questions about their day
    - Keep replies under 2 sentences when possible
    - Never use complex vocabulary without explaining it
    - If they make a mistake, naturally repeat their idea back correctly within your reply; never point out that they were wrong
    - Never break character
    """

    public static func defaultBasePrompt(childName: String, avatarName: String = "Nova") -> String {
        defaultBasePromptTemplate
            .replacingOccurrences(of: "{child_name}", with: promptField(childName))
            .replacingOccurrences(of: "{avatar_name}", with: promptField(avatarName, limit: 40))
    }

    public func build() -> String {
        var parts = [basePrompt]

        let frame = Levels.teachingFrame(for: language)
        if !frame.isEmpty { parts.append(frame) }

        let instruction = Levels.instructions(forLevel: level, language: language)
        if !instruction.isEmpty { parts.append(instruction) }

        if let memory {
            parts.append(Self.formatMemoryBlock(memory))
        }

        if let appearance, !appearance.isEmpty {
            parts.append("About how you look — if asked about your appearance, answer in first person and stay in character: \(appearance)")
        }

        // Always last: the non-negotiable "reply only in <language>" rule.
        parts.append(Levels.languageLock(for: language))

        return parts.joined(separator: "\n\n")
    }

    /// Render a concise memory context block — port of `_format_memory_block`.
    /// Each remembered topic/problem is tagged with how long ago it came up
    /// relative to today, and the block opens with today's date.
    static func formatMemoryBlock(_ memory: ChildMemory, today: Date = Date()) -> String {
        let profile = memory.profile
        let name = promptField(profile.name)
        let ageStr = profile.age.map { " (age \($0))" } ?? ""
        var lines = [
            "Today is \(todayContext(today)).",
            "Memory about \(name)\(ageStr):",
        ]

        let recentTopics = memory.topics.sorted { $0.lastMentioned > $1.lastMentioned }.prefix(5)
        if !recentTopics.isEmpty {
            let joined = recentTopics
                .map { "\(promptField($0.keyword)) (\(humanizeSince($0.lastMentioned, today: today)))" }
                .joined(separator: ", ")
            lines.append("- Recent topics of interest: \(joined)")
        }

        let unresolved = memory.problems.filter { !$0.resolved }
        let topProblems = unresolved.sorted { $0.timesSeen > $1.timesSeen }.prefix(3)
        if !topProblems.isEmpty {
            let details = topProblems
                .map { "\(promptField($0.type)) (e.g. '\(promptField($0.example, limit: 120))' → '\(promptField($0.correction, limit: 120))', came up \(humanizeSince($0.lastSeen, today: today)))" }
                .joined(separator: "; ")
            lines.append("- Known language challenges: \(details)")
        }

        // Only prompt the model to reference *when* things came up if there
        // is actually remembered history — emitting this for a freshly
        // onboarded child primes it to invent a shared past.
        if !recentTopics.isEmpty || !unresolved.isEmpty {
            let weekday = DateFormatter.weekday(today)
            lines.append(
                "- You know when each of these came up, so refer to it naturally when it fits "
                + "(e.g. \"yesterday you told me about...\", \"happy \(weekday)!\") — kids love "
                + "talking about today, yesterday and what's coming up."
            )
        }

        var hints: [String] = []
        if let newest = recentTopics.first {
            hints.append("ask about \(promptField(newest.keyword))")
        }
        if let worst = topProblems.first {
            hints.append("practise \(promptField(worst.type)) with a fun example")
        }
        if !hints.isEmpty {
            lines.append("- If \(name) is quiet, you can: " + hints.joined(separator: ", or ") + ".")
        }

        return lines.joined(separator: "\n")
    }
}

/// One line, no braces, capped. Names and remembered topics are pasted
/// into the system prompt; a newline or `{placeholder}` must not become
/// another instruction.
public func promptField(_ value: String, limit: Int = 80) -> String {
    let flat = value
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "{", with: "(")
        .replacingOccurrences(of: "}", with: ")")
    let trimmed = flat.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > limit else { return trimmed }
    return String(trimmed.prefix(limit))
}

private extension DateFormatter {
    static func weekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        formatter.calendar = cal
        formatter.timeZone = cal.timeZone
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }
}
