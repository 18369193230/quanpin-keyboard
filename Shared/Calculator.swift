import Foundation

// MARK: - Calculator (candidate-bar expressions)

enum Calculator {
    static func format(_ value: Double) -> String {
        if value == value.rounded() && abs(value) < 1e15 {
            return String(Int64(value))
        }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Candidate-bar titles for a typed expression:
    /// "123+456=579" first (space commits it), the
    /// bare result second. Pure digits, a trailing
    /// operator, or an unparseable string offer
    /// nothing -- calculation only claims the strip
    /// on an explicit operator, so digit entry in
    /// either mode never misfires.
    ///
    /// A selected title can keep calculating in
    /// place: typing an operator after
    /// "1365+1365=2730" appends to the whole title
    /// ("1365+1365=2730+365"), never deleting the
    /// earlier expression. Only the segment after
    /// the last "=" is evaluated -- it already
    /// starts from the previous result -- while
    /// earlier segments must still parse, so a
    /// malformed chain offers nothing. A title
    /// with no continuation ("1365+1365=2730")
    /// offers nothing: its last segment is a bare
    /// number with no operator.
    static func candidates(
        expression raw: String
    ) -> [String] {
        let expression = raw.hasSuffix("=")
            ? String(raw.dropLast()) : raw
        let segments = expression.split(
            separator: "=",
            omittingEmptySubsequences: false)
        guard let current = segments.last,
              segments.dropLast().allSatisfy({
                  evaluate(String($0)) != nil
              })
        else { return [] }
        let operators: Set<Character> = [
            "+", "-", "×", "÷", "%", "*", "/"]
        guard current.contains(where: {
                  operators.contains($0) }),
              let last = current.last,
              last.isNumber || last == ")",
              let value = evaluate(String(current)),
              value.isFinite
        else { return [] }
        let result = format(value)
        return ["\(expression)=\(result)", result]
    }

    /// Trailing arithmetic expression in existing
    /// field text, so a number already in the input
    /// box can be the left operand: "价格123" ->
    /// "123", "共(3+4)" -> "(3+4)". Only digits and
    /// +−*/().%×÷ extend the suffix; the suffix must
    /// end in a digit or ")" and parse (a bare
    /// number parses). Length-capped; O(suffix).
    static func trailingExpression(
        in text: String
    ) -> String? {
        let allowed: Set<Character> = [
            "+", "-", "*", "/", "%", "(", ")",
            ".", "×", "÷"]
        var suffix: [Character] = []
        for ch in text.reversed() {
            guard ch.isNumber || allowed.contains(ch),
                  suffix.count < 64
            else { break }
            suffix.append(ch)
        }
        // A leading sign/operator belongs to the
        // preceding text, not the operand, unless
        // it opens a parenthesised group.
        while let first = suffix.last,
              "+*/%×÷".contains(first) {
            suffix.removeLast()
        }
        let expression = String(suffix.reversed())
        guard let last = expression.last,
              last.isNumber || last == ")",
              expression.contains(where: \.isNumber),
              evaluate(expression) != nil
        else { return nil }
        return expression
    }

    static func evaluate(_ expression: String) -> Double? {
        var parser = Parser(expression)
        guard let value = parser.parseExpression(), parser.atEnd else { return nil }
        return value
    }

    private struct Parser {
        private let chars: [Character]
        private var index = 0

        init(_ expression: String) {
            chars = Array(expression.replacingOccurrences(of: "×", with: "*")
                .replacingOccurrences(of: "÷", with: "/"))
        }

        var atEnd: Bool { index >= chars.count }

        private mutating func peek() -> Character? {
            index < chars.count ? chars[index] : nil
        }

        mutating func parseExpression() -> Double? {
            guard var value = parseTerm() else { return nil }
            while let op = peek(), op == "+" || op == "-" {
                index += 1
                guard let rhs = parseTerm() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        private mutating func parseTerm() -> Double? {
            guard var value = parseFactor() else { return nil }
            while let op = peek(), op == "*" || op == "/" || op == "%" {
                index += 1
                guard let rhs = parseFactor() else { return nil }
                if op == "*" { value *= rhs }
                else if op == "/" { if rhs == 0 { return nil }; value /= rhs }
                else { value = value.truncatingRemainder(dividingBy: rhs) }
            }
            return value
        }

        private mutating func parseFactor() -> Double? {
            if peek() == "-" {
                index += 1
                guard let value = parseFactor() else { return nil }
                return -value
            }
            if peek() == "(" {
                index += 1
                guard let value = parseExpression(), peek() == ")" else { return nil }
                index += 1
                return value
            }
            var number = ""
            var dotSeen = false
            while let ch = peek(), ch.isNumber || ch == "." {
                if ch == "." {
                    if dotSeen { return nil }
                    dotSeen = true
                }
                number.append(ch)
                index += 1
            }
            guard !number.isEmpty else { return nil }
            return Double(number)
        }
    }
}
