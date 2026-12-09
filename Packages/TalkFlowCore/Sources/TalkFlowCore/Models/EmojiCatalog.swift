import Foundation

/// Compact, memory-light FR/EN searchable emoji catalog + persisted Recents store (K6.9).
public enum EmojiCategory: String, CaseIterable, Identifiable, Sendable {
    case recents
    case smileys
    case gestures
    case hearts
    case nature
    case food
    case objects

    public var id: String { rawValue }

    public var sfSymbolName: String {
        switch self {
        case .recents: return "clock"
        case .smileys: return "face.smiling"
        case .gestures: return "hand.wave"
        case .hearts: return "heart"
        case .nature: return "leaf"
        case .food: return "fork.knife"
        case .objects: return "lightbulb"
        }
    }

    public var accessibilityTitle: String {
        switch self {
        case .recents: return "Récents"
        case .smileys: return "Smileys"
        case .gestures: return "Gestes"
        case .hearts: return "Cœurs et fêtes"
        case .nature: return "Nature"
        case .food: return "Nourriture"
        case .objects: return "Objets et symboles"
        }
    }
}

public struct EmojiEntry: Equatable, Sendable {
    public let emoji: String
    public let category: EmojiCategory
    public let keywords: String // lowercase space-separated FR + EN search keywords

    public init(_ emoji: String, _ category: EmojiCategory, _ keywords: String) {
        self.emoji = emoji
        self.category = category
        self.keywords = keywords
    }
}

public enum EmojiCatalog {
    public static let all: [EmojiEntry] = [
        // Smileys
        EmojiEntry("😀", .smileys, "sourire heureux smile happy grin"),
        EmojiEntry("😃", .smileys, "sourire content happy joy"),
        EmojiEntry("😄", .smileys, "rire heureux laugh happy"),
        EmojiEntry("😁", .smileys, "sourire dents grin beam"),
        EmojiEntry("😅", .smileys, "sueur rire ouf sweat relief"),
        EmojiEntry("😂", .smileys, "rire larmes mdr lol joy tears"),
        EmojiEntry("🤣", .smileys, "mdr ptdr rofl laugh floor"),
        EmojiEntry("😊", .smileys, "sourire timide blush cute merci"),
        EmojiEntry("😇", .smileys, "ange innocent angel halo"),
        EmojiEntry("🙂", .smileys, "sourire leger slight smile"),
        EmojiEntry("😉", .smileys, "clin oeil wink"),
        EmojiEntry("😌", .smileys, "soulage calme relieved peaceful"),
        EmojiEntry("😍", .smileys, "amour coeur yeux love heart eyes"),
        EmojiEntry("🥰", .smileys, "amour coeurs adore love"),
        EmojiEntry("😘", .smileys, "bisou bise kiss"),
        EmojiEntry("😋", .smileys, "miam delicieux yum tasty"),
        EmojiEntry("😜", .smileys, "langue blague wink tongue crazy"),
        EmojiEntry("🤪", .smileys, "fou dingue zany crazy"),
        EmojiEntry("🤨", .smileys, "doute sourcil eyebrow raised"),
        EmojiEntry("🧐", .smileys, "monocle reflechir inspect"),
        EmojiEntry("🤓", .smileys, "geek lunettes nerd smart"),
        EmojiEntry("😎", .smileys, "cool lunettes soleil sunglasses"),
        EmojiEntry("🤩", .smileys, "etoiles wow star struck"),
        EmojiEntry("🥳", .smileys, "fete anniversaire party celebrate"),
        EmojiEntry("😏", .smileys, "sourire malin smirk"),
        EmojiEntry("😒", .smileys, "blasé bof unamused"),
        EmojiEntry("😔", .smileys, "triste pensif sad pensive"),
        EmojiEntry("😟", .smileys, "inquiet worried"),
        EmojiEntry("😕", .smileys, "confus bof confused"),
        EmojiEntry("🙁", .smileys, "triste moue frown sad"),
        EmojiEntry("😣", .smileys, "galere persevere struggle"),
        EmojiEntry("😫", .smileys, "fatigue epuise tired exhausted"),
        EmojiEntry("🥺", .smileys, "s'il te plait mignon pleading please"),
        EmojiEntry("😢", .smileys, "pleurer larme cry sad"),
        EmojiEntry("😭", .smileys, "pleurer sanglots sob cry"),
        EmojiEntry("😤", .smileys, "enerve rale triumph huff"),
        EmojiEntry("😠", .smileys, "colere fache angry mad"),
        EmojiEntry("🤬", .smileys, "colere juron curse angry"),
        EmojiEntry("🤯", .smileys, "choque tete explose mind blown"),
        EmojiEntry("😳", .smileys, "gene rouge flushed embarrassed"),
        EmojiEntry("🥵", .smileys, "chaud canicule hot"),
        EmojiEntry("🥶", .smileys, "froid gele cold freezing"),
        EmojiEntry("😱", .smileys, "peur cri scream shock"),
        EmojiEntry("😰", .smileys, "stress anxieux anxious sweat"),
        EmojiEntry("🤔", .smileys, "reflechir penser hmm think"),
        EmojiEntry("🤭", .smileys, "oups chuchote oops giggle"),
        EmojiEntry("🤫", .smileys, "chut silence secret shush"),
        EmojiEntry("🫡", .smileys, "salut chef compris salute"),
        EmojiEntry("🫠", .smileys, "fondre malaise melt"),
        EmojiEntry("😴", .smileys, "dormir sommeil zzz sleep"),
        EmojiEntry("🤤", .smileys, "baver faim drool"),
        EmojiEntry("🤢", .smileys, "malade nausee sick"),
        EmojiEntry("🤒", .smileys, "fievre malade fever sick"),
        EmojiEntry("🤕", .smileys, "blesse bobo hurt bandage"),
        EmojiEntry("🤧", .smileys, "rhume eternuer sneeze"),
        EmojiEntry("😬", .smileys, "grimace malaise awkward"),
        EmojiEntry("🙄", .smileys, "yeux ciel eye roll"),
        EmojiEntry("😮", .smileys, "surpris oh wow surprised"),
        EmojiEntry("😲", .smileys, "choque etonne astonished"),
        EmojiEntry("🥱", .smileys, "bailler fatigue yawn"),
        EmojiEntry("😈", .smileys, "diable malin devil"),
        EmojiEntry("💀", .smileys, "mort crane dead skull"),
        EmojiEntry("👻", .smileys, "fantome ghost"),
        EmojiEntry("🤖", .smileys, "robot ia ai bot"),

        // Gestures
        EmojiEntry("👋", .gestures, "bonjour salut coucou hello wave bye"),
        EmojiEntry("🤚", .gestures, "main stop hand"),
        EmojiEntry("👌", .gestures, "ok parfait super perfect"),
        EmojiEntry("✌️", .gestures, "paix victoire peace victory"),
        EmojiEntry("🤞", .gestures, "croiser doigts chance luck fingers crossed"),
        EmojiEntry("🤙", .gestures, "appel shaka call me"),
        EmojiEntry("👍", .gestures, "pouce oui ok bien thumbs up yes good"),
        EmojiEntry("👎", .gestures, "pouce non nul thumbs down no"),
        EmojiEntry("✊", .gestures, "poing force fist"),
        EmojiEntry("👊", .gestures, "check poing fist bump"),
        EmojiEntry("👏", .gestures, "bravo applaudir clap"),
        EmojiEntry("🙌", .gestures, "bravo hourra yay hands"),
        EmojiEntry("🤝", .gestures, "accord marche deal handshake"),
        EmojiEntry("🙏", .gestures, "merci priere s'il te plait thanks please pray"),
        EmojiEntry("💪", .gestures, "force muscle sport strong flex"),
        EmojiEntry("🫶", .gestures, "coeur mains amour heart hands love"),
        EmojiEntry("👉", .gestures, "droite pointer right point"),
        EmojiEntry("👈", .gestures, "gauche pointer left point"),
        EmojiEntry("☝️", .gestures, "haut un doigt up point"),
        EmojiEntry("👇", .gestures, "bas dessous down point"),
        EmojiEntry("🤦", .gestures, "facepalm desespoir"),
        EmojiEntry("🤷", .gestures, "sais pas bof shrug idk"),
        EmojiEntry("👀", .gestures, "yeux regarder voir eyes look"),
        EmojiEntry("🧠", .gestures, "cerveau idee intelligent brain"),

        // Hearts & celebration
        EmojiEntry("❤️", .hearts, "coeur amour rouge heart love red"),
        EmojiEntry("🧡", .hearts, "coeur orange heart"),
        EmojiEntry("💛", .hearts, "coeur jaune heart yellow"),
        EmojiEntry("💚", .hearts, "coeur vert heart green"),
        EmojiEntry("💙", .hearts, "coeur bleu heart blue"),
        EmojiEntry("💜", .hearts, "coeur violet heart purple"),
        EmojiEntry("🖤", .hearts, "coeur noir heart black"),
        EmojiEntry("🤍", .hearts, "coeur blanc heart white"),
        EmojiEntry("💔", .hearts, "coeur brise broken heart"),
        EmojiEntry("💕", .hearts, "coeurs amour hearts love"),
        EmojiEntry("💯", .hearts, "cent parfait 100 hundred perfect"),
        EmojiEntry("🔥", .hearts, "feu top genial fire lit hot"),
        EmojiEntry("✨", .hearts, "magie etoiles brillant sparkles magic"),
        EmojiEntry("🎉", .hearts, "fete bravo confettis party tada"),
        EmojiEntry("🎊", .hearts, "fete confettis confetti"),
        EmojiEntry("🎈", .hearts, "ballon anniversaire balloon"),
        EmojiEntry("🎁", .hearts, "cadeau anniversaire gift present"),
        EmojiEntry("🏆", .hearts, "trophee victoire gagner trophy win"),
        EmojiEntry("🚀", .hearts, "fusee lancement rapide rocket launch"),
        EmojiEntry("⭐", .hearts, "etoile star"),
        EmojiEntry("🌟", .hearts, "etoile brillante glowing star"),
        EmojiEntry("⚡", .hearts, "eclair rapide energie lightning fast"),
        EmojiEntry("💥", .hearts, "boom explosion"),
        EmojiEntry("🎯", .hearts, "cible objectif target goal"),

        // Nature
        EmojiEntry("☀️", .nature, "soleil beau temps ete sun sunny"),
        EmojiEntry("🌤️", .nature, "soleil nuage weather"),
        EmojiEntry("🌧️", .nature, "pluie rain"),
        EmojiEntry("⛈️", .nature, "orage storm"),
        EmojiEntry("❄️", .nature, "neige hiver froid snow winter"),
        EmojiEntry("🌈", .nature, "arc en ciel rainbow"),
        EmojiEntry("🌙", .nature, "lune nuit moon night"),
        EmojiEntry("🌍", .nature, "terre monde planete earth world"),
        EmojiEntry("🌸", .nature, "fleur printemps blossom flower"),
        EmojiEntry("🌹", .nature, "rose fleur amour flower"),
        EmojiEntry("🌿", .nature, "feuille plante nature leaf"),
        EmojiEntry("🍀", .nature, "trefle chance clover luck"),
        EmojiEntry("🐶", .nature, "chien dog puppy"),
        EmojiEntry("🐱", .nature, "chat cat kitty"),
        EmojiEntry("🦊", .nature, "renard fox"),
        EmojiEntry("🦁", .nature, "lion"),
        EmojiEntry("🐻", .nature, "ours bear"),
        EmojiEntry("🦋", .nature, "papillon butterfly"),

        // Food & drink
        EmojiEntry("☕", .food, "cafe matin coffee"),
        EmojiEntry("🍵", .food, "the matcha tea"),
        EmojiEntry("🥐", .food, "croissant petit dejeuner breakfast"),
        EmojiEntry("🥖", .food, "baguette pain bread"),
        EmojiEntry("🍕", .food, "pizza"),
        EmojiEntry("🍔", .food, "burger hamburger"),
        EmojiEntry("🍟", .food, "frites fries"),
        EmojiEntry("🍣", .food, "sushi japonais"),
        EmojiEntry("🍜", .food, "ramen nouilles noodles"),
        EmojiEntry("🥗", .food, "salade healthy salad"),
        EmojiEntry("🌮", .food, "tacos taco"),
        EmojiEntry("🍝", .food, "pates pasta"),
        EmojiEntry("🍰", .food, "gateau dessert cake"),
        EmojiEntry("🎂", .food, "anniversaire gateau birthday cake"),
        EmojiEntry("🍫", .food, "chocolat chocolate"),
        EmojiEntry("🍎", .food, "pomme fruit apple"),
        EmojiEntry("🥑", .food, "avocat avocado"),
        EmojiEntry("🍷", .food, "vin apero wine"),
        EmojiEntry("🍺", .food, "biere apero beer"),
        EmojiEntry("🥂", .food, "champagne sante cheers"),

        // Objects & symbols
        EmojiEntry("📱", .objects, "telephone iphone mobile phone"),
        EmojiEntry("💻", .objects, "ordinateur mac laptop code"),
        EmojiEntry("⌨️", .objects, "clavier keyboard"),
        EmojiEntry("🎧", .objects, "casque musique airpods headphones"),
        EmojiEntry("🎤", .objects, "micro voix dictee mic"),
        EmojiEntry("📷", .objects, "photo camera"),
        EmojiEntry("📅", .objects, "calendrier date rdv calendar"),
        EmojiEntry("⏰", .objects, "reveil heure alarme alarm clock"),
        EmojiEntry("📍", .objects, "lieu adresse position pin location"),
        EmojiEntry("✈️", .objects, "avion voyage vol plane travel"),
        EmojiEntry("🚗", .objects, "voiture route car drive"),
        EmojiEntry("🚆", .objects, "train metro sncf"),
        EmojiEntry("🏠", .objects, "maison home house"),
        EmojiEntry("💼", .objects, "travail bureau boulot work briefcase"),
        EmojiEntry("📝", .objects, "note ecrire liste memo"),
        EmojiEntry("📧", .objects, "mail email courriel"),
        EmojiEntry("🔒", .objects, "cadenas securite prive lock"),
        EmojiEntry("🔑", .objects, "cle key"),
        EmojiEntry("💡", .objects, "idee ampoule idea bulb"),
        EmojiEntry("🛠️", .objects, "outils reglage code tools"),
        EmojiEntry("✅", .objects, "valide ok fait check done yes"),
        EmojiEntry("❌", .objects, "non erreur annuler cross no cancel"),
        EmojiEntry("⚠️", .objects, "attention alerte warning"),
        EmojiEntry("❓", .objects, "question aide help"),
        EmojiEntry("💬", .objects, "message discussion chat"),
        EmojiEntry("💶", .objects, "euro argent prix money"),
    ]

    public static func emojis(for category: EmojiCategory, recents: [String]) -> [String] {
        if category == .recents {
            return recents.isEmpty ? Array(all.prefix(24).map(\.emoji)) : recents
        }
        return all.filter { $0.category == category }.map(\.emoji)
    }

    public static func search(_ query: String, limit: Int = 36) -> [String] {
        let folded = String(
            decoding: CompactFrequencyDictionary.foldASCIIBytes(query.trimmingCharacters(in: .whitespacesAndNewlines)),
            as: UTF8.self
        )
        guard !folded.isEmpty else { return [] }
        let terms = folded.split(separator: " ").map(String.init)
        var results: [String] = []
        for entry in all {
            let entryFolded = String(decoding: CompactFrequencyDictionary.foldASCIIBytes(entry.keywords), as: UTF8.self)
            if terms.allSatisfy({ entryFolded.contains($0) }) {
                results.append(entry.emoji)
                if results.count >= limit { break }
            }
        }
        return results
    }
}

/// Persisted MRU store for recently used emojis (K6.9).
public final class EmojiRecentsStore {
    private static let storageKey = "talkflow.keyboard.recentEmojis.v1"
    private let defaults: UserDefaults
    private let maxCount: Int
    private(set) public var recents: [String] = []

    public init(defaults: UserDefaults = KeyboardVocabularyStore.defaultSharedDefaults(), maxCount: Int = 24) {
        self.defaults = defaults
        self.maxCount = max(8, maxCount)
        self.recents = defaults.stringArray(forKey: Self.storageKey) ?? []
    }

    public func record(_ emoji: String) {
        recents.removeAll { $0 == emoji }
        recents.insert(emoji, at: 0)
        if recents.count > maxCount {
            recents = Array(recents.prefix(maxCount))
        }
        defaults.set(recents, forKey: Self.storageKey)
    }
}
