import SwiftUI
import TalkFlowCore

/// Local "Mes infos" editor for homemade keyboard AutoFill (K6.4).
/// With an App Group, data is stored AES-GCM encrypted inside the shared container (readable by the keyboard),
/// never logged, and never sent over the network. Without App Group (SideStore builds) nothing can be shared
/// with the keyboard, and the profile is only kept in memory while the app is running.
struct MyInfoSettingsView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var didSave = false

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
            storageStatusSection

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
                Text("Ces informations ne sont jamais envoyées sur le réseau.")
            }
        }
        .navigationTitle("Mes infos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadFromViewModel)
        .onDisappear {
            if !didSave {
                persistToViewModel()
            }
        }
        .sensoryFeedback(.success, trigger: didSave) { _, newValue in newValue }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    persistToViewModel()
                    didSave = true
                    // Short visual confirmation, then back to the settings list.
                    Task {
                        try? await Task.sleep(for: .milliseconds(700))
                        dismiss()
                    }
                } label: {
                    if didSave {
                        Label("Enregistré", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("Enregistrer")
                    }
                }
                .disabled(didSave)
            }
        }
    }

    /// Where the profile lives and what the keyboard can do with it.
    private var storageStatusSection: some View {
        Section {
            if viewModel.isAppGroupActive {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Partagé avec le clavier")
                            .font(.subheadline.weight(.semibold))
                        Text("Stocké chiffré (AES-GCM) dans l'App Group, hors sauvegarde iCloud. Le clavier TalkFlow peut proposer ces infos en saisie automatique.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                }
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("App Group indisponible (SideStore)")
                            .font(.subheadline.weight(.semibold))
                        Text("Sans App Group, ces infos restent uniquement dans l'app, en mémoire : elles sont perdues à la fermeture de l'app et le clavier TalkFlow ne peut pas les lire. L'AutoFill du clavier est donc désactivé sur cette installation.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Stockage")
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
