import Foundation

/// Host text field semantic content type mapped from `UITextContentType` (K6.4).
public enum KeyboardTextContentType: String, Equatable, Sendable {
    case none
    case name
    case givenName
    case familyName
    case nickname
    case emailAddress
    case telephoneNumber
    case fullStreetAddress
    case streetAddressLine1
    case streetAddressLine2
    case addressCity
    case postalCode
    case countryName
    case addressState
    case organizationName
    case username
    case sensitive // passwords, oneTimeCode, creditCardNumber, etc. (never learn!)
}

/// Personal user info stored locally in the encrypted App Group container for homemade AutoFill (K6.4).
/// NEVER logged, NEVER transmitted over the network.
public struct UserProfileInfo: Codable, Equatable, Sendable {
    public var givenName: String
    public var familyName: String
    public var nickname: String
    public var emails: [String]
    public var phones: [String]
    public var streetLine1: String
    public var streetLine2: String
    public var postalCode: String
    public var city: String
    public var state: String
    public var country: String
    public var organization: String

    public init(
        givenName: String = "",
        familyName: String = "",
        nickname: String = "",
        emails: [String] = [],
        phones: [String] = [],
        streetLine1: String = "",
        streetLine2: String = "",
        postalCode: String = "",
        city: String = "",
        state: String = "",
        country: String = "",
        organization: String = ""
    ) {
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.emails = emails
        self.phones = phones
        self.streetLine1 = streetLine1
        self.streetLine2 = streetLine2
        self.postalCode = postalCode
        self.city = city
        self.state = state
        self.country = country
        self.organization = organization
    }

    public var fullName: String {
        [givenName, familyName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public var cleanEmails: [String] {
        Array(
            emails
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(3)
        )
    }

    public var cleanPhones: [String] {
        Array(
            phones
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(3)
        )
    }

    public var fullStreetAddress: String {
        let street = [streetLine1, streetLine2]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        let cityLine = [postalCode, city]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let regionCountry = [state, country]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        return [street, cityLine, regionCountry]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    public var isEmpty: Bool {
        fullName.isEmpty
            && nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && cleanEmails.isEmpty
            && cleanPhones.isEmpty
            && fullStreetAddress.isEmpty
            && organization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Computes homemade AutoFill suggestions for the QuickType bar based on `textContentType`,
/// typed prefix (>= 3 chars), user's saved profile, and `UILexicon` contact names (K6.4).
public enum UserProfileAutofillEngine {
    public static func suggestions(
        contentType: KeyboardTextContentType,
        typedPrefix: String?,
        profile: UserProfileInfo?,
        contactNames: [String] = []
    ) -> [KeyboardSuggestion] {
        let trimmedPrefix = (typedPrefix ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerPrefix = trimmedPrefix.lowercased()
        let replaceLen: Int? = trimmedPrefix.isEmpty ? 0 : trimmedPrefix.count

        // Never suggest autofill on sensitive system fields (passwords, OTP, credit cards)
        guard contentType != .sensitive else { return [] }

        // 1. Explicit textContentType match -> show immediately on focus (even when field is empty!)
        if contentType != .none {
            var values: [(text: String, icon: String)] = []
            if let profile {
                switch contentType {
                case .name:
                    let full = profile.fullName
                    if !full.isEmpty { values.append((full, "person.fill")) }
                case .givenName:
                    let g = profile.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !g.isEmpty { values.append((g, "person.fill")) }
                case .familyName:
                    let f = profile.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !f.isEmpty { values.append((f, "person.fill")) }
                case .nickname:
                    let n = profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty { values.append((n, "person.fill")) }
                case .emailAddress:
                    for email in profile.cleanEmails {
                        values.append((email, "envelope.fill"))
                    }
                case .username:
                    if let firstEmail = profile.cleanEmails.first {
                        values.append((firstEmail, "person.crop.circle.fill"))
                    }
                case .telephoneNumber:
                    for phone in profile.cleanPhones {
                        values.append((phone, "phone.fill"))
                    }
                case .fullStreetAddress:
                    let addr = profile.fullStreetAddress
                    if !addr.isEmpty { values.append((addr, "location.fill")) }
                case .streetAddressLine1:
                    let s1 = profile.streetLine1.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s1.isEmpty { values.append((s1, "location.fill")) }
                case .streetAddressLine2:
                    let s2 = profile.streetLine2.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s2.isEmpty { values.append((s2, "location.fill")) }
                case .addressCity:
                    let c = profile.city.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !c.isEmpty { values.append((c, "location.fill")) }
                case .postalCode:
                    let p = profile.postalCode.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !p.isEmpty { values.append((p, "location.fill")) }
                case .countryName:
                    let co = profile.country.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !co.isEmpty { values.append((co, "globe")) }
                case .addressState:
                    let st = profile.state.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !st.isEmpty { values.append((st, "location.fill")) }
                case .organizationName:
                    let org = profile.organization.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !org.isEmpty { values.append((org, "building.2.fill")) }
                case .none, .sensitive:
                    break
                }
            }

            // Supplement name fields with already-loaded UILexicon contact names matching the prefix
            let isNameField = (contentType == .name || contentType == .givenName || contentType == .familyName || contentType == .nickname)
            if isNameField && !lowerPrefix.isEmpty {
                for contact in contactNames {
                    let clean = contact.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard clean.lowercased().hasPrefix(lowerPrefix), clean.lowercased() != lowerPrefix else { continue }
                    if !values.contains(where: { $0.text.caseInsensitiveCompare(clean) == .orderedSame }) {
                        values.append((clean, "person.fill"))
                    }
                    if values.count >= 3 { break }
                }
            }

            // Filter by typed prefix if the user already started typing
            let filtered: [(text: String, icon: String)] = values.filter { item in
                if lowerPrefix.isEmpty { return true }
                let lowerItem = item.text.lowercased()
                return lowerItem.hasPrefix(lowerPrefix) && lowerItem != lowerPrefix
            }

            return filtered.prefix(3).map { item in
                KeyboardSuggestion(
                    displayTitle: item.text,
                    replacementText: item.text,
                    isKeepOriginal: false,
                    isAutoCorrection: false,
                    replaceCharacterCount: replaceLen,
                    sfSymbolName: item.icon,
                    isAutofill: true
                )
            }
        }

        // 2. No explicit textContentType -> exact prefix match (>= 3 chars) against user's email(s) or name
        guard let profile, lowerPrefix.count >= 3 else { return [] }
        var matches: [(text: String, icon: String)] = []

        for email in profile.cleanEmails {
            let lower = email.lowercased()
            if lower.hasPrefix(lowerPrefix) && lower != lowerPrefix {
                matches.append((email, "envelope.fill"))
            }
        }

        let nameCandidates = [profile.fullName, profile.givenName, profile.familyName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for name in nameCandidates {
            let lower = name.lowercased()
            if lower.hasPrefix(lowerPrefix) && lower != lowerPrefix {
                if !matches.contains(where: { $0.text.caseInsensitiveCompare(name) == .orderedSame }) {
                    matches.append((name, "person.fill"))
                }
            }
        }

        return matches.prefix(2).map { item in
            KeyboardSuggestion(
                displayTitle: item.text,
                replacementText: item.text,
                isKeepOriginal: false,
                isAutoCorrection: false,
                replaceCharacterCount: replaceLen,
                sfSymbolName: item.icon,
                isAutofill: true
            )
        }
    }
}
