import Contacts
import Foundation

enum MuseContacts {
    /// iOS shows its question only while Skydive is on the screen.
    static func askOnce() async {
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else { return }
        _ = try? await CNContactStore().requestAccess(for: .contacts)
    }

    static func people() async throws -> [MusePerson] {
        guard [.authorized, .limited].contains(CNContactStore.authorizationStatus(for: .contacts)) else {
            throw MuseFailure("Skydive may not look up contacts. Nothing was sent. Tell the user they can allow it in iPhone Settings, Apps, Skydive, Contacts. Until then, use phone.run with the Messages app.")
        }
        return try await Task.detached(priority: .userInitiated) {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                        CNContactOrganizationNameKey, CNContactPhoneNumbersKey] as [any CNKeyDescriptor]
            var people = [MusePerson]()
            do {
                try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
                    let numbers = contact.phoneNumbers.compactMap { item in
                        MuseDraft.dialable(item.value.stringValue).map {
                            MusePerson.Number(label: item.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "", value: $0)
                        }
                    }
                    guard !numbers.isEmpty else { return }
                    people.append(MusePerson(given: contact.givenName, family: contact.familyName, nickname: contact.nickname,
                                             company: contact.organizationName, numbers: numbers))
                }
            } catch { throw MuseFailure("The contacts could not be read. Nothing was sent.") }
            return people
        }.value
    }
}
