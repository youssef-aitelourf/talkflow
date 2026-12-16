import AppKit
import SwiftUI
import TalkFlowCore

struct MacChangePasswordView: View {
    @Bindable var viewModel: MacDictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isBusy = false
    @State private var feedback: String?

    private var canSubmit: Bool {
        !currentPassword.isEmpty && newPassword.count >= 8 && newPassword == confirmPassword
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Changer le mot de passe")
                .font(.headline)
            SecureField("Mot de passe actuel", text: $currentPassword)
            SecureField("Nouveau mot de passe (8 caractères min.)", text: $newPassword)
            SecureField("Confirmer", text: $confirmPassword)
            if let feedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Mettre à jour") {
                    Task { await submit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isBusy || !canSubmit)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }

    private func submit() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await viewModel.changeServerPassword(current: currentPassword, new: newPassword)
            feedback = "Mot de passe mis à jour."
            try? await Task.sleep(for: .milliseconds(800))
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}

/// Admin-only: list, create, disable and reset TalkFlow accounts.
struct MacServerAccountsView: View {
    @Bindable var viewModel: MacDictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var users: [AdminUserSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var newEmail = ""
    @State private var newDisplayName = ""
    @State private var revealedPassword: String?
    @State private var revealedPasswordLabel: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Comptes TalkFlow")
                    .font(.headline)
                Spacer()
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            Form {
                if let revealedPassword, let revealedPasswordLabel {
                    Section("Mot de passe temporaire") {
                        Text(revealedPasswordLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(revealedPassword)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                        Button("Copier le mot de passe") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(revealedPassword, forType: .string)
                        }
                        Text("Ce mot de passe n'est affiché qu'une seule fois.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Nouveau compte") {
                    TextField("Email", text: $newEmail)
                    TextField("Nom affiché", text: $newDisplayName)
                    Button("Créer le compte") {
                        Task { await createUser() }
                    }
                    .disabled(
                        isLoading
                            || newEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }

                Section("Comptes") {
                    if isLoading && users.isEmpty {
                        ProgressView().controlSize(.small)
                    } else if users.isEmpty {
                        Text("Aucun compte pour l'instant.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(users) { user in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(user.displayName).font(.headline)
                                    if user.isAdmin {
                                        Text("Admin")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.15), in: Capsule())
                                    }
                                    if user.disabled {
                                        Text("Désactivé")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Text("\(user.email) · \(user.totalDictations) dictée(s)")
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
                                .controlSize(.small)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 560)
        .task { await loadUsers() }
    }

    private func loadUsers() async {
        isLoading = true
        defer { isLoading = false }
        do {
            users = try await viewModel.listAdminUsers()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createUser() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let created = try await viewModel.createAdminUser(email: newEmail, displayName: newDisplayName)
            newEmail = ""
            newDisplayName = ""
            revealedPassword = created.temporaryPassword
            revealedPasswordLabel = "Compte \(created.user.email)"
            users = try await viewModel.listAdminUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleDisabled(_ user: AdminUserSummary) async {
        isLoading = true
        defer { isLoading = false }
        do {
            _ = try await viewModel.patchAdminUser(id: user.id, disabled: !user.disabled)
            users = try await viewModel.listAdminUsers()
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
            users = try await viewModel.listAdminUsers()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
