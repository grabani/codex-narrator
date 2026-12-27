import Foundation

enum SpeechTextCleaner {
    static func clean(_ source: String) -> String {
        var text = source
        text = replacing(#"!\[([^\]]*)\]\([^\)]+\)"#, in: text, with: "$1 image")
        text = replacing(#"\[([^\]]+)\]\(<{0,1}[^\)]+>{0,1}\)"#, in: text, with: "$1")
        text = replacing(#"```[^\n]*\n?"#, in: text, with: "")
        text = text.replacingOccurrences(of: "```", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = replacing(#"(?m)^\s{0,3}#{1,6}\s*"#, in: text, with: "")
        text = replacing(#"(?m)^\s*[-*+]\s+"#, in: text, with: "")
        text = replacing(#"(?m)^\s*\d+[.)]\s+"#, in: text, with: "")
        text = replacing(#"\s+"#, in: text, with: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replacing(_ pattern: String, in source: String, with template: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return source }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return expression.stringByReplacingMatches(in: source, range: range, withTemplate: template)
    }
}
