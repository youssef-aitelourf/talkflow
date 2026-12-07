import AVFoundation
import SwiftUI
import TalkFlowCore

struct OnboardingView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var steps: [OnboardingStep] = []
    @State private var currentIndex: Int = 0
    @State private var authMode: Int = 0
    @State private var emailDraft: String = ""
    @State private var passwordDraft: String = ""
    @State private var displayNameDraft: String = ""
    @State private var inviteCodeDraft: String = ""
    @State private var keyFeedback: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                statusPillsRow

                if let step = currentStep {
                    ScrollView {
                        stepContent(for: step)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }

                    footerControls(for: step)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                } else {
                    allReadyView
                        .padding(24)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Configuration TalkFlow")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Passer tout") {
                        viewModel.completeOrSkipOnboarding()
                        dismiss()
                    }
                    .font(.subheadline)
                }
            }
            .onAppear {
                viewModel.refreshSetupStatus()
                let missing = viewModel.setupStatus.missingSteps
                steps = missing.isEmpty ? OnboardingStep.allCases : missing
                currentIndex = 0
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    viewModel.refreshSetupStatus()
                }
            }
        }
        .interactiveDismissDisabled(false)
    }

    private var currentStep: OnboardingStep? {
        guard steps.indices.contains(currentIndex) else { return nil }
        return steps[currentIndex]
    }

    private var statusPillsRow: some View {
        HStack(spacing: 8) {
            statusPill(
                label: "Micro",
                done: viewModel.setupStatus.isMicrophoneGranted,
                active: currentStep == .microphone
            )
            statusPill(
                label: "Compte",
                done: viewModel.setupStatus.hasAPIKey,
                active: currentStep == .apiKey
            )
            statusPill(
                label: "Clavier",
                done: viewModel.setupStatus.isKeyboardEnabled,
                active: currentStep == .keyboard
            )
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func statusPill(label: String, done: Bool, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(done ? .green : (active ? Color.accentColor : .secondary))
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(done ? .primary : (active ? Color.accentColor : .secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            active ? Color.accentColor.opacity(0.12) : Color(.secondarySystemGroupedBackground),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .stroke(active ? Color.accentColor.opacity(0.4) : .clear, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func stepContent(for step: OnboardingStep) -> some View {
        switch step {
        case .microphone:
            microphoneStepView
        case .apiKey:
            apiKeyStepView
        case .keyboard:
            keyboardStepView
        case .actionButton:
            actionButtonStepView
        }
    }

    private var microphoneStepView: some View {
        VStack(spacing: 18) {
            stepHero(
                icon: "mic.fill",
                color: .accentColor,
                title: "Autoriser le microphone",
                subtitle: "TalkFlow enregistre ta voix localement en WAV uniquement quand tu appuies sur Dicter, puis supprime le fichier juste après transcription."
            )

            if viewModel.setupStatus.isMicrophoneGranted {
                doneBadge("Accès au microphone activé")
            } else if viewModel.setupStatus.microphonePermission == .denied {
                VStack(spacing: 12) {
                    Text("L'accès au micro a été refusé précédemment. Active-le dans les Réglages iOS puis reviens ici.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        viewModel.openSystemSettings()
                    } label: {
                        Label("Ouvrir Réglages → Micro", systemImage: "gear")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button {
                    Task {
                        _ = await viewModel.requestMicrophoneForOnboarding()
                        if viewModel.setupStatus.isMicrophoneGranted {
                            advanceStep()
                        }
                    }
                } label: {
                    Label("Autoriser le microphone", systemImage: "mic.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var apiKeyStepView: some View {
        VStack(spacing: 16) {
            stepHero(
                icon: "person.crop.circle.badge.checkmark",
                color: .orange,
                title: "Connecte ton compte TalkFlow",
                subtitle: "Synchronise ton historique, ton dictionnaire et tes snippets entre ton iPhone et ton Mac."
            )

            if let user = viewModel.currentUser, viewModel.setupStatus.hasAPIKey {
                doneBadge("Connecté en tant que \(user.email)")
            } else {
                Picker("Mode", selection: $authMode) {
                    Text("Connexion").tag(0)
                    Text("Créer un compte").tag(1)
                }
                .pickerStyle(.segmented)

                VStack(spacing: 10) {
                    if authMode == 1 {
                        TextField("Prénom / Nom", text: $displayNameDraft)
                            .textContentType(.name)
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }

                    TextField("Email", text: $emailDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                    SecureField("Mot de passe (8 car. min.)", text: $passwordDraft)
                        .textContentType(authMode == 1 ? .newPassword : .password)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                    if authMode == 1 {
                        TextField("Code d'invitation (ex. TF-XXXX-XXXX)", text: $inviteCodeDraft)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }

                    Button {
                        submitAccount()
                    } label: {
                        HStack(spacing: 8) {
                            if viewModel.isAuthenticating {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(authMode == 0 ? "Se connecter" : "Créer mon compte")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        viewModel.isAuthenticating
                            || emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || passwordDraft.count < 8
                            || (authMode == 1 && inviteCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )

                    if let keyFeedback {
                        Text(keyFeedback)
                            .font(.footnote)
                            .foregroundStyle(viewModel.isSignedIn ? .green : .red)
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
    }

    private var keyboardStepView: some View {
        VStack(spacing: 16) {
            stepHero(
                icon: "keyboard.fill",
                color: .indigo,
                title: "Activer le clavier TalkFlow",
                subtitle: "Dicte directement depuis Messages, WhatsApp, Mail ou n'importe quelle app sans copier-coller manuel."
            )

            if viewModel.setupStatus.isKeyboardEnabled {
                doneBadge("Clavier TalkFlow détecté ! Pense à vérifier que « Autoriser l'accès complet » est bien activé.")
            }

            VStack(alignment: .leading, spacing: 10) {
                instructionRow(number: "1", text: "Ouvre Réglages iOS → Général → Clavier → Claviers.")
                instructionRow(number: "2", text: "Appuie sur « Ajouter un clavier… » → sélectionne TalkFlow.")
                instructionRow(number: "3", text: "Appuie sur TalkFlow dans la liste et active « Autoriser l'accès complet » (indispensable pour le bouton Dicter et l'insertion).")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            Button {
                viewModel.openSystemSettings()
            } label: {
                Label("Ouvrir les Réglages iOS", systemImage: "arrow.up.forward.app")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var actionButtonStepView: some View {
        VStack(spacing: 16) {
            stepHero(
                icon: "button.horizontal.top.press.fill",
                color: .purple,
                title: "Bonus : Bouton Action",
                subtitle: "Sur iPhone 17 Pro, lance une dictée TalkFlow d'une seule pression physique depuis n'importe quel écran (optionnel)."
            )

            VStack(alignment: .leading, spacing: 10) {
                instructionRow(number: "1", text: "Ouvre Réglages iOS → Bouton Action.")
                instructionRow(number: "2", text: "Glisse jusqu'à Raccourci → Choisir un raccourci.")
                instructionRow(number: "3", text: "Sélectionne « Dicter avec TalkFlow ».")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            Button {
                viewModel.openSystemSettings()
            } label: {
                Label("Ouvrir les Réglages iOS", systemImage: "gear")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
        }
    }

    private var allReadyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
            Text("TalkFlow est prêt !")
                .font(.title2.bold())
            Text("Microphone, compte TalkFlow et clavier sont configurés.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Commencer à dicter") {
                viewModel.completeOrSkipOnboarding()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func footerControls(for step: OnboardingStep) -> some View {
        HStack(spacing: 12) {
            Button("Passer") {
                advanceStep()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)

            Spacer()

            let isLast = currentIndex >= steps.count - 1
            Button {
                if isLast {
                    viewModel.completeOrSkipOnboarding()
                    dismiss()
                } else {
                    advanceStep()
                }
            } label: {
                Text(isLast ? "Terminer" : "Continuer")
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func stepHero(icon: String, color: Color, title: String, subtitle: String) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.15))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(color)
            }

            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.bottom, 4)
    }

    private func doneBadge(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.footnote.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func instructionRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }

    private func advanceStep() {
        if currentIndex + 1 < steps.count {
            withAnimation(.snappy) {
                currentIndex += 1
            }
        } else {
            viewModel.completeOrSkipOnboarding()
            dismiss()
        }
    }

    private func submitAccount() {
        keyFeedback = nil
        Task {
            let ok: Bool
            if authMode == 0 {
                ok = await viewModel.login(email: emailDraft, password: passwordDraft)
            } else {
                ok = await viewModel.register(
                    email: emailDraft,
                    password: passwordDraft,
                    displayName: displayNameDraft,
                    inviteCode: inviteCodeDraft
                )
            }
            if ok {
                passwordDraft = ""
                inviteCodeDraft = ""
                keyFeedback = "Connexion réussie !"
                try? await Task.sleep(for: .milliseconds(650))
                advanceStep()
            } else {
                keyFeedback = viewModel.authErrorMessage ?? "Erreur de connexion"
            }
        }
    }
}
