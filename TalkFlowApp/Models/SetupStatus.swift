import AVFoundation
import Foundation
import Observation
import TalkFlowCore
import UIKit

enum OnboardingStep: String, CaseIterable, Identifiable {
    case microphone
    case apiKey
    case keyboard
    case actionButton

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone:
            return "Microphone"
        case .apiKey:
            return "Compte"
        case .keyboard:
            return "Clavier iOS"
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
        case .actionButton:
            return "Action"
        }
    }

    var systemImage: String {
        switch self {
        case .microphone:
            return "mic.fill"
        case .apiKey:
            return "person.crop.circle.fill"
        case .keyboard:
            return "keyboard.fill"
        case .actionButton:
            return "button.horizontal.top.press.fill"
        }
    }
}

struct SetupStatus: Equatable {
    var microphonePermission: AVAudioApplication.recordPermission = .undetermined
    var hasAPIKey: Bool = false
    var isKeyboardEnabled: Bool = false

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

    static func detectKeyboardEnabled(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let keyboards = defaults.object(forKey: "AppleKeyboards") as? [String],
              !keyboards.isEmpty
        else {
            return false
        }

        let mainBundleID = (bundle.bundleIdentifier ?? "com.youssef.talkflow").lowercased()
        let keyboardPrefix = mainBundleID + "."

        return keyboards.contains { entry in
            let lower = entry.lowercased()
            return lower.hasPrefix(keyboardPrefix)
                || lower.contains("talkflow")
        }
    }
}
