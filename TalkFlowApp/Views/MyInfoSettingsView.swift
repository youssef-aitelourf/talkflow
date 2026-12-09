import SwiftUI
import TalkFlowCore

/// Local "Mes infos" editor for homemade keyboard AutoFill (K6.4).
/// Data is stored AES-GCM encrypted inside the App Group container, never logged, and never sent over the network.
struct MyInfoSettingsView: View {
    @Bindable var viewModel: DictationViewModel

    @State private var givenName: String = ""
    @State private var familyName: String = ""
    @State private var nickname: String = ""
    @State private var email1: String = ""
    @State private var email2: String = ""
    @State private var phone1: String = ""
    @State private var phone2: String = ""
    @State private var streetLine1: String = ""
    @State private var streetLine2: String = ""
    @State private var postalCode: String = ""
    @State private var city: String = ""
    @State private var stateRegion: String = ""
    @State private var country: String = ""
    @State private var organization: String = ""

    var body: some View {
        Form {
            Section {
                TextField("Prénom", text: $givenName)
                    .textContentType(.givenName)
                TextField("Nom", text: $familyName)
                    .textContentType(.familyName)
                TextField("Surnom (optionnel)", text: $nickname)
                    .textContentType(.nickname)
                TextField("Entreprise", text: $organization)
                    .textContentType(.organizationName)
            } header: {
                Text("Identité")
            }

            Section {
                TextField("Email principal", text: $email1)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Email secondaire (optionnel)", text: $email2)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Emails")
            }

            Section {
                TextField("Téléphone principal", text: $phone1)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                TextField("Téléphone secondaire (optionnel)", text: $phone2)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
            } header: {
                Text("Téléphones")
            }

            Section {
                TextField("Rue et numéro", text: $streetLine1)
                    .textContentType(.streetAddressLine1)
                TextField("Complément (bâtiment, étage…)", text: $streetLine2)
                    .textContentType(.streetAddressLine2)
                TextField("Code postal", text: $postalCode)
                    .textContentType(.postalCode)
                TextField("Ville", text: $city)
                    .textContentType(.addressCity)
                TextField("Région / État (optionnel)", text: $stateRegion)
                    .textContentType(.addressState)
                TextField("Pays", text: $country)
                    .textContentType(.countryName)
            } header: {
                Text("Adresse postale")
            } footer: {
                Text("Ces informations restent strictement sur ton appareil (chiffrées AES-GCM dans l'App Group) et ne sont jamais envoyées sur le réseau.")
            }
        }
        .navigationTitle("Mes infos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadFromViewModel)
        .onDisappear(perform: persistToViewModel)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    persistToViewModel()
                }
            }
        }
    }

    private func loadFromViewModel() {
        let p = viewModel.userProfile
        givenName = p.givenName
        familyName = p.familyName
        nickname = p.nickname
        email1 = p.emails.indices.contains(0) ? p.emails[0] : ""
        email2 = p.emails.indices.contains(1) ? p.emails[1] : ""
        phone1 = p.phones.indices.contains(0) ? p.phones[0] : ""
        phone2 = p.phones.indices.contains(1) ? p.phones[1] : ""
        streetLine1 = p.streetLine1
        streetLine2 = p.streetLine2
        postalCode = p.postalCode
        city = p.city
        stateRegion = p.state
        country = p.country
        organization = p.organization
    }

    private func persistToViewModel() {
        let emails = [email1, email2]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let phones = [phone1, phone2]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let updated = UserProfileInfo(
            givenName: givenName.trimmingCharacters(in: .whitespacesAndNewlines),
            familyName: familyName.trimmingCharacters(in: .whitespacesAndNewlines),
            nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines),
            emails: emails,
            phones: phones,
            streetLine1: streetLine1.trimmingCharacters(in: .whitespacesAndNewlines),
            streetLine2: streetLine2.trimmingCharacters(in: .whitespacesAndNewlines),
            postalCode: postalCode.trimmingCharacters(in: .whitespacesAndNewlines),
            city: city.trimmingCharacters(in: .whitespacesAndNewlines),
            state: stateRegion.trimmingCharacters(in: .whitespacesAndNewlines),
            country: country.trimmingCharacters(in: .whitespacesAndNewlines),
            organization: organization.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        viewModel.saveUserProfile(updated)
    }
}
