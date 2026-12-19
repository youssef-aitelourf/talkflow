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
    @State private var pendingDisableToggle: AdminUserSummary?
    @State private var pendingPasswordReset: AdminUserSummary?
    @FocusState private var focusedNewAccountField: NewAccountField?

    private enum NewAccountField: Hashable {
        case email
        case displayName
    }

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
                            // Local only (no Universal Clipboard) and wiped after 60 s.
                            UIPasteboard.general.setItems(
                                [[UIPasteboard.typeAutomatic: revealedPassword]],
                                options: [
                                    .localOnly: true,
                                    .expirationDate: Date().addingTimeInterval(60),
                                ]
                            )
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
                    .submitLabel(.next)
                    .focused($focusedNewAccountField, equals: .email)
                    .onSubmit { focusedNewAccountField = .displayName }
                TextField("Nom affiché", text: $newDisplayName)
                    .submitLabel(.done)
                    .focused($focusedNewAccountField, equals: .displayName)
                    .onSubmit { focusedNewAccountField = nil }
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
                                    pendingDisableToggle = user
                                }
                                .disabled(isLoading || user.isAdmin)

                                Button("Réinitialiser le mot de passe") {
                                    pendingPasswordReset = user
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
        .confirmationDialog(
            pendingDisableToggle.map { $0.disabled ? "Réactiver \($0.email) ?" : "Désactiver \($0.email) ?" } ?? "",
            isPresented: Binding(
                get: { pendingDisableToggle != nil },
                set: { if !$0 { pendingDisableToggle = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDisableToggle
        ) { user in
            Button(user.disabled ? "Réactiver" : "Désactiver", role: user.disabled ? nil : .destructive) {
                Task { await toggleDisabled(user) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { user in
            Text(user.disabled ? "Le compte pourra de nouveau se connecter." : "Ses sessions seront coupées et il ne pourra plus se connecter.")
        }
        .confirmationDialog(
            pendingPasswordReset.map { "Réinitialiser le mot de passe de \($0.email) ?" } ?? "",
            isPresented: Binding(
                get: { pendingPasswordReset != nil },
                set: { if !$0 { pendingPasswordReset = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingPasswordReset
        ) { user in
            Button("Réinitialiser", role: .destructive) {
                Task { await resetPassword(user) }
            }
            Button("Annuler", role: .cancel) {}
        } message: { _ in
            Text("L'ancien mot de passe ne fonctionnera plus. Un mot de passe temporaire sera affiché une seule fois.")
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
    @FocusState private var focusedField: PasswordField?

    private enum PasswordField: Hashable {
        case current
        case new
        case confirm
    }

    var body: some View {
        Form {
            Section {
                SecureField("Mot de passe actuel", text: $currentPassword)
                    .textContentType(.password)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .current)
                    .onSubmit { focusedField = .new }
                SecureField("Nouveau mot de passe", text: $newPassword)
                    .textContentType(.newPassword)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .new)
                    .onSubmit { focusedField = .confirm }
                SecureField("Confirmer", text: $confirmPassword)
                    .textContentType(.newPassword)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .confirm)
                    .onSubmit {
                        if canSubmit && !isBusy { Task { await submit() } }
                    }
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
        .sensoryFeedback(.success, trigger: feedback) { _, newValue in
            newValue == "Mot de passe mis à jour."
        }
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