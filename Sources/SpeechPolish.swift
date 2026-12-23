import Foundation

/// A quick local edit shared by dictation and plain-text export. Call once per
/// passage so a restart can't consume the next speaker's first words.
enum SpeechPolish {
    // Keep quoted "um", addresses, "uh-huh", UM, and ambiguous words like "like".
    private static let hesitation = try! NSRegularExpression(pattern: #"""
        (?mx)
        (?: ^ | (?<=[\h,—–…]) | (?<=\.\.\.) )
        (?: [Uu]+(?:m+|h+) | [Ee]+rm+
          | (?i: \[ (?:(?:long|short)\h+)? (?:pause|silence) \]
               | \( (?:(?:long|short)\h+)? (?:pause|silence) \) ) )
        (?=[\h,—–.!?…]|$) (?!\.\w)
        | (?<=[\p{L}\h,]) (?: \.{3,} | …+ ) (?=\h*[\p{L}\p{Sc}\d])
        | (?<=\d) (?: \.{3,} | …+ ) (?=\h+\p{L})
        """#)

    // Restrict phrase restarts to common sentence openings. Keep numbers, names,
    // negatives and common intentional word doubles out of the single-word rule.
    private static let restart = try! NSRegularExpression(pattern: #"""
        (?ix)
        (?<![\w’'@./-])
        ( (?:I|we|you|they|he|she|it) (?:['’](?:m|re|d|ve|ll|s))?
          (?:\h+(?:can|will|should|could|would|want|need|think|mean|have|am|are|was|were)(?:\h+(?:going\h+)?to)?)?
          | (?:can|should|would|could|will|do|did|are) \h+ (?:we|you|they|I)
          | the|a|an|and|but|or|to|of|in|on|for|with|this|my|our|your|please|is
          | (?! (?:had|has|have|do|that|can|will|like|more|so|very|really|much|too|far|long
                   |no|not|never|yes|yeah|right|well|bye|ha|oh|win|go|again|there|here
                   |zero|one|two|three|four|five|six|seven|eight|nine|ten|hundred|thousand|million) \b )
            (?-i:[a-z]{2,40}) )
        (?: [,—–-]? \h+ \1 )+ (?![\w’'@/-])
        """#)

    static func apply(_ text: String) -> String {
        var result = "", cursor = text.startIndex
        let separators = " \t,—–"
        let ranges = hesitation.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
        for (index, range) in ranges.enumerated() {
            result += text[cursor..<range.lowerBound]
            while let last = result.last, separators.contains(last) { result.removeLast() }
            cursor = range.upperBound
            let sentenceStart = result.isEmpty || result.last?.isNewline == true || result.last.map { ".!?".contains($0) } == true
            let next = index + 1 < ranges.count ? ranges[index + 1].lowerBound : text.endIndex
            if sentenceStart {
                while cursor < next, ".!?…".contains(text[cursor]) { text.formIndex(after: &cursor) }
            }
            while cursor < next, separators.contains(text[cursor]) { text.formIndex(after: &cursor) }
            guard cursor < next, !text[cursor].isNewline, !".!?…:;".contains(text[cursor]) else { continue }
            if let last = result.last, !last.isWhitespace { result += " " }
            if sentenceStart, text[cursor].isLowercase, text[text.index(after: cursor)...].first?.isUppercase != true {
                result += text[cursor].uppercased()
                text.formIndex(after: &cursor)
            }
        }
        result += text[cursor...]
        return restart.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1")
    }
}
