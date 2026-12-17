import Foundation

// PDF masks are not DateFormatter patterns (YYYY is a week-year in Unicode).
enum FormDate {
    private static let pattern = try! NSRegularExpression(
        pattern:
            #"(?i)(?:MM?\s*[/.-]\s*DD?|DD?\s*[/.-]\s*MM?)\s*[/.-]\s*(?:YYYY|AAAA|YY|AA)|(?:YYYY|AAAA)\s*[/.-]\s*MM?\s*[/.-]\s*DD?|(?:MMDD|DDMM)(?:YYYY|AAAA|YY)|(?:YYYY|AAAA)MMDD|(?:MM DD|DD MM) (?:YYYY|AAAA)"#
    )

    static func mask(_ label: String) -> String? {
        let text = label.uppercased()
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range, in: text)
        else { return nil }
        let raw = String(text[range]).replacingOccurrences(of: "A", with: "Y")
        return raw.contains(where: { "/.-".contains($0) }) ? raw.filter { !$0.isWhitespace } : raw
    }

    static func labelKey(_ label: String) -> String {
        let stripped = pattern.stringByReplacingMatches(
            in: label, range: NSRange(label.startIndex..., in: label), withTemplate: "")
        return stripped.folding(
            options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")
        ).filter(\.isLetter)
    }

    static func isBirth(_ label: String) -> Bool {
        ["dateofbirth", "dob", "birthdate", "fechadenacimiento", "fechanacimiento"].contains(labelKey(label))
    }

    static func isToday(_ label: String, besideSignature: Bool = false) -> Bool {
        let key = labelKey(label)
        if besideSignature && ["date", "fecha"].contains(key) { return true }
        return [
            "today", "todaysdate", "todaydate", "currentdate", "datesigned", "signeddate", "signaturedate",
            "dateofsignature",
            "applicantsignaturedate", "signingdate", "dateofsigning", "applicationdate", "dateofapplication",
            "fechadehoy", "fechaactual", "fechadefirma", "fechadelafirma",
            "fechadesolicitud",
        ].contains(key)
    }

    static func unrelated(_ label: String) -> Bool {
        let key = labelKey(label)
        return isBirth(label)
            || [
                "birth", "nacimiento", "expir", "caduc", "startdate", "enddate", "arrival",
                "departure", "duedate", "eventdate", "appointment", "issuedate",
            ].contains { key.contains($0) }
    }

    static func today(_ date: Date, mask: String?) -> String {
        let calendar = Calendar(identifier: .gregorian)
        if let mask {
            return render(
                year: calendar.component(.year, from: date), month: calendar.component(.month, from: date),
                day: calendar.component(.day, from: date), mask: mask)
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMdd")
        return formatter.string(from: date)
    }

    private static func render(year: Int, month: Int, day: Int, mask: String) -> String {
        let monthString = mask.contains("MM") ? String(format: "%02d", month) : String(month)
        let dayString = mask.contains("DD") ? String(format: "%02d", day) : String(day)
        return mask.replacingOccurrences(of: "YYYY", with: String(format: "%04d", year))
            .replacingOccurrences(of: "YY", with: String(format: "%02d", year % 100))
            .replacingOccurrences(of: "MM", with: monthString).replacingOccurrences(of: "M", with: monthString)
            .replacingOccurrences(of: "DD", with: dayString).replacingOccurrences(of: "D", with: dayString)
    }

    // Only calendar-valid interpretations with a full source year are usable.
    static func conversions(_ raw: String, mask: String) -> [String] {
        let normalized = raw.lowercased().replacingOccurrences(of: " de ", with: " ")
        let parts = normalized.split { "/.,- ".contains($0) }.map(String.init)
        guard parts.count == 3 else { return [] }
        var values: [String] = []
        func add(_ year: Int, _ month: Int, _ day: Int) {
            guard (1000...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
                DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day)
                    .isValidDate
            else { return }
            let result = render(year: year, month: month, day: day, mask: mask)
            if !values.contains(result) { values.append(result) }
        }
        if parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
            add(year, month, day)
        } else if parts[2].count == 4, let year = Int(parts[2]) {
            if let a = Int(parts[0]), let b = Int(parts[1]) {
                add(year, a, b)
                add(year, b, a)
            } else {
                let m = Int(parts[0]) == nil ? 0 : 1
                guard let day = Int(parts[1 - m]) else { return [] }
                for locale in ["en_US_POSIX", "es_ES"] {
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.locale = Locale(identifier: locale)
                    if let index = (calendar.monthSymbols + calendar.shortMonthSymbols).firstIndex(where: {
                        $0.lowercased().replacingOccurrences(of: ".", with: "") == parts[m]
                    }) {
                        add(year, index % 12 + 1, day)
                    }
                }
            }
        }
        return values
    }
}

struct DateSlot: Identifiable, Equatable {
    var id = UUID()
    let bounds: CGRect
    let format: String?
}
