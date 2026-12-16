import SwiftUI
import TalkFlowCore

struct ServerAccountsView: View {
    @Bindable var viewModel: DictationViewModel

    @State private var users: [AdminUserSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var newEmail = ""
    @State private var newDisplayName = ""
    @State private var revealedPassword: String?
    @State private var revealedPasswordLabel: String?

    var body: some View {
        List {
            if let revealedPassword, let revealedPasswordLabel {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(revealedPasswordLabel)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(revealedPassword)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = revealedPassword
                        } label: {
                            Label("Copier le mot de passe", systemImage: "doc.on.doc")
                        }
                    }
                } header: {
                    Text("Mot de passe temporaire")
                } footer: {
                    Text("Ce mot de passe n'est affiché qu'une seule fois. Copie-le avant de quitter cet écran.")
                }
            }

            Section {
                TextField("Email", text: $newEmail)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                TextField("Nom affiché", text: $newDisplayName)
                Button("Créer le compte") {
                    Task { await createUser() }
                }
                .disabled(
                    isLoading
                        || newEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } header: {
                Text("Nouveau compte")
            }

            Section {
                if isLoading && users.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Chargement…")
                    }
                } else if users.isEmpty {
                    Text("Aucun compte pour l'instant.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(users) { user in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(user.displayName)
                                    .font(.headline)
                                if user.isAdmin {
                                    Text("Admin")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.blue.opacity(0.15), in: Capsule())
                                }
                                Spacer()
                                if user.disabled {
                                    Text("Désactivé")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text(user.email)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text("\(user.totalDictations) dictée(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button(user.disabled ? "Réactiver" : "Désactiver") {
                                    Task { await toggleDisabled(user) }
                                }
                                .disabled(isLoading || user.isAdmin)

                                Button("Réinitialiser le mot de passe") {
                                    Task { await resetPassword(user) }
                                }
                                .disabled(isLoading)
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                Text("Comptes")
            }
        }
        .navigationTitle("Comptes")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadUsers()
        }
        .task {
            await loadUsers()
        }
        .alert("Erreur", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadUsers() async {
        isLoading = true
        defer { isLoading = false }
        do {
            users = try await viewModel.listAdminUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createUser() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let created = try await viewModel.createAdminUser(
                email: newEmail,
                displayName: newDisplayName
            )
            newEmail = ""
            newDisplayName = ""
            revealedPassword = created.temporaryPassword
            revealedPasswordLabel = "Compte \(created.user.email)"
            await loadUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleDisabled(_ user: AdminUserSummary) async {
        isLoading = true
        defer { isLoading = false }
        do {
            _ = try await viewModel.patchAdminUser(id: user.id, disabled: !user.disabled)
            await loadUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetPassword(_ user: AdminUserSummary) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await viewModel.patchAdminUser(id: user.id, resetPassword: true)
            if let password = response.temporaryPassword {
                revealedPassword = password
                revealedPasswordLabel = "Nouveau mot de passe pour \(user.email)"
            }
            await loadUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ServerChangePasswordView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isBusy = false
    @State private var feedback: String?

    var body: some View {
        Form {
            Section {
                SecureField("Mot de passe actuel", text: $currentPassword)
                SecureField("Nouveau mot de passe", text: $newPassword)
                SecureField("Confirmer", text: $confirmPassword)
                Button("Mettre à jour") {
                    Task { await submit() }
                }
                .disabled(isBusy || !canSubmit)
            }
            if let feedback {
                Section {
                    Text(feedback)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Mot de passe")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var canSubmit: Bool {
        !currentPassword.isEmpty
            && newPassword.count >= 8
            && newPassword == confirmPassword
    }

    private func submit() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await viewModel.changeServerPassword(current: currentPassword, new: newPassword)
            feedback = "Mot de passe mis à jour."
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            try? await Task.sleep(for: .milliseconds(800))
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}