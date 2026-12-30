import Foundation

public enum FuzzyMatcher {
    /// Returns a positive relevance score if `query` matches `candidate`, or `nil` if not matched.
    public static func score(query: String, candidate: String) -> Int? {
        if query.isEmpty {
            return 100
        }
        let q = query.lowercased()
        let c = candidate.lowercased()

        if c == q {
            return 1000
        }
        if c.hasPrefix(q) {
            let lengthBonus = max(0, 100 - (c.count - q.count))
            return 800 + lengthBonus
        }

        // Handle leading dash matching (e.g. typing "v" or "-v" matching "--verbose")
        let strippedCandidate = c.drop(while: { $0 == "-" })
        let strippedQuery = q.drop(while: { $0 == "-" })
        if !strippedQuery.isEmpty && strippedCandidate.hasPrefix(strippedQuery) {
            return 700 + max(0, 80 - (strippedCandidate.count - strippedQuery.count))
        }

        if let range = c.range(of: q) {
            let distance = c.distance(from: c.startIndex, to: range.lowerBound)
            let isWordBoundary: Bool = {
                guard range.lowerBound > c.startIndex else { return true }
                let prev = c[c.index(before: range.lowerBound)]
                return prev == "-" || prev == "_" || prev == "/" || prev == "." || prev == " "
            }()
            return (isWordBoundary ? 600 : 450) - min(distance * 5, 200)
        }

        // Ordered subsequence match with word-boundary bonuses
        var qIdx = q.startIndex
        var cIdx = c.startIndex
        var score = 200
        var consecutive = 0

        while qIdx < q.endIndex && cIdx < c.endIndex {
            if c[cIdx] == q[qIdx] {
                consecutive += 1
                score += 15 + consecutive * 6
                if cIdx == c.startIndex {
                    score += 20
                } else {
                    let prev = c[c.index(before: cIdx)]
                    if prev == "-" || prev == "_" || prev == "/" || prev == "." {
                        score += 20
                    }
                }
                qIdx = q.index(after: qIdx)
            } else {
                consecutive = 0
                score -= 2
            }
            cIdx = c.index(after: cIdx)
        }

        guard qIdx == q.endIndex else { return nil }
        return max(10, score)
    }
}
