import Foundation
import Contacts

/// Resolves phone numbers and email addresses to contact display names.
///
/// Strategy: enumerate the entire Contacts store once and build two hash
/// maps — one keyed by the last 10 digits of each phone number (the stable
/// part that survives formatting differences like `+1`, dashes, parens,
/// country codes) and one keyed by lowercase email address. Lookups are
/// then O(1) and immune to the format-match quirks of
/// `CNContact.predicateForContacts(matching:)`, which misses many matches
/// in practice.
final class ContactResolver {
    private let store = CNContactStore()
    private var phoneMap: [String: String] = [:]
    private var emailMap: [String: String] = [:]
    private(set) var isAuthorized = false
    private(set) var isIndexed = false

    private let keys: [CNKeyDescriptor] = [
        CNContactGivenNameKey,
        CNContactFamilyNameKey,
        CNContactOrganizationNameKey,
        CNContactNicknameKey,
        CNContactPhoneNumbersKey,
        CNContactEmailAddressesKey
    ] as [CNKeyDescriptor]

    /// Requests Contacts access and builds the lookup index.
    /// Completion fires on the main queue once both steps finish.
    func requestAccess(completion: @escaping (Bool) -> Void) {
        if let demo = DemoMode.current {
            useDemoNames(demo.names)
            DispatchQueue.main.async { completion(true) }
            return
        }
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            isAuthorized = true
            buildIndexAsync { completion(true) }
        case .notDetermined:
            store.requestAccess(for: .contacts) { [weak self] granted, _ in
                guard let self else {
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                self.isAuthorized = granted
                if granted {
                    self.buildIndexAsync { completion(true) }
                } else {
                    DispatchQueue.main.async { completion(false) }
                }
            }
        default:
            isAuthorized = false
            DispatchQueue.main.async { completion(false) }
        }
    }

    /// Screenshot mode: index invented names instead of the Contacts store.
    func useDemoNames(_ names: [String: String]) {
        var phones: [String: String] = [:]
        var emails: [String: String] = [:]
        for (handle, name) in names {
            if handle.contains("@") {
                emails[handle.lowercased()] = name
            } else {
                phones[Self.normalizePhone(handle)] = name
            }
        }
        phoneMap = phones
        emailMap = emails
        isAuthorized = true
        isIndexed = true
    }

    private func buildIndexAsync(_ done: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.buildIndex()
            DispatchQueue.main.async { done() }
        }
    }

    private func buildIndex() {
        var phones: [String: String] = [:]
        var emails: [String: String] = [:]

        let request = CNContactFetchRequest(keysToFetch: keys)
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                let name = Self.formatName(contact)
                guard !name.isEmpty else { return }
                for phone in contact.phoneNumbers {
                    let norm = Self.normalizePhone(phone.value.stringValue)
                    if !norm.isEmpty, phones[norm] == nil {
                        phones[norm] = name
                    }
                }
                for email in contact.emailAddresses {
                    let addr = (email.value as String).lowercased()
                    if !addr.isEmpty, emails[addr] == nil {
                        emails[addr] = name
                    }
                }
            }
        } catch {
            // Permissions can be revoked mid-enumeration. Leave maps empty.
        }

        self.phoneMap = phones
        self.emailMap = emails
        self.isIndexed = true
    }

    /// Number of unique contact names imported into the index. Useful for
    /// showing onboarding confirmation ("matched N contacts").
    var uniqueContactCount: Int {
        Set(phoneMap.values).union(emailMap.values).count
    }

    func displayName(for handle: String) -> String? {
        if handle.contains("@") {
            return emailMap[handle.lowercased()]
        }
        let norm = Self.normalizePhone(handle)
        guard !norm.isEmpty else { return nil }
        return phoneMap[norm]
    }

    /// Reduces a phone number string to its comparable digit suffix.
    /// Keeps the last 10 digits when long enough (handles `+1` country-code
    /// prefix differences); otherwise uses whatever digits are available.
    static func normalizePhone(_ raw: String) -> String {
        let digits = raw.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }
        let str = String(String.UnicodeScalarView(digits))
        if str.count >= 10 {
            return String(str.suffix(10))
        }
        return str
    }

    private static func formatName(_ contact: CNContact) -> String {
        let full = [contact.givenName, contact.familyName]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !full.isEmpty { return full }
        if !contact.nickname.isEmpty { return contact.nickname }
        return contact.organizationName
    }
}
