import SwiftUI

struct NTVReleaseNotes: Sendable {
    static let seenBuildKey = "ntv.releaseNotes.lastSeenBuild"
    let build: String
    let improvements: [String]
    let checks: [String]

    // Keep this entry and the app/extension build number together at release.
    static let current = NTVReleaseNotes(build: "59", improvements: [
        "Images de fond plus présentes sur l’Accueil, Films, Séries et les fiches.",
        "Lumière : la page, l’année, Voir la fiche et l’avancement prennent la couleur du titre affiché (Réglages › Performances pour la couper).",
        "Recherche : les recherches récentes se sélectionnent à la télécommande.",
        "Nouveau look : boutons sans bulles grises, la sélection devient une pilule blanche partout.",
        "Affiches plus grandes, soulevées sans cadre ; seul le titre de l’affiche sélectionnée s’affiche.",
        "Films et Séries : défilement fluide sans saut, bandeau fixe en haut avec Catégories et le titre sélectionné.",
        "Depuis Catégories, Bas mène à Voir la fiche (petite pilule colorée), puis à la première rangée.",
        "Recherche : rangées Séries, Films et Animés en haut de l’écran ; les animés ne sont plus cachés.",
        "Lecteur : Passer l’intro toujours accessible, temps restant non sélectionnable, barre plus calme.",
        "Barre de lecture : le déjà vu en blanc, le préchargé en gris, le reste en sombre ; le repère rond reste toujours visible.",
        "Avance en Dolby Vision : « Chargement… » s’affiche pendant l’attente, et le bouton ne propose plus Lecture quand le film va repartir seul.",
        "Lecteur : Arrêt automatique en tête du panneau Infos, à la fin de l’épisode, dans 30 minutes ou dans 1 heure.",
        "Bibliothèque : Choisis pour moi ouvre 12 titres de vos catalogues que vous n’avez ni vus ni enregistrés ; Autres idées en propose d’autres, Genre les filtre.",
        "Choisis pour moi : appui long › Pas pour moi écarte un titre pour de bon ; Remettre les titres écartés les fait revenir.",
        "Lecteur : la langue et les sous-titres choisis pour une série valent pour tous ses épisodes ; Oublier le choix de la série dans Audio ou Sous-titres.",
        "Animés en VOSTFR : voix originale (japonais, chinois ou coréen) et sous-titres français, si vous n’aviez pas changé ce réglage.",
        "Animés › Ma liste : Nouveaux épisodes montre en premier les animés suivis sortis dans la semaine, jusqu’à ce que vous les ouvriez.",
        "Données : une liste d’addons, de favoris TV, de collections ou de réglages illisible est mise de côté au lieu d’être remplacée par les valeurs par défaut ; si l’Apple TV refuse un instant de lire vos addons, nTV réessaie.",
        "Animés : la voix originale suit le pays de l’animé, chinois pour un animé chinois, coréen pour un coréen, japonais sinon.",
        "Animés : la fiche montre le studio, la diffusion et le prochain épisode, et ouvre la saison précédente ou suivante.",
        "Lecteur et fiches de films : l’heure de fin s’affiche à côté de la durée (« Fin à 22:41 »).",
        "Fin d’un film ou d’une série : Noter le film (ou la série) à côté de Revoir et Fermer.",
        "Bibliothèque › Journal : ce que vous avez terminé, jour par jour, avec vos notes ; OK sur une ligne pour noter.",
        "Réglages › Lecture › Sous-titres : aperçu du sous-titre, et en direct dans les listes de taille, police, couleur et position.",
        "Fiches : À découvrir aussi s’affiche même sans clé TMDB, avec des titres de vos catalogues aux mêmes genres, sans ceux déjà vus.",
        "Anti-spoiler : un épisode ni vu ni commencé ne montre que son numéro, sur la fiche, dans Reprendre, dans le choix des sources et dans le lecteur ; Réglages › Disposition pour le couper.",
        "Sources, Réglages, Bibliothèque et Addons : listes aérées, textes plus grands, plus de cartes grises.",
        "Écran d’accueil de l’Apple TV : avec nTV sur la première ligne, Ma liste s’affiche sous Continuer à regarder ; rien pour un profil protégé par un code.",
        "Notes : celles que vous donnez ici se retrouvent sur nTV pour PC, et inversement, avec le même compte et le même profil.",
        "Télé en direct : le lien de votre liste M3U suit aussi sur nTV pour PC avec le même compte ; le dernier changement l’emporte.",
        "Animés : les résumés s’affichent en français quand TMDB en a un, avec votre clé TMDB.",
        "Profils : trois portraits de plus, Zaza, Alain et Dylan.",
        "Compte : écran refait ; Stremio, Trakt et SIMKL ne réécrivent rien quand le service n’a pas répondu.",
        "Accueil : Prochains épisodes annonce le jour de sortie des épisodes à venir de vos séries.",
        "Menu latéral : pilule flottante fermée, libellés en fondu à l’ouverture, page immobile derrière.",
        "Décor de Noël du 20 novembre au 6 janvier, avec le traîneau du Père Noël ; neige en option dans Réglages › Apparence.",
        "Reprend la 58 : inclinaison des cartes désactivée par défaut, Haut depuis la première rangée vers Voir la fiche."
    ], checks: [
        "Films et Séries : Haut/Bas lents puis rapides ; la page suit la sélection sans saut.",
        "Depuis Catégories : Bas mène à Voir la fiche, puis à la première rangée.",
        "Recherche : une série et un animé apparaissent en haut, chacun dans sa rangée.",
        "Bibliothèque › Choisis pour moi : 12 affiches ; Retour depuis une fiche revient sur la même affiche ; un genre ne montre que ce genre.",
        "Série passée en VO à la main : l’épisode suivant reste en VO ; un animé démarre en VOSTFR.",
        "Animés › Ma liste : un animé suivi sorti cette semaine apparaît dans Nouveaux épisodes ; ouvert, il en sort.",
        "Animés : un animé chinois ouvert depuis Animés démarre en chinois ; « Saison suivante » sur sa fiche ouvre la suite.",
        "Lecteur : « Fin à » suit le temps restant ; sur la fiche d’un film commencé, il compte ce qui reste.",
        "Fin d’un film : Fermer reste sélectionné ; Noter le film, puis la note s’affiche sous le titre.",
        "Bibliothèque › Journal : les épisodes portent le nom de la série ; OK ouvre la note.",
        "Réglages › Sous-titres : dans Taille du texte, chaque taille parcourue s’affiche en bas de l’écran.",
        "Fiche d’un film : en bas, À découvrir aussi propose des titres du même genre ; OK en ouvre la fiche.",
        "Fiche d’une série : les épisodes non vus montrent « Épisode 5 » et « Résumé masqué » ; vus ou commencés, tout réapparaît.",
        "Choix des sources d’un épisode non vu : seul son numéro s’affiche sous le nom de la série.",
        "Lecteur pendant un générique : Haut depuis la barre sélectionne Passer l’intro.",
        "Réglages : le défilement reste fluide et chaque texte se lit du canapé.",
        "Neige activée : elle reste derrière les affiches et l’Accueil reste fluide."
    ])

    func shouldPresent(installedBuild: String, seenBuild: String, arguments: [String] = []) -> Bool {
        #if DEBUG
        if !arguments.contains("-ntvReleaseNotesDemo"), arguments.contains(where: {
            $0.localizedCaseInsensitiveContains("demo") || $0.contains("Probe") || $0 == "-ntvLaunchTest"
        }) { return false }
        #endif
        return installedBuild == build && seenBuild != build
    }
}

struct NTVReleaseNotesPresentation: ViewModifier {
    let eligible: Bool
    @Binding var isPresented: Bool
    let onDismiss: () -> Void
    @AppStorage(NTVReleaseNotes.seenBuildKey) private var seenBuild = ""

    private var installedBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    func body(content: Content) -> some View {
        content
            .task(id: eligible) {
                guard eligible, NTVReleaseNotes.current.shouldPresent(
                    installedBuild: installedBuild, seenBuild: seenBuild,
                    arguments: ProcessInfo.processInfo.arguments) else { return }
                // Let the welcome/profile cover finish dismissing first.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard !Task.isCancelled else { return }
                isPresented = true
            }
            .fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) {
                NTVReleaseNotesView(notes: .current) {
                    seenBuild = installedBuild
                    isPresented = false
                }
                .interactiveDismissDisabled()
            }
    }
}

struct NTVReleaseNotesView: View {
    let notes: NTVReleaseNotes
    let onContinue: () -> Void
    @FocusState private var continueFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 24) {
                Text("Nouveautés de nTV \(notes.build)")
                    .font(.system(size: 42, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        section("Améliorations", lines: notes.improvements)
                        section("À vérifier sur votre Apple TV", lines: notes.checks)
                        Text("Les tests automatiques ne remplacent pas votre essai de fluidité sur la TV.")
                            .font(.system(size: 23))
                            .foregroundStyle(NTVDesign.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
                .focusable()
                .accessibilityIdentifier("ntv.releaseNotes.content")
                Button("Continuer", action: onContinue)
                    .buttonStyle(NTVActionButtonStyle())
                    .focused($continueFocused)
                    .accessibilityIdentifier("ntv.releaseNotes.continue")
            }
            .padding(48)
            .frame(width: min(980, max(0, geometry.size.width - 120)),
                   height: min(820, max(0, geometry.size.height - 100)), alignment: .topLeading)
            .background(NTVDesign.surface, in: RoundedRectangle(cornerRadius: 24))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NTVDesign.background.ignoresSafeArea())
        .foregroundStyle(NTVDesign.textPrimary)
        .onAppear { continueFocused = true }
        .onExitCommand(perform: onContinue)
    }

    private func section(_ title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 29, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(lines, id: \.self) { line in
                Text(line).font(.system(size: 25)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
