import Foundation

enum Attribute: String, Codable, CaseIterable {
    case name = "Full name"
    case birth = "Date of birth"
    case email = "Email"
    case phone = "Phone"
    case street = "Street address"
    case city = "City"
    case region = "State and ZIP"
    case plate = "License plate"
    case postal = "Postal code"
    case country = "Country"
    case given = "First name"
    case family = "Last name"
    case state = "State or province"

    init?(label: String) {
        if FormDate.isBirth(label) {
            self = .birth
            return
        }
        let label = label.replacingOccurrences(
            of: #"^\s*\d{1,3}[.)-]\s*"#, with: "", options: .regularExpression)
        guard !label.contains(where: \.isNumber) else { return nil }
        let key = label.folding(
            options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")
        )
        .filter { $0.isLetter }
        switch key {
        case "name", "fullname", "nombre", "nombrecompleto": self = .name
        case "birthdate", "dateofbirth", "dob", "fechadenacimiento", "dateofbirthmmddyyyy": self = .birth
        case "email", "emailaddress", "correo", "correoelectronico": self = .email
        case "phone", "phonenumber", "mobile", "telefono", "numerodetelefono", "mobilephone", "telephone",
            "tel", "celular":
            self = .phone
        case "street", "streetaddress", "address", "addressline", "direccion": self = .street
        case "city", "ciudad": self = .city
        case "statezip", "stateandzip", "stateandzipcode", "statezipcode": self = .region
        case "postalcode", "postcode", "zip", "zipcode", "codigopostal": self = .postal
        case "country", "pais": self = .country
        case "firstname", "givenname", "givennames", "forename", "primernombre", "nombres": self = .given
        case "lastname", "familyname", "surname", "apellidos", "apellido": self = .family
        case "state", "province", "provincia", "stateorprovince": self = .state
        case "plate", "licenseplate", "licenceplate", "matricula": self = .plate
        default: return nil
        }
    }
}

struct Evidence: Codable, Equatable, Identifiable {
    var id = UUID()
    let value: String
    let source: String
    let excerpt: String
    let uncertain: Bool
    let temporary: Bool
    var model: String?
    var contextual: Bool?
    var recognized: Bool?
    var derived: Bool?
}

struct ReviewItem: Identifiable, Codable, Equatable {
    let id: String
    let label: String
    let attribute: Attribute?
    let page: Int
    var bounds: CGRect
    let overlay: UUID?
    let required: Bool
    var candidates: [Evidence] = []
    var confirmed = false
    var skipped = false
    var manual = false
    var chosen: UUID?
    var fromTemporary = false
    var dateFormat: String?
    var reviewOnly: Bool?
    var inferredCaption: Bool?
    var repeated: Bool?
    var partialPostal: Bool?
    var contextualMatch: Bool?

    var unfinished: Bool { manual && !confirmed }

    var conflictReason: String {
        if manual { return "Check your manual edit before confirming." }
        if attribute == .birth, candidates.contains(where: { first in
            candidates.contains {
                $0.source == first.source && $0.excerpt == first.excerpt && $0.value != first.value
            }
        }) { return "The day and month could be reversed. Choose the correct date." }
        if Set(candidates.map { $0.value.lowercased() }).count > 1 {
            return "The sources suggest different answers. Choose the value for this form."
        }
        if contextualMatch == true || candidates.contains(where: {
            $0.contextual == true || ($0.model != nil && LocalFacts.needsContext($0.excerpt))
        }) {
            return "The source may describe another person or an earlier detail."
        }
        if partialPostal == true || (attribute == .region && candidates.first?.value.contains(where: \.isLetter) == false) {
            return "Only a postal code was found. Check whether a state is needed."
        }
        if inferredCaption == true { return "The field was identified from its printed caption." }
        if overlay != nil { return "Check the detected field and its position on the page." }
        if repeated == true { return "This field appears more than once. Check which entry belongs here." }
        if candidates.contains(where: { $0.model != nil }) { return "AI matched this value. Verify the source." }
        if candidates.contains(where: { $0.recognized == true }) {
            return "This value came from OCR. Compare it with the scanned page."
        }
        if candidates.contains(where: { $0.derived == true }) {
            return "This answer was derived from other details. Check the original wording."
        }
        if attribute == .birth { return "Verify the date and its format against the source." }
        return "Check the extracted value against the original text."
    }

    var previewValue: String? {
        guard !confirmed, !skipped, !manual, reviewOnly != true, let first = candidates.first else {
            return nil
        }
        if attribute == .region && !first.value.contains(where: \.isLetter) { return nil }
        if state == .ready { return first.value }
        guard candidates.allSatisfy({ $0.value.caseInsensitiveCompare(first.value) == .orderedSame }) else {
            return nil
        }
        return first.value
    }

    enum State: String {
        case ready = "Ready"
        case conflict = "Needs review"
        case missing = "Missing"
        case confirmed = "Confirmed"
        case skipped = "Left blank"
    }
    var state: State {
        if skipped { return .skipped }
        if confirmed { return .confirmed }
        if manual { return .conflict }
        guard let first = candidates.first else { return .missing }
        if reviewOnly == true { return .conflict }
        if candidates.contains(where: {
            $0.uncertain || $0.value.caseInsensitiveCompare(first.value) != .orderedSame
        }) {
            return .conflict
        }
        return .ready
    }

    func value(in answers: Answers) -> String {
        if let overlay { return answers.overlays.first { $0.id == overlay }?.text ?? "" }
        return answers.fields[id] ?? ""
    }

    func put(_ value: String, in answers: inout Answers) {
        if let overlay {
            answers.overlays.removeAll { $0.id == overlay }
            if !value.isEmpty {
                answers.overlays.append(OverlayText(id: overlay, page: page, bounds: bounds, text: value))
            }
        } else {
            answers.fields[id] = value.isEmpty ? nil : value
        }
    }
}

struct Review: Equatable, Codable {
    let profileID: UUID
    let revision: UUID
    let name: String
    var items: [ReviewItem]
    var engine: String?
    var referenceIDs: Set<UUID>?
    var pending: [ReviewItem] { items.filter { !$0.confirmed && !$0.skipped } }
    var exceptions: [ReviewItem] { pending.filter { $0.state != .ready } }
    var ready: [ReviewItem] { pending.filter { $0.state == .ready } }

    // Only explicitly accepted answers may survive a session-only source.
    enum CodingKeys: String, CodingKey { case profileID, revision, name, items, engine, referenceIDs }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profileID, forKey: .profileID)
        try c.encode(revision, forKey: .revision)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(engine, forKey: .engine)
        try c.encodeIfPresent(referenceIDs, forKey: .referenceIDs)
        let persistent = items.map { item in
            var saved = item
            if saved.candidates.contains(where: \.temporary) && !saved.confirmed {
                // A competing temporary fact must never silently become a ready answer.
                // After recovery we can no longer compare a correction with the discarded source.
                if saved.manual { saved.fromTemporary = true }
                saved.candidates = []
            } else {
                if saved.fromTemporary { saved.chosen = nil }
                saved.candidates.removeAll(where: \.temporary)
            }
            return saved
        }
        try c.encode(persistent, forKey: .items)
    }
}

// Conservative local extraction. Values always come from a selected source.
enum LocalFacts {
    typealias Facts = [Attribute: [Evidence]]

    static func needsContext(_ line: String) -> Bool {
        line.range(
            of: #"(?i)\b(previous|old|former|expired|other|spouse|partner|child|parent|emergency|guarantor)\b"#,
            options: .regularExpression) != nil
    }

    private static let patterns: [(Attribute, String)] = [
        (
            .birth,
            #"(?i)\b(?:born(?: on)?|date of birth|dob|birthdate|fecha de nacimiento|nac[ií](?: el)?)\s*[:=]?\s*((?:\d{1,2}[-/.][\p{L}]+[-/.]\d{4}|\d{4}[-/.][\p{L}]+[-/.]\d{1,2}))\b"#
        ),
        (.name, #"(?i)^([\p{L}’' -]+?)(?:,?\s+born\b)"#),
        (
            .birth,
            #"(?i)\b(?:born(?: on)?|date of birth|dob|birthdate|fecha de nacimiento|nac[ií](?: el)?)\s*[:=]?\s*((?:[\p{L}]+\.?\s+\d{1,2}(?:st|nd|rd|th)?,?|\d{1,2}(?:st|nd|rd|th)?\s+(?:de\s+)?[\p{L}]+\.?)\s+(?:de\s+)?\d{4})\b"#
        ),
        (
            .postal,
            #"(?i)\b(?:postal code|post ?code|zip(?: code)?|c[oó]digo postal)\s*[:=]\s*([\p{L}0-9 -]{3,12})$"#
        ),

        // Keep initials and suffixes intact, stopping before a birth clause or the next label.
        (
            .name,
            #"(?i)(?:^|\b)(?:i['’]m|my name is|full\s*name\s*[:=]|name\s*:|nombre\s*:)\s*([\p{L}\p{M}’' .,-]+?)(?=,?\s+born\s+|[.,]\s+(?:(?:my|i)\s+|\p{L}+\s*[:=])|;|$)"#
        ),
        (
            .birth,
            #"(?i)\b(?:born(?: on)?|date\s*of\s*birth|dob|birthdate|fecha de nacimiento)\s*[:=]?\s*(\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4})"#
        ),
        (.email, #"(?i)\b([\w.%+\-]+@[\w.\-]+\.[a-z]{2,})\b"#),
        (
            .phone,
            #"(?i)\b(?:phone(?:\s*number)?|mobile|tel[eé]fono|tel)\s*(?:is|[:=])?\s*(\+?[\d(][\d ().-]{5,22}\d)"#
        ),
        (
            .street,
            #"(?i)(?:^|\b)(?:live (?:at|on)|vivo en|moved to|previous address was|street(?: address)?\s*[:=]|address\s*[:=]|direcci[oó]n\s*:)\s*([^,;.\n]+?)(?=\s+last\b|[,;.\n]|$)"#
        ),
        (.city, #"(?i)\b(?:city|ciudad)\s*[:=]\s*([^,;.\n]+)"#),
        (.region, #"(?i)(?:\bstate\s*(?:and\s*)?zip(?: code)?\s*[:=]\s*|(?<=[\w.]),\s*)([a-z]{2}\s+\d{5}(?:-\d{4})?)\b"#),
        (
            .plate,
            #"(?i)\b(?:(?:license\s*)?plate|matr[ií]cula)\s*(?:is|[:=])\s*([a-z0-9 -]{2,16})(?=[,;.\n]|$)"#
        ),
    ]
    private static let rules = patterns.compactMap { key, pattern in
        (try? NSRegularExpression(pattern: pattern)).map { (key, $0) }
    }

    private static func isStateAndZIP(_ field: String) -> Bool {
        field.wholeMatch(of: #/[A-Za-z]{2}\s+\d{5}(?:-\d{4})?/#) != nil
    }

    private static let unit = #/(?i)\s*(?:(?:apt|apartment|suite|ste|unit)\.?\s+#?\s*|#\s*)\d+[a-z]?(?=\s*[,.;]|$)/#

    private static func addressClause(_ text: Substring) -> Substring {
        var start = text.startIndex
        for index in text.indices where ",.;".contains(text[index]) {
            if text[index] == ";" { return text[..<index] }
            let part = text[start..<index].trimmingCharacters(in: .whitespaces)
            if text[index] == "," {
                if isStateAndZIP(part) { return text[..<index] }
                start = text.index(after: index)
                continue
            }
            let rest = text[text.index(after: index)...]
            if rest.hasPrefix(",") || rest.prefixMatch(of: unit) != nil { continue }
            // "St. Charles" starts a name, but "Cedar St." can end a sentence.
            if part.wholeMatch(of: #/(?i)(?:\d+[a-z]?\s+)?(?:st|mt|ft)/#) != nil,
                rest.prefixMatch(of: #/\s+\p{L}/#) != nil
            {
                continue
            }
            if part.firstMatch(of: #/(?i)\b(?:apt|ste|bldg|fl|rm|no)$/#) != nil,
                rest.prefixMatch(of: #/\s*#?[\p{L}\d-]+(?=\s*[,.;]|$)/#) != nil
            {
                continue
            }
            return text[...index]
        }
        return text
    }

    private static func looksLikeCity(_ field: String) -> Bool {
        field.wholeMatch(of: #/\p{L}[\p{L} .’'-]*\p{L}/#) != nil
            && field.firstMatch(of: #/(?i)^(?:apt|apartment|suite|ste|unit|fl|building|bldg|room|rm|no)\b/#) == nil
            && field.wholeMatch(of: #/(?i)(?:ph|rear|loft|studio|wing|tower|bsmt|upper|lower)(?:\s+\p{L})?/#) == nil
            && field.firstMatch(of: #/(?i)\b(?:floor|penthouse|basement|(?:north|south|east|west) wing)\b/#) == nil
    }

    private static func splitAddress(_ address: String) -> (street: String, city: String?, uncertain: Bool) {
        let parts = address.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var fields = parts.filter { !$0.isEmpty }
        let hasGaps = fields.count != parts.count
        let hasRegion = fields.last.map(isStateAndZIP) == true
        // Without a ZIP, "City, State" or "City, Country" is only a review suggestion.
        if hasRegion || (fields.count >= 3 && fields.suffix(2).allSatisfy(looksLikeCity)) {
            fields.removeLast()
        }

        // Work back from the state and ZIP. A unit without a city must stay with the street.
        guard fields.count >= 2, let city = fields.last, looksLikeCity(city) else {
            return (fields.joined(separator: ", "), nil, true)
        }
        fields.removeLast()
        let knownUnit = fields.count == 2 && fields[1].wholeMatch(of: unit) != nil
        let reliable = hasRegion && !hasGaps && !address.contains(":") && (fields.count == 1 || knownUnit)
        return (fields.joined(separator: ", "), city, !reliable)
    }

    static func extract(_ text: String, source: String, uncertain: Bool = false, temporary: Bool = false)
        -> Facts
    {
        var facts = Facts()
        for (number, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            let sensitiveContext = needsContext(line)
            var addressRanges: [Range<String.Index>] = []
            func append(_ key: Attribute, _ value: String, _ excerpt: String, check: Bool = false) {
                let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return }
                let candidate = Evidence(
                    value: cleaned, source: "\(source) · line \(number+1)", excerpt: excerpt,
                    uncertain: uncertain || check || sensitiveContext, temporary: temporary,
                    contextual: sensitiveContext, recognized: uncertain)
                facts[key, default: []].append(candidate)
            }
            for (key, regex) in rules {
                for match in regex.matches(in: line, range: range) {
                    guard let capture = Range(match.range(at: 1), in: line),
                        let full = Range(match.range, in: line)
                    else { continue }
                    let value = String(line[capture])
                    // Match the whole label, not a suffix like "name" in "Company name".
                    // Keep contextual alternatives such as "Previous address" for review.
                    if let separator = line[full.lowerBound..<capture.lowerBound].firstIndex(where: { ":=".contains($0) }) {
                        let declared = Attribute(label: String(line[..<separator]))
                        if (key == .name || key == .street), declared != key,
                            declared != nil || !sensitiveContext
                        {
                            continue
                        }
                        if key == .postal && declared == .region { continue }
                    }
                    var check = sensitiveContext
                    // A comma-delimited region in another sentence may refer to a different address.
                    if key == .region, line[full].hasPrefix(","), !addressRanges.isEmpty,
                        !addressRanges.contains(where: { $0.contains(capture.lowerBound) })
                    {
                        check = true
                    }
                    if key == .plate && !value.contains(where: \.isNumber) { check = true }
                    if key == .birth {
                        let parts = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                        check =
                            check || parts.count != 3 || !(1...12).contains(parts[0])
                            || !(13...31).contains(parts[1]) || parts[2] < 1000
                    }
                    if key == .birth && !check {
                        let parts = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                        let date = DateComponents(
                            calendar: Calendar(identifier: .gregorian), year: parts[2], month: parts[0],
                            day: parts[1])
                        check = !date.isValidDate || parts[2] > Calendar.current.component(.year, from: Date())
                    }
                    if key == .name {
                        let lower = value.lowercased()
                        if ["i was", "i am", "i", "was", "he was", "she was"].contains(lower)
                            || lower.hasPrefix("i’m ") || lower.hasPrefix("i'm ")
                            || lower.hasPrefix("my name is ") || lower.hasPrefix("i am ")
                            || lower.hasPrefix("i was ")
                            || lower.hasPrefix("he was ") || lower.hasPrefix("she was ")
                        {
                            continue
                        }
                        if value.contains(".") || value.contains(",") || value.split(separator: " ").count > 5
                            || String(line[full]).lowercased().hasSuffix("born")
                        {
                            check = true
                        }
                    }
                    // Keep the street rule's stop before phrases such as "last July".
                    if key == .street, line[capture.upperBound...].first?.isWhitespace != true {
                        let clause = addressClause(line[capture.lowerBound...])
                        addressRanges.append(clause.startIndex..<clause.endIndex)
                        let address = String(clause)
                        // Preserve apartment details when a postal code precedes the locality.
                        if let match = address.firstMatch(of: #/^(.+),\s*(\d{4,6})\s+([\p{L}][\p{L} .’'-]*)$/#)
                        {
                            append(.street, String(match.1), address, check: true)
                            append(.postal, String(match.2), address, check: true)
                            append(
                                .city, String(match.3).trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                                address, check: true)
                            continue
                        }
                        if address.contains(",") {
                            let split = splitAddress(address)
                            append(.street, split.street, address, check: split.uncertain)
                            if let city = split.city { append(.city, city, address, check: split.uncertain) }
                        } else {
                            let street = clause.last == "." ? clause.dropLast() : clause
                            append(.street, String(street), String(line[full.lowerBound..<street.endIndex]))
                        }
                        continue
                    }
                    append(key, value, String(line[full]), check: check)
                }
            }
            if let colon = line.firstIndex(of: ":"), let key = Attribute(label: String(line[..<colon])),
                facts[key]?.last?.source != "\(source) · line \(number+1)"
            {
                append(key, String(line[line.index(after: colon)...]), line, check: true)
            }
            if facts[.phone]?.last?.source != "\(source) · line \(number+1)",
                line.range(of: #"^\+?[\d(][\d ().-]{7,20}\d$"#, options: .regularExpression) != nil
            {
                append(.phone, line, line, check: true)
            }
            if line.range(
                of: #"^\d+\s+.+\s(?:Road|Street|Lane|Ave|Avenue|Drive|Rd|St|Ln)\.?$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
            {
                append(.street, line, line, check: true)
            }
        }
        return facts
    }

    static func collect(_ profile: Profile, references: [ReferenceFile], session: [ReferenceFile], note: String)
        -> Facts
    {
        var facts = extract(profile.notes, source: "Profile notes")
        if facts[.name] == nil, profile.name.split(whereSeparator: \.isWhitespace).count >= 2 {
            facts[.name] = [
                Evidence(
                    value: profile.name, source: "Profile name", excerpt: profile.name, uncertain: true,
                    temporary: false)
            ]
        }
        func merge(_ extra: Facts) { facts.merge(extra, uniquingKeysWith: +) }
        for file in references + session {
            let temporary = session.contains { $0.id == file.id }
            for (index, page) in file.pages.enumerated() {
                merge(
                    extract(
                        page.text, source: "\(file.name) · page \(index+1)", uncertain: page.recognized,
                        temporary: temporary))
            }
        }
        merge(extract(note, source: "This form", temporary: true))
        // A two-part full name and a combined US state/ZIP can supply reviewable
        // components. Never infer the order of compound names or replace explicit values.
        func derive(_ target: Attribute, from source: Attribute, index: Int) {
            guard facts[target] == nil else { return }
            for fact in facts[source] ?? [] where fact.source != "Profile name" {
                let parts = fact.value.split(whereSeparator: \.isWhitespace)
                guard parts.count == 2 else { continue }
                if source == .name {
                    guard parts.allSatisfy({ $0.allSatisfy { $0.isLetter || "’'-".contains($0) } }) else {
                        continue
                    }
                } else {
                    guard
                        fact.value.range(of: #"^[A-Za-z]{2}\s+\d{5}(?:-\d{4})?$"#, options: .regularExpression)
                            != nil
                    else { continue }
                }
                facts[target, default: []].append(
                    Evidence(
                        value: String(parts[index]), source: fact.source,
                        excerpt: fact.excerpt, uncertain: true, temporary: fact.temporary,
                        contextual: fact.contextual, recognized: fact.recognized, derived: true))
            }
        }
        derive(.given, from: .name, index: 0)
        derive(.family, from: .name, index: 1)
        derive(.state, from: .region, index: 0)
        derive(.postal, from: .region, index: 1)
        if facts[.region] == nil, let states = facts[.state], let codes = facts[.postal],
            let state = states.first, let code = codes.first,
            states.allSatisfy({ $0.value.caseInsensitiveCompare(state.value) == .orderedSame }),
            codes.allSatisfy({ $0.value == code.value })
        {
            let parts = states + codes
            facts[.region] = [
                Evidence(
                    value: "\(state.value) \(code.value)", source: "\(state.source) + \(code.source)",
                    excerpt: "\(state.excerpt) · \(code.excerpt)", uncertain: true,
                    temporary: parts.contains(where: \.temporary),
                    contextual: parts.contains { $0.contextual == true },
                    recognized: parts.contains { $0.recognized == true }, derived: true)
            ]
        }
        return facts
    }
}
