import AVFoundation
import Foundation
import Observation
import TalkFlowCore
import UIKit

enum OnboardingStep: String, CaseIterable, Identifiable {
    case microphone
    case apiKey
    case keyboard
    /// Conditional: only shown without App Group once logged in and while the keyboard is not paired.
    case keyboardPairing
    case actionButton

    /// Steps that are part of the standard flow (the pairing step is inserted dynamically).
    static let standardSteps: [OnboardingStep] = [.microphone, .apiKey, .keyboard, .actionButton]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone:
            return "Microphone"
        case .apiKey:
            return "Compte TalkFlow"
        case .keyboard:
            return "Clavier iOS"
        case .keyboardPairing:
            return "Appairage du clavier"
        case .actionButton:
            return "Bouton Action"
        }
    }

    var shortLabel: String {
        switch self {
        case .microphone:
            return "Micro"
        case .apiKey:
            return "Compte"
        case .keyboard:
            return "Clavier"
        case .keyboardPairing:
            return "Appairage"
        case .actionButton:
            return "Action"
        }
    }

    var systemImage: String {
        switch self {
        case .microphone:
            return "mic.fill"
        case .apiKey:
            return "key.fill"
        case .keyboard:
            return "keyboard.fill"
        case .keyboardPairing:
            return "link"
        case .actionButton:
            return "button.horizontal.top.press.fill"
        }
    }
}

struct SetupStatus: Equatable {
    var microphonePermission: AVAudioApplication.recordPermission = .undetermined
    var hasAPIKey: Bool = false
    var isKeyboardEnabled: Bool = false
    /// `TalkFlow` letter keyboard enabled in iOS Settings.
    var isMainKeyboardEnabled: Bool = false
    /// `TalkFlow Voix` record-only keyboard enabled in iOS Settings.
    var isVoiceKeyboardEnabled: Bool = false

    var isMicrophoneGranted: Bool {
        microphonePermission == .granted
    }

    var isCoreSetupComplete: Bool {
        isMicrophoneGranted && hasAPIKey && isKeyboardEnabled
    }

    var missingSteps: [OnboardingStep] {
        var steps: [OnboardingStep] = []
        if !isMicrophoneGranted {
            steps.append(.microphone)
        }
        if !hasAPIKey {
            steps.append(.apiKey)
        }
        if !isKeyboardEnabled {
            steps.append(.keyboard)
        }
        if !steps.isEmpty {
            steps.append(.actionButton)
        }
        return steps
    }

    struct EnabledKeyboards: Equatable {
        var main: Bool = false
        var voice: Bool = false
    }

    static func detectEnabledKeyboards(
        defaults: UserDefaults = .standard
    ) -> EnabledKeyboards {
        guard let keyboards = defaults.object(forKey: "AppleKeyboards") as? [String],
              !keyboards.isEmpty
        else {
            return EnabledKeyboards()
        }
        var result = EnabledKeyboards()
        for entry in keyboards {
            let lower = entry.lowercased()
            guard lower.contains("talkflow") else { continue }
            if lower.contains("voice") {
                result.voice = true
            } else {
                result.main = true
            }
        }
        return result
    }

    static func detectKeyboardEnabled(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let keyboards = detectEnabledKeyboards(defaults: defaults)
        return keyboards.main || keyboards.voice
    }
}
