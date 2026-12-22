import Foundation

public enum WeightInput {
    /// 100,000.00 in hundredths. Larger entries are rejected instead of truncated.
    public static let maximumHundredths: Int64 = 10_000_000

    public static func text(for weight: Weight, locale: Locale = .current) -> String {
        weight.formattedValue.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    /// Parses a decimal weight into hundredths. Accepts the locale decimal separator.
    /// Returns nil for empty, negative, non-numeric, or out-of-range input.
    public static func hundredths(from raw: String, locale: Locale = .current) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.first != "-" else { return nil }

        let separator = locale.decimalSeparator ?? "."
        var normalized = trimmed
        if separator != "." {
            guard !normalized.contains(".") else { return nil }
            normalized = normalized.replacingOccurrences(of: separator, with: ".")
        }
        guard normalized.filter({ $0 == "." }).count <= 1 else { return nil }
        guard normalized.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        guard normalized != "." else { return nil }

        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        let wholeText = parts[0].isEmpty ? "0" : String(parts[0])
        guard let whole = Int64(wholeText) else { return nil }
        let fraction = parts.count > 1 ? String(parts[1]) : ""

        var hundredths = 0
        if !fraction.isEmpty {
            let padded = (fraction + "00").prefix(2)
            guard let parsed = Int(padded) else { return nil }
            hundredths = parsed
            if fraction.count > 2, let next = fraction.dropFirst(2).first, let digit = next.wholeNumberValue, digit >= 5 {
                hundredths += 1
            }
        }

        let (base, overflow) = whole.multipliedReportingOverflow(by: 100)
        guard !overflow else { return nil }
        let (total, totalOverflow) = base.addingReportingOverflow(Int64(hundredths))
        guard !totalOverflow, total >= 0, total <= maximumHundredths else { return nil }
        return total
    }
}
