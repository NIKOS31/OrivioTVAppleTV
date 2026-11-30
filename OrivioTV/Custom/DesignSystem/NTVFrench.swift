import Foundation

/// Display text only: addon names, content IDs and persisted enum values stay
/// owned by their providers and stores.
enum NTVFrench {
    // Built once: a Settings pane asks for dozens of labels on each redraw.
    private static let labels: [String: String] = [
        "Auto":"Automatique", "Automatic":"Automatique", "None":"Aucun",
        "Off":"Désactivé", "On":"Activé", "Default":"Par défaut",
        "Normal":"Normal", "Fit":"Ajuster", "Zoom":"Remplir", "Stretch":"Étirer",
        "Crop":"Recadrer", "Maximum Fidelity":"Fidélité maximale", "Compatibility":"Compatibilité",
        "Native":"Natif", "External":"Externe", "Portrait":"Vertical", "Landscape":"Horizontal",
        "Square":"Carré", "Poster":"Affiche", "Modern":"Moderne", "Classic":"Classique",
        "Horizontal":"Horizontal", "Vertical":"Vertical", "Custom":"Personnalisé",
        "Recently Watched":"Vus récemment", "Last Watched":"Dernière lecture",
        "Recently Added":"Ajoutés récemment", "Recently Updated":"Mis à jour récemment",
        "Alphabetical":"Ordre alphabétique", "Release Date":"Date de sortie",
        "Name":"Nom", "Added":"Date d’ajout", "Small":"Petit", "Medium":"Moyen", "Large":"Grand",
        "Low":"Faible", "High":"Élevé", "White":"Blanc", "Black":"Noir", "Gray":"Gris",
        "Blue":"Bleu", "Red":"Rouge", "Green":"Vert", "Yellow":"Jaune", "Purple":"Violet",
        "English":"Anglais", "French":"Français", "Spanish":"Espagnol", "German":"Allemand",
        "Italian":"Italien", "Japanese":"Japonais", "Original":"Original",
        "All":"Tous", "Movies":"Films", "Series":"Séries", "Shows":"Séries",
        "Presets":"Suggestions", "Discover":"Découvrir", "Trakt List":"Liste Trakt",
        "Company / Person":"Studio ou personne", "Network / List / Collection":"Chaîne, liste ou collection",
        "Streaming Services":"Plateformes", "Major Studios":"Grands studios",
        "Trending & Top Rated":"Tendances et meilleures notes", "Dark":"Sombre", "Bright":"Clair", "Stereo":"Stéréo", "5.1 Surround":"5.1", "7.1 Surround":"7.1",
        "Sex & Nudity":"Sexualité et nudité", "Violence & Gore":"Violence",
        "Profanity":"Langage", "Alcohol & Drugs":"Alcool et drogues", "Frightening":"Scènes effrayantes",
        "Mild":"Léger", "Moderate":"Modéré", "Severe":"Fort",
        "Folders":"Dossiers", "Rows":"Rangées", "Combined":"Regroupé",
        "Each collection keeps the layout set inside it.":"Chaque collection garde sa propre disposition.",
        "Every collection browses one folder at a time, with tabs across the top.":"Chaque collection montre un dossier à la fois, avec des onglets en haut.",
        "Every collection becomes its own row of folders on Home.":"Chaque collection devient une rangée de dossiers sur l’Accueil.",
        "Every collection's titles spread out together in one row.":"Les titres de chaque collection sont réunis dans une seule rangée."
    ]
    static func label(_ value: String) -> String { labels[value] ?? value }

    /// "1 titre", "3 titres"; zero is singular in French.
    static func count(_ value: Int, _ word: String, _ plural: String? = nil) -> String {
        "\(value) \(value > 1 ? plural ?? word + "s" : word)"
    }

    /// Messages the engine writes in English, translated where they are shown.
    private static let messages = [
        "Network error":"Erreur réseau.", "Bad request URL":"Adresse de requête invalide.",
        "Bad token response":"Réponse de connexion illisible.", "Invalid device code":"Code de connexion invalide.",
        "Login denied":"Connexion refusée.", "Someone":"Utilisateur Trakt",
        "Account sync isn't ready yet":"La synchronisation du compte n’est pas encore prête.",
        "Enter a valid http(s) URL":"Saisissez une adresse http ou https valide.",
        "No usable filters in that config":"Cette configuration ne contient aucun filtre utilisable."
    ]
    static func message(_ value: String) -> String {
        if let text = messages[value] { return text }
        func rest(after start: String) -> String? {
            value.hasPrefix(start) ? String(value.dropFirst(start.count)) : nil
        }
        if let cause = rest(after: "Import failed: ") { return "Import impossible : " + cause }
        if let code = rest(after: "Trakt returned HTTP ") { return "Trakt a répondu par une erreur (HTTP \(code))." }
        for start in ["Imported ", "Synced "] {
            if let count = rest(after: start).flatMap({ Int($0.prefix { $0.isNumber }) }), value.contains(" badge filters") {
                return (start == "Synced " ? "Récupéré du compte : " : "Importé : ") + Self.count(count, "filtre") + " de badges"
            }
        }
        return value
    }

    private static let catalogPrefixes: [(source: String, start: String, translated: String)] = [
        ("Popular - Film", "Films populaires"), ("Popular - Série", "Séries populaires"),
        ("Top - Film", "Films les mieux notés"), ("New - Film", "Nouveaux films"),
        ("Popular - Movie", "Films populaires"), ("Popular - Series", "Séries populaires"),
        ("Popular - Séries", "Séries populaires"), ("Top - Movie", "Films les mieux notés"),
        ("Top - Series", "Séries les mieux notées"), ("Top - Séries", "Séries les mieux notées"),
        ("New - Movie", "Nouveaux films"), ("New - Series", "Nouvelles séries")
    ].map { (source: $0.0, start: $0.0 + " · ", translated: $0.1) }
    private static let catalogNames = [
        "Popular":"Populaires", "Trending":"Tendances", "New Releases":"Dernières sorties",
        "Latest":"Dernières sorties", "Top Rated":"Les mieux notés", "Featured":"À découvrir"
    ]
    static func catalogTitle(_ title: String) -> String {
        for prefix in catalogPrefixes where title == prefix.source || title.hasPrefix(prefix.start) {
            return prefix.translated + String(title.dropFirst(prefix.source.count))
        }
        return catalogNames[title] ?? title
    }

    private static let genres = [
        "Biography":"Biographie", "Crime":"Policier", "Drama":"Drame", "Comedy":"Comédie",
        "Thriller":"Thriller", "Adventure":"Aventure", "Documentary":"Documentaire",
        "Horror":"Horreur", "Fantasy":"Fantastique", "Science Fiction":"Science-fiction",
        "Sci-Fi":"Science-fiction", "History":"Histoire", "War":"Guerre", "Family":"Famille",
        "Mystery":"Mystère", "Music":"Musique", "Sport":"Sport",
        "TV Movie":"Téléfilm", "Action & Adventure":"Action et aventure", "Kids":"Jeunesse",
        "News":"Actualités", "Reality":"Téléréalité", "Reality-TV":"Téléréalité",
        "Sci-Fi & Fantasy":"Science-fiction et fantastique", "Soap":"Feuilleton",
        "Talk":"Talk-show", "Talk-Show":"Talk-show", "War & Politics":"Guerre et politique",
        "Short":"Court métrage", "Musical":"Comédie musicale", "Game-Show":"Jeu télévisé",
        "Film-Noir":"Film noir"
    ]
    static func genre(_ value: String) -> String { genres[value] ?? value }
}
