import Observation
import SwiftUI
import WhisprCore

@MainActor
@Observable
final class KeyboardState {
    var selectedStyle: DictationStyle = .natural
    var hasFullAccess: Bool = false
    var needsInputModeSwitchKey: Bool = true
    var availableText: String?
    var availableSourceLabel: String?
    var statusMessage: String?

    private var statusTask: Task<Void, Never>?

    func flashStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}

struct KeyboardView: View {
    let state: KeyboardState
    let onDictate: () -> Void
    let onInsertText: (String) -> Void
    let onSelectStyle: (DictationStyle) -> Void
    let onNextKeyboard: () -> Void
    let onSpace: () -> Void
    let onBackspace: () -> Void
    let onDeleteWord: () -> Void
    let onReturn: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            topStyleBar

            if !state.hasFullAccess {
                fullAccessWarning
            } else if let text = state.availableText, !text.isEmpty {
                readyToInsertCard(text: text)
            } else {
                Spacer(minLength: 4)
            }

            dictatePrimaryButton

            bottomActionRow
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topStyleBar: some View {
        HStack(spacing: 6) {
            ForEach(DictationStyle.allCases) { style in
                let isSelected = state.selectedStyle == style
                Button {
                    onSelectStyle(style)
                } label: {
                    Text(style.displayName)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Color.accentColor : Color(.secondarySystemBackground),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? .white : .primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var fullAccessWarning: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.fill")
                .foregroundStyle(.orange)
            Text("Active « Autoriser l'accès complet » dans Réglages > Clavier > WhisprFlow.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func readyToInsertCard(text: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.statusMessage ?? state.availableSourceLabel ?? "Prêt à insérer")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.statusMessage != nil ? .green : .secondary)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Button {
                onInsertText(text)
            } label: {
                Label("Insérer", systemImage: "text.insert")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.green, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var dictatePrimaryButton: some View {
        Button {
            onDictate()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "mic.fill")
                    .font(.title3.weight(.semibold))
                Text("Dicter (\(state.selectedStyle.displayName))")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.36, green: 0.35, blue: 0.92), Color(red: 0.24, green: 0.20, blue: 0.75)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 16)
            )
        }
        .buttonStyle(.plain)
    }

    private var bottomActionRow: some View {
        HStack(spacing: 8) {
            if state.needsInputModeSwitchKey {
                keyButton(systemImage: "globe", width: 44, action: onNextKeyboard)
            }

            Button(action: onSpace) {
                Text("Espace")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)

            Button {
                onDeleteWord()
            } label: {
                Text("Mot")
                    .font(.caption.weight(.semibold))
                    .frame(width: 44, height: 40)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Supprimer le dernier mot")

            keyButton(systemImage: "delete.left", width: 48, action: onBackspace)
            keyButton(systemImage: "return", width: 52, isPrimary: true, action: onReturn)
        }
    }

    private func keyButton(
        systemImage: String,
        width: CGFloat,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: width, height: 40)
                .background(
                    isPrimary ? Color.accentColor : Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .foregroundStyle(isPrimary ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
