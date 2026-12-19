import Foundation

// The app owns one workspace. Profile changes happen only on the main thread.
enum L10n {
    static let choices = ["system", "zh-CN", "en-US", "qps-ploc"]
    static let messages: [String: [String: String]] = {
        guard let url = Bundle.main.url(forResource: "messages", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: [String: String]].self, from: data)
        else { return [:] }
        return table
    }()

    static private(set) var choice = "system"
    static var language: String {
        if choice != "system" { return choice }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? "zh-CN" : "en-US"
    }
    static var locale: Locale { Locale(identifier: language == "zh-CN" ? "zh-CN" : "en-US") }

    static func load(_ profile: URL) {
        let url = profile.appendingPathComponent("language.txt")
        let saved = (try? String(contentsOf: url, encoding: .ascii))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = ProcessInfo.processInfo.environment["CROSSDEVICE_LANG"] ?? saved ?? "system"
        choice = choices.contains(value) ? value : "system"
    }

    static func save(_ value: String, profile: URL) throws {
        guard choices.contains(value) else { return }
        try (value + "\n").write(to: profile.appendingPathComponent("language.txt"), atomically: true, encoding: .ascii)
        choice = value
    }

    static func name(_ value: String) -> String {
        switch value {
        case "en-US": return messages["language.english"]?["en-US"] ?? value
        case "zh-CN": return messages["language.chinese"]?["zh-CN"] ?? value
        case "qps-ploc": return L("language.test")
        default: return L("language.system")
        }
    }

    static let singular = ["ui.results": "history.one", "ui.delete_entries": "history.delete_one",
                           "ui.devices_2": "devices.one", "ui.devices_3": "devices.one",
                           "ui.items": "queue.one", "ui.received_files": "inbox.one"]
    static let slot = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
}

func L(_ key: String, _ values: String...) -> String {
    let language = L10n.language
    let selected = language != "zh-CN" && values.first == "1" ? L10n.singular[key] ?? key : key
    guard let pair = L10n.messages[selected], var text = pair[language] ?? pair["en-US"] else { return key }
    if language == "qps-ploc" {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = core.map { "aeiou".contains($0) ? "\($0)\($0)" : String($0) }.joined()
        text = text.replacingOccurrences(of: core, with: "⟦\(expanded)⟧")
    }
    // Replace original ranges once. Braces in user-provided names are literal.
    if !values.isEmpty {
        for match in L10n.slot.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let digits = Range(match.range(at: 1), in: text), let index = Int(text[digits]),
                  values.indices.contains(index), let range = Range(match.range, in: text) else { continue }
            text.replaceSubrange(range, with: values[index])
        }
    }
    return text
}
