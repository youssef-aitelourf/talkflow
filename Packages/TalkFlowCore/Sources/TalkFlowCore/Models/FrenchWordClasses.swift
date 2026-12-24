import Foundation

/// Closed French word classes and morphology helpers used by the deferred (one-word-late) corrections.
///
/// All lists hold *plain* forms: lowercase, straight apostrophe, no diacritics, so the same table matches
/// the unaccented text the user actually types ("etre", "apres") as well as accented text.
/// Lists are built from arrays (not set literals) so an accidental duplicate can never trap at launch.
enum FrenchWordClasses {
    static func plain(_ word: String) -> String {
        word.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: .diacriticInsensitive, locale: nil)
    }

    // MARK: - Subjects and determiners

    /// Pronouns and clitics that directly precede `avoir`/`être` ("il a", "il y a", "il nous a", "qui a").
    static let subjectLike = Set<String>([
        "il", "elle", "on", "qui", "ca", "ce", "cela", "ceci", "y", "en", "nous", "vous", "lui", "leur",
        "personne", "rien", "chacun", "chacune", "quelqu'un", "celui", "celle", "ils", "elles", "je", "tu",
        "n'y", "j'y", "t'y", "m'y",
    ])

    static func isSubjectLike(_ plain: String) -> Bool {
        if subjectLike.contains(plain) { return true }
        for suffix in ["'il", "'elle", "'on", "'ils", "'elles", "'y", "'en", "'ca"] where plain.hasSuffix(suffix) {
            return true
        }
        return false
    }

    static let determiners = Set<String>([
        "le", "la", "les", "un", "une", "des", "du", "de", "au", "aux", "ce", "cet", "cette", "ces",
        "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "notre", "nos", "votre", "vos",
        "leur", "leurs", "chaque", "plusieurs", "quelques", "certains", "certaines", "tous", "toutes",
        "aucun", "aucune", "autre", "autres", "meme", "memes", "deux", "trois", "quatre", "cinq", "six", "sept",
        "huit", "neuf", "dix",
    ])

    /// Determiners that normally follow the preposition `à` ("à la", "à un", "à mon avis").
    static let determinersAfterPreposition = Set<String>([
        "le", "la", "les", "un", "une", "au", "aux", "ce", "cet", "cette", "ces", "mon", "ma", "mes", "ton", "ta", "tes",
        "son", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs", "chaque", "plusieurs", "quelques",
        "tous", "toutes", "tout", "toute", "tel", "telle", "certains", "certaines", "des",
    ])

    static let tonicPronouns = Set<String>([
        "moi", "toi", "lui", "elle", "eux", "elles", "nous", "vous", "soi", "celui", "celle", "ceux", "celles",
        "chacun", "chacune", "personne", "rien", "tous", "toutes", "tout", "quelqu'un", "qui", "quoi",
    ])

    static let coordinators = Set<String>(["et", "ou", "mais", "puis", "donc", "alors", "car", "ni"])

    // MARK: - Words around `à`

    /// Words after which `a` is the preposition: prepositions, locutions, adjectives and nouns taking `à`
    /// ("grâce à", "face à", "quant à", "prêt à", "peu à peu", "mal à la tête", "merci à tous").
    static let headsBeforeA = Set<String>([
        "grace", "face", "quant", "suite", "rapport", "propos", "cote", "pas", "peu", "plus", "bien", "mal",
        "pret", "prete", "pretes", "prets", "pareil", "egal", "egale", "semblable", "facile", "difficile", "utile",
        "habitue", "fidele", "proche", "reponse", "merci", "bonjour", "bonsoir", "salut", "bravo", "coucou",
        "relatif", "relative", "relatifs", "relatives", "contraire", "favorable", "necessaire", "attentif",
        "attentive", "accessible", "sensible", "superieur", "superieure", "inferieur", "inferieure", "anterieur",
        "posterieur", "identique", "etranger", "etrangere", "adresse", "de", "par", "pour", "vers", "sans", "sous",
        "dans", "avec", "chez", "en", "tout", "tres", "trop", "aussi", "ainsi", "comme", "sur", "contre", "entre",
        "depuis", "avant", "apres", "jusqu'", "jusque", "presque", "environ", "tel", "tellement", "aucun",
    ])

    /// Words that follow `à` as time, place or quantity ("à demain", "à bientôt", "à plus", "à deux").
    static let afterPreposition = Set<String>([
        "demain", "bientot", "plus", "tout", "midi", "minuit", "present", "peine", "nouveau", "deux", "trois",
        "quatre", "cinq", "six", "sept", "huit", "neuf", "dix", "vingt", "trente", "cent", "mille", "long", "pied",
        "cheval", "velo", "domicile", "distance", "bord", "fond", "peu", "voix", "gauche", "droite",
        "moitie", "partir", "ce", "ceci", "cela", "tous", "toutes", "chacun", "personne", "rien",
        "moi", "toi", "lui", "eux", "elle", "elles", "nous", "vous", "la", "l'heure", "tout",
    ])

    /// Nouns that form a locution with `à … de` ("à cause de", "à côté de", "à propos de"). On their own they
    /// are ambiguous ("a cause" may be the participle `causé`), so they wait for the `de`.
    static let locutionNouns = Set<String>([
        "cause", "cote", "propos", "titre", "travers", "force", "defaut", "condition", "mesure", "hauteur", "proximite",
        "destination", "partir", "compter", "distance", "part", "moins", "peu pres", "fur", "egard", "raison",
    ])

    /// After `a` these show it is the verb (`avoir`): lexical phrases and adverbs ("a lieu", "a besoin", "a pour but").
    static let afterAvoir = Set<String>([
        "lieu", "besoin", "peur", "faim", "soif", "raison", "tort", "chaud", "froid", "mal", "envie", "honte",
        "sommeil", "hate", "droit", "pour", "egalement", "aussi", "alors", "donc", "ensuite", "finalement", "notamment",
        "toujours", "deja", "jamais", "enfin", "ete", "eu", "ne", "n'", "atteint", "trait", "recours", "vocation",
        "intention", "longtemps", "souvent", "surtout", "seulement", "encore", "maintenant",
    ])

    static let weekdaysAndMonths = Set<String>([
        "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche", "janvier", "fevrier", "mars", "avril",
        "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre",
    ])

    // MARK: - Auxiliaries and verbs

    static let avoirAuxiliaries = Set<String>([
        "a", "ai", "as", "avons", "avez", "ont", "avait", "avais", "avaient", "avions", "aviez", "aura", "aurai",
        "auras", "aurons", "aurez", "auront", "aurait", "aurais", "aurions", "auriez", "auraient", "ayant", "ait",
        "aient", "aies", "ayons", "ayez", "j'ai", "n'a", "n'ai", "n'as", "n'ont", "j'avais", "n'avait", "n'avons",
        "n'avez", "n'avais", "n'aurait", "m'a", "t'a", "l'a", "m'ont", "t'ont", "l'ont", "avoir",
    ])

    static let etreAuxiliaries = Set<String>([
        "est", "sont", "suis", "es", "sommes", "etes", "etait", "etais", "etaient", "etions", "etiez", "sera", "serai",
        "seras", "serons", "serez", "seront", "serait", "serais", "serions", "seriez", "seraient", "soit", "soient",
        "sois", "soyons", "soyez", "fut", "furent", "etant", "ete", "c'est", "c'etait", "n'est", "n'etait", "s'est",
        "s'etait", "n'es", "n'etes", "s'etaient", "s'etait", "n'etaient", "etre",
    ])

    /// Motion and location verbs that take `où` ("tu vas où", "tu habites où").
    static let motionAndLocationVerbs = Set<String>([
        "vas", "va", "vais", "allez", "allons", "vont", "habite", "habites", "habitez", "habitent", "habitons",
        "travaille", "travailles", "travaillez", "travaillent", "restes", "reste", "restez", "restent", "vivez", "vis",
        "vit", "vivent", "dors", "dort", "dormez", "partez", "pars", "part", "partent",
    ])

    /// Words that can never follow the determiner `la`: after it they prove `la` is the adverb `là`.
    static let neverAfterDeterminer = Set<String>([
        "pour", "avec", "sans", "dans", "sur", "sous", "par", "depuis", "chez", "vers", "contre", "entre", "comme",
        "que", "qu'", "ou", "et", "mais", "car", "donc", "aussi", "maintenant", "deja", "toujours", "encore",
        "ensuite", "alors", "hier", "demain", "apres", "avant", "pendant", "bas", "haut", "dedans", "dessus",
        "dessous", "dehors", "ici", "ca", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "je", "ne", "n'",
        "me", "te", "se", "quand", "lorsque", "puisque", "parce", "voila",
    ])

    /// Irregular infinitives (regular `-er`/`-ir`/`-dre` verbs are recognised through their participle in the dictionary).
    static let irregularInfinitives = Set<String>([
        "etre", "avoir", "faire", "dire", "aller", "voir", "savoir", "pouvoir", "vouloir", "devoir", "falloir", "valoir",
        "venir", "tenir", "revenir", "devenir", "obtenir", "retenir", "contenir", "maintenir", "appartenir", "prevenir",
        "ouvrir", "offrir", "couvrir", "souffrir", "decouvrir", "courir", "mourir", "partir", "sortir", "dormir",
        "prendre", "mettre", "lire", "ecrire", "decrire", "boire", "croire", "vivre", "suivre", "connaitre", "paraitre",
        "naitre", "plaire", "taire", "conduire", "construire", "produire", "traduire", "detruire", "atteindre",
        "peindre", "craindre", "joindre", "rejoindre", "resoudre", "recevoir", "apercevoir", "decevoir", "concevoir",
        "revoir", "prevoir", "fuir", "conclure", "inclure", "exclure", "refaire", "defaire", "satisfaire", "repondre",
        "attendre", "entendre", "descendre", "vendre", "perdre", "rendre", "comprendre", "apprendre", "reprendre",
        "surprendre", "permettre", "promettre", "remettre", "admettre", "soumettre", "battre", "suffire", "poursuivre",
        "reconnaitre", "disparaitre", "apparaitre", "deplaire",
    ])

    /// Irregular past participles in plain form. `né`, `dû`, `mû` are handled with their accent (plain `ne`/`du` are not participles).
    static let irregularParticiples = Set<String>([
        "ete", "eu", "eue", "eus", "eues", "fait", "faite", "faits", "faites", "pris", "prise", "prises", "mis", "mise",
        "mises", "dit", "dite", "dits", "dites", "vu", "vue", "vus", "vues", "lu", "lue", "su", "sue", "pu", "cru",
        "voulu", "venu", "venue", "venus", "tenu", "tenue", "connu", "connue", "recu", "recue", "perdu", "perdue",
        "rendu", "rendue", "repondu", "attendu", "entendu", "descendu", "vendu", "mort", "morte", "ouvert", "ouverte",
        "offert", "offerte", "couvert", "couverte", "ecrit", "ecrite", "ecrits", "produit", "produite", "construit",
        "construite", "inscrit", "inscrite", "permis", "promis", "promise", "devenu", "devenue", "revenu", "parvenu",
        "obtenu", "contenu", "maintenu", "appartenu", "decouvert", "decouverte", "atteint", "atteinte", "peint",
        "craint", "joint", "conclu", "inclus", "exclu", "compris", "comprise", "appris", "apprise", "surpris", "repris",
        "admis", "soumis", "remis", "battu", "suivi", "vecu", "convaincu", "paru", "disparu", "apparu", "resolu",
        "revu", "prevu", "conduit", "detruit", "traduit", "satisfait", "refait", "defait", "contraint", "eteint",
    ])
}
