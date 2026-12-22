// DFU Reset : met un Mac Apple silicon éteint (relié en USB-C) en mode DFU, puis l'efface et le restaure.
// Compilation : ./build.sh   —   Auto-test : "build/DFU Reset.app/Contents/MacOS/DFUReset" --selftest
import SwiftUI
import AppKit
import UniformTypeIdentifiers

let cfgutil = "/Applications/Apple Configurator.app/Contents/MacOS/cfgutil"
let vdmtool = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("macvdmtool").path
// Copie appartenant à root (non modifiable par l'utilisateur), seule commande autorisée sans mot de passe par la règle sudo.
let vdmInstalle = "/usr/local/libexec/dfureset/macvdmtool"
// --apercu : affiche l'interface sans rien toucher (aucune commande, aucun mot de passe), à côté d'une restauration en cours.
let apercu = CommandLine.arguments.contains("--apercu")
/// Langue de l'interface : français si le Mac est en français, anglais sinon.
var enFrancais = Locale.preferredLanguages.first?.lowercased().hasPrefix("fr") ?? false
func L(_ fr: String, _ en: String) -> String { enFrancais ? fr : en }
let versionApp = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
// Dépôt public dont la dernière release (tag « v1.0 » ou « 1.0 ») sert à vérifier les mises à jour.
let depotGitHub = "mgi1913/DFU-Reset"

/// true si le tag GitHub `distante` (« v » facultatif) est plus récent que `locale` (0.10 > 0.9).
func plusRecente(_ distante: String, que locale: String) -> Bool {
    let d = distante.lowercased().hasPrefix("v") ? String(distante.dropFirst()) : distante
    return d.compare(locale, options: .numeric) == .orderedDescending
}

/// nouvelle(tag, page de la release, DMG joint à la release s'il y en a un)
enum EtatMiseAJour { case verification, aJour, nouvelle(String, URL, URL?), erreur(String) }
/// true pendant une action (DFU, restauration) : la mise à jour quitterait l'app en plein milieu.
@MainActor var appOccupee = false

func verifierMiseAJour() async -> EtatMiseAJour {
    var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(depotGitHub)/releases/latest")!, timeoutInterval: 10)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    do {
        let (data, rep) = try await URLSession.shared.data(for: req)
        let code = (rep as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return .erreur(L("Aucune version publiée sur GitHub pour l'instant.", "No release published on GitHub yet.")) }
        guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String else { return .erreur(L("Réponse inattendue de GitHub (code \(code)).", "Unexpected response from GitHub (code \(code)).")) }
        let page = (j["html_url"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://github.com/\(depotGitHub)/releases")!
        let dmg = (j["assets"] as? [[String: Any]])?.lazy.compactMap { $0["browser_download_url"] as? String }
            .first { $0.hasSuffix(".dmg") }.flatMap(URL.init(string:))
        return plusRecente(tag, que: versionApp) ? .nouvelle(tag, page, dmg) : .aJour
    } catch {
        return .erreur(L("Impossible de joindre GitHub : ", "Can't reach GitHub: ") + error.localizedDescription)
    }
}

/// Télécharge le DMG de la release, remplace l'app là où elle est, puis la relance. Ne revient qu'en cas d'erreur (message).
@MainActor func installerMiseAJour(_ dmg: URL) async -> String {
    let app = Bundle.main.bundleURL, fm = FileManager.default
    let impossible = L("Mise à jour automatique impossible ici : ", "Automatic update not possible here: ")
    // App lancée depuis le DMG ou « translocalisée » (pas déplacée dans Applications) : son emplacement est en lecture seule.
    guard !app.path.hasPrefix("/Volumes/"), !app.path.contains("/AppTranslocation/"),
          fm.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
        return impossible + L("déplace d'abord l'app dans Applications.", "move the app to Applications first.")
    }
    do {
        // Dossier temporaire sur le même volume que l'app, pour que le remplacement soit un simple renommage.
        let dossier = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: dossier) }
        let (telecharge, rep) = try await URLSession.shared.download(from: dmg)
        guard (rep as? HTTPURLResponse)?.statusCode == 200 else { return impossible + L("téléchargement refusé.", "download refused.") }
        let image = dossier.appendingPathComponent("maj.dmg"), montage = dossier.appendingPathComponent("montage")
        let nouvelle = dossier.appendingPathComponent(app.lastPathComponent)
        try fm.moveItem(at: telecharge, to: image)
        guard await lancer("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", montage.path, image.path]).0 == 0
        else { return impossible + L("le DMG ne s'ouvre pas.", "the DMG won't open.") }
        let copie = await lancer("/usr/bin/ditto", [montage.appendingPathComponent("DFU Reset.app").path, nouvelle.path]).0
        _ = await lancer("/usr/bin/hdiutil", ["detach", "-force", montage.path])
        // La nouvelle app doit être entière (signature intacte) et être bien DFU Reset.
        guard copie == 0, Bundle(url: nouvelle)?.bundleIdentifier == Bundle.main.bundleIdentifier,
              await lancer("/usr/bin/codesign", ["--verify", "--deep", "--strict", nouvelle.path]).0 == 0
        else { return impossible + L("l'app téléchargée est invalide.", "the downloaded app is invalid.") }
        _ = try fm.replaceItemAt(app, withItemAt: nouvelle)
        // Relance la nouvelle version dès que celle-ci est fermée.
        let relance = Process()
        relance.executableURL = URL(fileURLWithPath: "/bin/sh")
        relance.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; open \"$0\"", app.path]
        try relance.run()
    } catch {
        return impossible + error.localizedDescription
    }
    NSApp.terminate(nil)
    return ""
}

/// Plus récente « ProductVersion » trouvée dans un catalogue d'IPSW d'Apple (plist décodé), à n'importe quelle profondeur.
func plusRecenteVersion(_ catalogue: Any) -> String? {
    var versions: [String] = []
    func parcourir(_ x: Any) {
        if let d = x as? [String: Any] {
            if let v = d["ProductVersion"] as? String { versions.append(v) }
            d.values.forEach(parcourir)
        } else if let a = x as? [Any] { a.forEach(parcourir) }
    }
    parcourir(catalogue)
    return versions.max { $0.compare($1, options: .numeric) == .orderedAscending }
}

/// Dernière version de macOS pour Mac Apple silicon, d'après le catalogue officiel (celui qu'utilise la restauration).
func derniereVersionMacOS() async -> String? {
    guard let url = URL(string: "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml"),
          let (data, _) = try? await URLSession.shared.data(from: url),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
    return plusRecenteVersion(plist)
}

/// Version dans le nom d'un IPSW d'Apple (« UniversalMac_27.2.1_26B131_Restore.ipsw » → 27.2.1).
func versionIPSW(_ nom: String) -> String? { nom.firstMatch(of: #/_(\d+(?:\.\d+)+)_/#).map { String($0.1) } }
func majeure(_ version: String) -> Substring { version.split(separator: ".").first ?? "" }

let dossierTelechargements = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
func tailleFichier(_ u: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value ?? 0 }

struct VersionIPSW: Identifiable {
    let version: String
    let build: String
    let url: URL
    let taille: Int64
    var id: String { build }
    var fichier: URL { dossierTelechargements.appendingPathComponent(url.lastPathComponent) }
}

/// Réponse d'api.ipsw.me : la dernière version signée de chaque version majeure de macOS, la plus récente d'abord.
/// ipsw.me n'est pas officiel : seuls les fichiers .ipsw hébergés par Apple sont gardés.
func versionsParMajeure(_ data: Data) -> [VersionIPSW]? {
    guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let liste = j["firmwares"] as? [[String: Any]] else { return nil }
    let signees: [VersionIPSW] = liste.compactMap { f in
        guard f["signed"] as? Bool == true, let v = f["version"] as? String, let b = f["buildid"] as? String,
              let u = (f["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https",
              u.host.map({ $0.hasSuffix(".apple.com") || $0.hasSuffix(".cdn-apple.com") }) == true, u.pathExtension == "ipsw",
              let t = (f["filesize"] as? NSNumber)?.int64Value else { return nil }
        return VersionIPSW(version: v, build: b, url: u, taille: t)
    }.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    var majeures = Set<Substring>()
    return signees.filter { majeures.insert(majeure($0.version)).inserted }
}

/// Versions signées pour un identifiant matériel (« Mac16,1 », « MacBookAir10,1 ») ; nil = ipsw.me injoignable.
/// L'IPSW est le même pour tous les Mac Apple silicon, mais chaque puce a sa version minimale (M4 : macOS 15, M5 : 26).
func versionsSignees(_ identifiant: String) async -> [VersionIPSW]? {
    guard identifiant.wholeMatch(of: #/[A-Za-z]+\d+,\d+/#) != nil,
          let url = URL(string: "https://api.ipsw.me/v4/device/\(identifiant)?type=ipsw"),
          let (data, rep) = try? await URLSession.shared.data(from: url),
          (rep as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return versionsParMajeure(data)
}

func espaceLibre() -> Int64 {
    (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage) ?? 0
}

// MARK: - Port DFU par modèle (support.apple.com/120694, version du 5 novembre 2026)

enum Connecteur { case usbc, magsafe, jack, bouton }

struct ModeleMac: Identifiable {
    let nom: String         // première ligne : le modèle
    let detail: String      // deuxième ligne : puces, années…
    let image: String       // image officielle livrée avec macOS (celle de « À propos de ce Mac »)
    let vue: String         // face du Mac à regarder
    let reperes: (String, String)
    let ports: [Connecteur] // de gauche à droite, tels que vus
    let dfu: Int            // index du port DFU dans `ports`
    let consigne: String
    let recent: String      // Mac le plus récent du groupe : ses versions de macOS s'installent sur tous les autres

    var id: String { nom + " " + detail }
    var estPortable: Bool { nom.hasPrefix("MacBook") }
    /// Nom court pour les phrases : « MacBook » pour tous les portables, sinon le nom (iMac, Mac mini…).
    var famille: String { estPortable ? "MacBook" : nom }
    var symbole: String {
        estPortable ? "laptopcomputer" : nom.hasPrefix("iMac") ? "desktopcomputer"
            : nom.hasPrefix("Mac mini") ? "macmini" : nom.hasPrefix("Mac Studio") ? "macstudio" : "macpro.gen3"
    }
}

private let cote = (L("← arrière", "← back"), L("avant →", "front →")), dos = (L("gauche", "left"), L("droite", "right"))
let modeles: [ModeleMac] = [
    .init(nom: "MacBook Air", detail: "M1 · 2020", image: "com.apple.macbookair-2018-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port."), recent: "MacBookAir10,1"),
    .init(nom: "MacBook Air", detail: "M2, M3 · 2022 – 2024", image: "com.apple.macbookair-13-2022-midnight",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc], dfu: 1,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche (à côté du MagSafe).", "Facing the left side: the leftmost USB-C port (next to MagSafe)."), recent: "Mac15,13"),
    .init(nom: "MacBook Air", detail: L("M4 et après · 2025 et après", "M4 and later · 2025 and later"), image: "com.apple.macbookair-13-2025-sky-blue",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc], dfu: 2,
          consigne: L("Face au côté gauche : le port USB-C le plus à droite.", "Facing the left side: the rightmost USB-C port."), recent: "Mac17,4"),
    .init(nom: "MacBook Pro 13\"", detail: "M1, M2 · 2020 – 2022", image: "com.apple.macbookpro-13-retina-touchid-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port."), recent: "Mac14,7"),
    .init(nom: "MacBook Pro 14\"", detail: "M4, M5, M6", image: "com.apple.macbookpro-14-late-2023-2-space-black",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc, .jack], dfu: 2,
          consigne: L("Face au côté gauche : le port USB-C le plus à droite (près de la prise casque).", "Facing the left side: the rightmost USB-C port (near the headphone jack)."), recent: "Mac17,2"),
    .init(nom: "MacBook Pro 14\" / 16\"", detail: L("M1 à M6 Pro / Max, et M3", "M1 to M6 Pro / Max, and M3"), image: "com.apple.macbookpro-16-2021-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc, .jack], dfu: 1,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche (à côté du MagSafe).", "Facing the left side: the leftmost USB-C port (next to MagSafe)."), recent: "Mac17,9"),
    .init(nom: "MacBook Neo", detail: L("Tous les modèles", "All models"), image: "com.apple.macbookneo-citrus",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port."), recent: "Mac17,5"),
    .init(nom: "iMac", detail: L("Apple silicon · tous", "Apple silicon · all"), image: "com.apple.imac-2024-blue",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc, .usbc], dfu: 3,
          consigne: L("Face au dos : le port USB-C le plus à droite.", "Facing the back: the rightmost USB-C port."), recent: "Mac16,3"),
    .init(nom: "Mac mini", detail: "M1, M2 · 2020 – 2023", image: "com.apple.macmini-2020",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au dos : le port USB-C le plus à gauche.", "Facing the back: the leftmost USB-C port."), recent: "Mac14,12"),
    .init(nom: "Mac mini", detail: L("M4 et après · 2024 et après", "M4 and later · 2024 and later"), image: "com.apple.macmini-2024",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc], dfu: 1,
          consigne: L("Face au dos : le port USB-C du milieu.", "Facing the back: the middle USB-C port."), recent: "Mac18,5"),
    .init(nom: "Mac Studio", detail: L("Tous les modèles", "All models"), image: "com.apple.macstudio",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc, .usbc], dfu: 3,
          consigne: L("Face au dos : le port USB-C le plus à droite.", "Facing the back: the rightmost USB-C port."), recent: "Mac17,15"),
    .init(nom: "Mac Pro", detail: L("Tour", "Tower"), image: "com.apple.macpro-2019",
          vue: L("Dessus", "Top"), reperes: ("", ""), ports: [.bouton, .usbc, .usbc], dfu: 2,
          consigne: L("Sur le dessus : le port USB-C le plus loin du bouton d'alimentation.", "On top: the USB-C port farthest from the power button."), recent: "Mac14,8"),
    .init(nom: "Mac Pro", detail: "Rack", image: "com.apple.macpro-2019-rackmount",
          vue: L("Face avant", "Front"), reperes: ("", ""), ports: [.bouton, .usbc, .usbc], dfu: 1,
          consigne: L("Face avant : le port USB-C le plus proche du bouton d'alimentation.", "On the front: the USB-C port closest to the power button."), recent: "Mac14,8"),
]

// MARK: - Logique pure (testée par --selftest)

struct PortUSB: Equatable {
    let nom: String
    let rid: Int?  // n° du contrôleur hpmN = RID que macvdmtool accepte dans MACVDMTOOL_RID
    var actif = false
    var transports: [String] = []
    var mac = false  // l'appareil branché s'annonce comme un Mac (identité USB-PD « Macintosh »), éteint ou en DFU
}

/// Ports USB-C / MagSafe de ce Mac, lus dans `ioreg -l -w0`.
func portsUSB(_ ioreg: String) -> [PortUSB] {
    var ports: [PortUSB] = [], courant: Int?, rid: Int?, ridProf = -1
    for l in ioreg.split(separator: "\n") {
        if let r = l.range(of: "+-o ") {
            let prof = l.distance(from: l.startIndex, to: r.lowerBound)
            courant = nil
            if rid != nil && prof <= ridProf { rid = nil }
            let reste = l[r.upperBound...]
            if let m = reste.firstMatch(of: #/^hpm(\d+)@/#) {
                rid = Int(m.1); ridProf = prof
            } else if let m = reste.firstMatch(of: #/^(Port-(?:USB-C|MagSafe)[^@]*@\w+)/#) {
                ports.append(PortUSB(nom: String(m.1), rid: rid))
                courant = ports.count - 1
            }
        } else if let i = courant {
            if l.contains("\"ConnectionActive\" = Yes") { ports[i].actif = true }
            if l.contains("\"SOPMfgString\" = \"Macintosh\"") { ports[i].mac = true }
            if let m = l.firstMatch(of: #/"TransportsActive" = \((.*)\)/#) {
                ports[i].transports = m.1.matches(of: #/"([^"]+)"/#).map { String($0.1) }
            }
        }
    }
    return ports
}

/// Ports USB-C branchés : un Mac identifié d'abord, puis ce qui ressemble à un Mac éteint (fil CC seul), le dock et le reste ensuite.
/// La commande DFU est un message propre à Apple : un dock ou un chargeur tiers l'ignore.
func candidatsDFU(_ ports: [PortUSB]) -> [PortUSB] {
    ports.filter { $0.actif && $0.rid != nil && $0.nom.contains("USB-C") }
        .sorted { ($0.mac ? 0 : 1, $0.transports.count) < ($1.mac ? 0 : 1, $1.transports.count) }
}

struct Appareil: Equatable {
    let ecid: String
    let type: String
    var estMac: Bool { type.contains("Mac") }
    var nom: String { nomMac(type) ?? type }
}

/// Type matériel de macOS pour un identifiant (« Mac17,2 » → com.apple.macbookpro-14-2025, « MacBook Pro ») ; nil si ce macOS ne le connaît pas.
func typeMac(_ identifiant: String) -> UTType? {
    guard let t = UTType(tag: identifiant, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
          !t.isDynamic else { return nil }
    return t
}

func nomMac(_ identifiant: String) -> String? { typeMac(identifiant)?.localizedDescription }

/// Le Mac en DFU correspond-il au modèle choisi ? Même famille (« MacBook Pro »…) et, si les deux la précisent, même taille d'écran.
/// Identifiant inconnu de ce macOS (Mac plus récent) : on ne peut pas vérifier, on ne bloque pas.
func correspond(_ identifiant: String, _ nomModele: String) -> Bool {
    guard let t = typeMac(identifiant), let famille = t.localizedDescription else { return true }
    // Casse ignorée : macOS nomme les Mac mini récents (M5 Pro, M6) « Mac Mini ».
    guard nomModele.lowercased().hasPrefix(famille.lowercased()) else { return false }
    let tailles = nomModele.matches(of: #/(\d\d)"/#).map { String($0.1) }
    guard let taille = t.identifier.firstMatch(of: #/-(\d\d)-/#)?.1, !tailles.isEmpty else { return true }
    return tailles.contains(String(taille))
}

/// Appareils vus par cfgutil (un Mac n'y apparaît qu'en DFU ou en récupération).
func appareilsCfgutil(_ sortie: String) -> [Appareil] {
    guard let debut = sortie.firstIndex(of: "{"),
          let d = try? JSONSerialization.jsonObject(with: Data(sortie[debut...].utf8)) as? [String: Any],
          let liste = d["Output"] as? [String: Any] else { return [] }
    return liste.compactMap { ecid, v in
        guard let v = v as? [String: Any] else { return nil }
        return Appareil(ecid: ecid, type: v["deviceType"] as? String ?? "?")
    }.sorted { $0.ecid < $1.ecid }
}

/// cfgutil écrit les accents en `\U00e9` dans sa progression.
func decoderUnicode(_ s: String) -> String {
    s.replacing(#/\\U([0-9a-fA-F]{4})/#) { m in
        UInt32(m.1, radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(m.0)
    }
}

/// Ligne de cfgutil / macvdmtool rendue lisible pour le journal ; nil = bruit technique à ne pas afficher.
func ligneLisible(_ brute: String) -> String? {
    let l = decoderUnicode(brute)
        .replacing(#/^\d+:\d+: execution error: /#, with: "")  // préfixe ajouté par osascript
        .trimmingCharacters(in: CharacterSet(charactersIn: "{}();").union(.whitespaces))
    if l.isEmpty || l.firstMatch(of: #/^(Devices|Type|Progress|Step) =/#) != nil
        || l.wholeMatch(of: #/0x[0-9A-Fa-f]+|\d+/#) != nil { return nil }
    if let m = l.wholeMatch(of: #/(.+?) \[\d+/\d+\] (\d+)%/#) { return "\(m.1) — \(m.2) %" }
    return l
}

func diagnosticDFU(_ s: String) -> String {
    if s.contains("-128") || s.localizedCaseInsensitiveContains("cancel") {
        return L("Mot de passe administrateur annulé : il est obligatoire pour envoyer la commande DFU.",
                 "Administrator password cancelled: it is required to send the DFU command.")
    }
    if s.contains("No matching devices") {
        return L("Ce Mac ne sait pas envoyer la commande DFU par câble (il faut un Mac Apple silicon).",
                 "This Mac can't send the DFU command over the cable (an Apple silicon Mac is required).")
    }
    if s.contains("VDM") || s.contains("DBMa") || s.contains("Failed") || s.contains("No connection detected") {
        return L("Le Mac cible n'a pas répondu et n'est pas passé en DFU. Débranche et rebranche le câble, vérifie qu'il est sur "
                 + "son port DFU (schéma ci-dessus), puis réessaie. Sinon : DFU manuel.",
                 "The target Mac didn't respond and didn't enter DFU. Unplug and replug the cable, check that it's in its "
                 + "DFU port (diagram above), then try again. Otherwise: manual DFU.")
    }
    return L("La commande est passée mais le Mac cible n'est pas apparu en DFU : vérifie qu'il est sur son port DFU, ou utilise le DFU manuel.",
             "The command was sent but the target Mac didn't show up in DFU: check that it's in its DFU port, or use manual DFU.")
}

/// Seules les lignes d'erreur comptent : la progression contient « Téléchargement du système » même quand tout va bien.
func lignesErreur(_ sortie: String) -> [Substring] {
    sortie.split(whereSeparator: \.isNewline)
        .filter { $0.localizedCaseInsensitiveContains("error") || $0.contains("failed") || $0.contains("Code:") }
}

func erreurReseau(_ s: String) -> Bool {
    ["nsurlerror", "download", "télécharg", "network", "réseau", "internet", "timed out", "offline"].contains(where: s.contains)
}

/// Coupure réseau pendant le téléchargement (étape 1 ou 2 selon les cas) : rien n'est encore écrit sur le Mac cible, on peut relancer.
/// Jamais à partir de l'étape 3, ni à la dernière étape (installation).
func coupurePendantTelechargement(_ sortie: String) -> Bool {
    let s = lignesErreur(sortie).joined(separator: "\n").lowercased()
    guard erreurReseau(s), !s.contains("4042"), !s.contains("transition") else { return false }
    return !decoderUnicode(sortie).matches(of: #/(?:tape|Step)\D(\d+)\D+(\d+)|\[(\d+)\/(\d+)\]/#).contains {
        let n = Int($0.1 ?? $0.3 ?? "") ?? 0
        return n > 2 || n == Int($0.2 ?? $0.4 ?? "")
    }
}

/// Codes de curl dus au réseau (DNS, connexion, transfert coupé ou figé, TLS, HTTP/2) : reprendre a un sens. Pas les autres (HTTP 404, disque plein…).
let coupuresCurl: Set<Int32> = [5, 6, 7, 16, 18, 28, 35, 52, 55, 56, 92]

// shortcut: classement par mots-clés des lignes d'erreur de cfgutil ; à affiner avec les vrais messages vus dans le journal.
func diagnosticRestauration(_ sortie: String) -> String {
    let erreurs = lignesErreur(sortie)
    let s = erreurs.joined(separator: "\n").lowercased()
    if s.contains("4042") || s.contains("transition") {
        return L("Le Mac cible a redémarré en fin de restauration mais n'est pas réapparu sur le câble (erreur 4042). "
                 + "Cause fréquente : ce Mac s'est verrouillé et a bloqué le « nouvel accessoire », ou le câble a décroché. "
                 + "Remets le Mac cible en DFU et relance en gardant ce Mac déverrouillé. Si ça recommence, le SSD du Mac cible peut être en cause.",
                 "The target Mac restarted at the end of the restore but didn't come back on the cable (error 4042). "
                 + "Common cause: this Mac locked and blocked the \"new accessory\", or the cable came loose. "
                 + "Put the target Mac back in DFU and try again with this Mac unlocked. If it happens again, the target Mac's SSD may be at fault.")
    }
    let relance = L(" Le Mac cible reste en DFU, rien n'est cassé : relance.", " The target Mac stays in DFU, nothing is broken: try again.")
    if erreurReseau(s) {
        return L("Problème de téléchargement de macOS : vérifie la connexion Internet.", "macOS download problem: check the internet connection.") + relance
    }
    if ["space", "espace"].contains(where: s.contains) {
        return L("Plus assez d'espace disque sur ce Mac pour l'image macOS (environ 25 Go).", "Not enough disk space on this Mac for the macOS image (about 25 GB).") + relance
    }
    if ["no devices", "not found", "disconnect", "déconnect", "introuvable"].contains(where: s.contains) {
        return L("Le Mac cible s'est déconnecté pendant la restauration : vérifie le câble, puis relance.",
                 "The target Mac disconnected during the restore: check the cable, then try again.")
    }
    return L("La restauration a échoué : ", "The restore failed: ") + (erreurs.first.map(String.init) ?? derniereLigne(sortie)) + relance
        + L(" Si ça recommence, change de câble.", " If it happens again, try another cable.")
}

func derniereLigne(_ s: String) -> String {
    s.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? L("(aucun message)", "(no message)")
}

/// Lance une commande ; chaque ligne (stdout + stderr) part à `ligne`. Renvoie le code de sortie et toute la sortie.
/// Annuler la tâche appelante arrête la commande.
func lancer(_ chemin: String, _ args: [String], ligne: @escaping (String) -> Void = { _ in }) async -> (Int32, String) {
    let p = Process()
    return await withTaskCancellationHandler { await Task.detached {
        let tuyau = Pipe()
        p.executableURL = URL(fileURLWithPath: chemin)
        p.arguments = args
        p.standardOutput = tuyau
        p.standardError = tuyau
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        var tout = "", tampon = Data()
        func vider(_ morceau: Data.SubSequence) {
            let l = String(decoding: morceau, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !l.isEmpty { tout += l + "\n"; ligne(l) }
        }
        while case let d = tuyau.fileHandleForReading.availableData, !d.isEmpty {
            tampon.append(d)
            while let i = tampon.firstIndex(where: { $0 == 10 || $0 == 13 }) {  // \n ou \r (barres de progression)
                vider(tampon[..<i])
                tampon.removeSubrange(...i)
            }
        }
        vider(tampon[...])
        p.waitUntilExit()
        return (p.terminationStatus, tout)
    }.value } onCancel: { if p.isRunning { p.terminate() } }
}

// MARK: - Actions

@MainActor final class Controleur: ObservableObject {
    @Published var macs: [Appareil] = []  // Mac en DFU
    @Published var tache: String? { didSet { appOccupee = tache != nil } }  // étape en cours ; nil = rien en cours
    @Published var erreur: String?
    @Published var succes: String?
    @Published var progression: Double? { didSet { if progression != oldValue { palierDepuis = Date() } } }  // 0…1 pendant la restauration
    @Published var etapeRestauration = "" { didSet { if etapeRestauration != oldValue { palierDepuis = Date() } } }
    @Published var palierDepuis = Date()  // dernier changement d'étape ou de pourcentage
    @Published var journal: [String] = []
    @Published var internet: Bool?        // nil = vérification en cours
    @Published var disqueLibre: Int64 = 0
    @Published var sansMotDePasse: Bool?
    @Published var cibleReliee: Bool?     // un Mac est branché sur un port USB-C de ce Mac ; nil = pas encore lu
    var portDuMac: String?                // dernier port où un Mac a été vu
    var ignorerCfgutilJusqua = Date.distantPast
    var enReset = false
    let configurator = FileManager.default.isExecutableFile(atPath: cfgutil)

    func appleJoignable() async -> Bool {
        await lancer("/usr/bin/curl", ["-s", "-o", "/dev/null", "--max-time", "10", "https://updates.cdn-apple.com"]).0 == 0
    }

    /// Après une coupure (Wi-Fi, changement de VPN) : attend le retour des serveurs Apple, 5 min max. false = pas revenu, ou annulé.
    func attendreInternet() async -> Bool {
        etapeRestauration = L("Connexion perdue : reprise automatique…", "Connection lost: resuming automatically…")
        log(etapeRestauration)
        let limite = Date().addingTimeInterval(300)
        while Date() < limite {
            try? await Task.sleep(for: .seconds(5))  // laisse au VPN le temps de s'établir
            if Task.isCancelled { return false }
            if await appleJoignable() { return true }
        }
        return false
    }

    func verifierTout() async {
        internet = nil; sansMotDePasse = nil
        disqueLibre = espaceLibre()
        internet = await appleJoignable()
        sansMotDePasse = await lancer("/usr/bin/sudo", ["-n", "-l", vdmInstalle]).0 == 0
            && FileManager.default.contentsEqual(atPath: vdmInstalle, andPath: vdmtool)  // à refaire après une recompilation
    }

    /// Un seul mot de passe : copie macvdmtool en root et ajoute une règle sudo limitée à cet outil.
    func autoriserUneFois() async {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return }
        let utilisateur = NSUserName()
        guard utilisateur.wholeMatch(of: #/[A-Za-z0-9._-]+/#) != nil else {
            erreur = L("Nom d'utilisateur inattendu (\(utilisateur)) : autorisation non installée.", "Unexpected user name (\(utilisateur)): authorization not installed.")
            return
        }
        let script = """
            set -e
            D=/usr/local/libexec/dfureset
            mkdir -p "$D"; chown root:wheel "$D"; chmod 755 "$D"
            install -m 755 -o root -g wheel "$1" "$D/macvdmtool"
            T=/etc/sudoers.d/.dfureset.tmp
            printf '%s\\n' 'Defaults!/usr/local/libexec/dfureset/macvdmtool env_keep += "MACVDMTOOL_RID"' \
              "$2 ALL=(root) NOPASSWD: /usr/local/libexec/dfureset/macvdmtool" > "$T"
            chmod 440 "$T"; visudo -cf "$T"; mv "$T" /etc/sudoers.d/dfureset
            """
        let (code, sortie) = await lancer("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script \"/bin/sh -c \" & quoted form of item 1 of argv & \" sh \" & quoted form of item 2 of argv & \" \" & quoted form of item 3 of argv with administrator privileges",
            "-e", "end run", script, vdmtool, utilisateur,
        ])
        log(code == 0 ? L("Autorisation installée : le DFU ne demandera plus de mot de passe.", "Authorization installed: DFU no longer needs a password.")
            : L("Erreur : l'autorisation n'a pas pu être installée. ", "Error: the authorization couldn't be installed. ") + derniereLigne(sortie))
        await verifierTout()
    }

    func log(_ l: String) {
        journal.append(Date().formatted(date: .omitted, time: .standard) + " " + l)
        if journal.count > 500 { journal.removeFirst(journal.count - 500) }
    }

    func versPrincipal(_ f: @escaping @MainActor (Controleur, String) -> Void) -> (String) -> Void {
        { l in DispatchQueue.main.async { MainActor.assumeIsolated { f(self, l) } } }
    }

    func rafraichir() async {
        // Lecture seule de l'état des ports (sans le reste de l'arbre ioreg, beaucoup plus lourd).
        let ports = portsUSB(await lancer("/usr/sbin/ioreg", ["-l", "-w0", "-r", "-c", "AppleHPMInterfaceType10"]).1)
        cibleReliee = ports.contains { $0.actif && $0.mac }
        if let p = ports.first(where: { $0.actif && $0.mac }) { portDuMac = p.nom }
        // Câble retiré du port du Mac : le port le voit tout de suite, cfgutil liste encore le Mac quelques secondes.
        // shortcut: délai fixe de 5 s ; à remplacer par un suivi de la déconnexion USB si 5 s ne suffisent pas.
        if !enReset, let n = portDuMac, !ports.contains(where: { $0.nom == n && $0.actif }) {
            portDuMac = nil; macs = []; ignorerCfgutilJusqua = Date().addingTimeInterval(5)
        }
        if configurator && !enReset && Date() >= ignorerCfgutilJusqua { await lireMacs() }  // pas de cfgutil pendant qu'il restaure
    }

    func lireMacs() async {
        macs = appareilsCfgutil(await lancer(cfgutil, ["--format", "JSON", "list"]).1).filter(\.estMac)
    }

    func etape(_ t: String) {
        tache = t
        log(t)
    }

    func fin(_ ok: Bool, _ message: String) {
        tache = nil
        enReset = false
        progression = nil
        succes = ok ? message : nil
        erreur = ok ? nil : message
        log((ok ? "" : L("Erreur : ", "Error: ")) + message)
        NSSound(named: ok ? "Glass" : "Basso")?.play()
        NSApp.requestUserAttention(.informationalRequest)
    }

    func mettreEnDFU() async {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return }
        erreur = nil; succes = nil
        etape(L("Recherche du Mac cible…", "Looking for the target Mac…"))
        await lireMacs()
        if !macs.isEmpty { return fin(true, L("Le Mac cible est déjà en DFU.", "The target Mac is already in DFU.")) }
        guard let (code, sortie) = await envoyerVDM("dfu") else { return }
        if sortie.contains("-128") { return fin(false, diagnosticDFU(sortie)) }
        // Hôtes M4/M5 : la réponse peut manquer alors que la commande est passée, on juge donc à l'effet.
        etape(L("Attente du Mac cible en DFU (1 min max). Si macOS demande d'autoriser l'accessoire, clique « Autoriser ».",
                 "Waiting for the target Mac in DFU (1 min max). If macOS asks to allow the accessory, click Allow."))
        for _ in 0..<20 {
            await lireMacs()
            if let mac = macs.first { return fin(true, L("Mac cible en DFU (\(mac.nom)).", "Target Mac in DFU (\(mac.nom)).")) }
            try? await Task.sleep(for: .seconds(3))
        }
        fin(false, code == 0 ? diagnosticDFU("") : diagnosticDFU(sortie))
    }

    /// Envoie une commande macvdmtool (« dfu » ou « reboot ») sur chaque port USB-C branché.
    /// nil = rien n'a été envoyé (fin() a déjà affiché l'erreur).
    func envoyerVDM(_ commande: String) async -> (Int32, String)? {
        guard FileManager.default.isExecutableFile(atPath: vdmtool) else {
            fin(false, L("macvdmtool est absent de l'app : relance ./build.sh.", "macvdmtool is missing from the app: run ./build.sh again."))
            return nil
        }
        let ports = candidatsDFU(portsUSB(await lancer("/usr/sbin/ioreg", ["-l", "-w0"]).1))
        guard !ports.isEmpty else {
            fin(false, L("Aucun câble détecté : relie le port DFU du Mac cible à ce Mac avec un câble USB-C de données (USB 3 / Thunderbolt), sans hub.",
                         "No cable detected: connect the target Mac's DFU port to this Mac with a USB-C data cable (USB 3 / Thunderbolt), no hub."))
            return nil
        }
        log(L("Ports branchés : ", "Connected ports: ") + ports.map { "\($0.nom) (\($0.transports.joined(separator: ", ")))" }.joined(separator: ", "))
        var (code, sortie): (Int32, String) = (0, "")
        if sansMotDePasse == true {
            etape(L("Envoi de la commande au Mac cible…", "Sending the command to the target Mac…"))
            for rid in ports.compactMap(\.rid) {
                log("  Port RID \(rid)")
                let r = await lancer("/usr/bin/sudo", ["-n", "MACVDMTOOL_RID=\(rid)", vdmInstalle, commande],
                                     ligne: versJournalLisible)
                code = r.0; sortie += r.1
            }
        } else {
            etape(L("Envoi de la commande au Mac cible : saisis ton mot de passe administrateur…", "Sending the command to the target Mac: enter your administrator password…"))
            let rids = ports.compactMap(\.rid).map(String.init).joined(separator: " ")  // uniquement des chiffres
            (code, sortie) = await lancer("/usr/bin/osascript", [
                "-e", "on run argv",
                "-e", "do shell script \"for r in \" & item 2 of argv & \"; do echo \\\"Port RID $r\\\"; MACVDMTOOL_RID=$r \" & (quoted form of item 1 of argv) & \" \" & (quoted form of item 3 of argv) & \"; done 2>&1\" with administrator privileges",
                "-e", "end run", vdmtool, rids, commande,
            ], ligne: versJournalLisible)
        }
        return (code, sortie)
    }

    /// Fait quitter le DFU au Mac cible (redémarrage normal), sans rien effacer.
    func redemarrer() async {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return }
        erreur = nil; succes = nil
        guard let (_, sortie) = await envoyerVDM("reboot") else { return }
        if sortie.contains("-128") { return fin(false, diagnosticDFU(sortie)) }
        etape(L("Attente du redémarrage du Mac cible…", "Waiting for the target Mac to restart…"))
        for _ in 0..<10 {
            await lireMacs()
            if macs.isEmpty { return fin(true, L("Le Mac cible a quitté le DFU et redémarre.", "The target Mac left DFU and is restarting.")) }
            try? await Task.sleep(for: .seconds(3))
        }
        fin(false, L("Le Mac cible est resté en DFU : maintiens son bouton d'alimentation 10 s pour l'éteindre, puis rallume-le.",
                     "The target Mac stayed in DFU: hold its power button for 10 s to turn it off, then turn it back on."))
    }

    func ligneRestauration(_ l: String) {
        if let m = l.firstMatch(of: #/Progress = "?([0-9.eE-]+)/#) { progression = Double(m.1) }
        guard let x = ligneLisible(l) else { return }
        if let m = x.wholeMatch(of: #/(.+) — (\d+) %/#) {
            etapeRestauration = String(m.1)
            progression = Double(m.2).map { $0 / 100 }
        }
        log("  " + x)
    }

    var versJournalLisible: (String) -> Void {
        versPrincipal { c, l in if let x = ligneLisible(l) { c.log("  " + x) } }
    }

    /// Efface et restaure (`restore`, avec l'IPSW choisi ou la dernière version), ou répare sans effacer (`revive`, toujours la dernière version).
    func restaurer(modele nomModele: String, reparer: Bool = false, ipsw: URL? = nil) async {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return }
        erreur = nil; succes = nil
        etape(L("Vérifications : Mac cible, Internet, espace disque…", "Checking: target Mac, internet, disk space…"))
        await lireMacs()
        guard macs.count == 1, let mac = macs.first else {
            return fin(false, L("Il faut exactement un Mac en DFU (trouvé : \(macs.count)).", "Exactly one Mac must be in DFU (found: \(macs.count))."))
        }
        guard correspond(mac.type, nomModele) else {
            return fin(false, L("Le Mac en DFU est un \(mac.nom), pas un \(nomModele) : rien n'a été fait.", "The Mac in DFU is a \(mac.nom), not a \(nomModele): nothing was done."))
        }
        let ipsw = reparer ? nil : ipsw
        // Même avec un IPSW local, Apple doit signer l'installation en ligne.
        guard await appleJoignable() else {
            return fin(false, L("Pas d'accès aux serveurs Apple (updates.cdn-apple.com) : vérifie la connexion Internet, sinon macOS ne pourra pas être installé.",
                                "No access to Apple servers (updates.cdn-apple.com): check the internet connection, otherwise macOS can't be installed."))
        }
        let libre = espaceLibre()
        // shortcut: avec un IPSW local, on suppose qu'il n'y a rien à télécharger ; à revoir si cfgutil manque d'espace dans ce cas.
        guard ipsw != nil || libre >= 25_000_000_000 else {
            return fin(false, L("Espace disque insuffisant : \(libre / 1_000_000_000) Go libres, il en faut environ 25 pour l'image macOS.",
                                "Not enough disk space: \(libre / 1_000_000_000) GB free, about 25 GB are needed for the macOS image."))
        }
        enReset = true
        etapeRestauration = L("Préparation…", "Preparing…")
        progression = 0
        etape(reparer
              ? L("Réparation du Mac cible (\(mac.nom)) : jusqu'à 1 h, ne débranche rien et ne ferme pas ce Mac.", "Reviving the target Mac (\(mac.nom)): up to 1 h, don't unplug anything and don't close this Mac.")
              : L("Restauration du Mac cible (\(mac.nom)) : 30 à 90 min, ne débranche rien et ne ferme pas ce Mac.", "Restoring the target Mac (\(mac.nom)): 30 to 90 min, don't unplug anything and don't close this Mac."))
        if let ipsw { log(L("Image macOS : ", "macOS image: ") + ipsw.path) }
        // Ni veille ni verrouillage : verrouillé, ce Mac bloque le Mac cible quand il redémarre (« nouvel accessoire », erreur 4042).
        let activite = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated], reason: "Restauration DFU")
        var code: Int32 = 0, sortie = ""
        for essai in 1...5 {
            (code, sortie) = await lancer(cfgutil, ["-e", mac.ecid, "--progress", reparer ? "revive" : "restore"] + (ipsw.map { ["-I", $0.path] } ?? []),
                                          ligne: versPrincipal { c, l in c.ligneRestauration(l) })
            guard code != 0, essai < 5, coupurePendantTelechargement(sortie), await attendreInternet() else { break }
            await lireMacs()
            guard macs == [mac] else { break }  // le Mac cible n'est plus en DFU, ou un autre est apparu
        }
        ProcessInfo.processInfo.endActivity(activite)
        if code == 0 {
            fin(true, reparer ? L("Réparation terminée : le Mac cible redémarre, ses données sont intactes.",
                                  "Revive complete: the target Mac is restarting, its data is intact.")
                : L("Réinitialisation terminée : le Mac cible redémarre.", "Reset complete: the target Mac is restarting."))
        } else {
            fin(false, diagnosticRestauration(sortie))
        }
    }

    /// Télécharge l'IPSW dans Téléchargements, en reprenant un téléchargement interrompu. nil = annulé ou échec (déjà affiché).
    func telecharger(_ v: VersionIPSW) async -> URL? {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return nil }
        erreur = nil; succes = nil
        let dest = v.fichier
        if tailleFichier(dest) == v.taille {
            log(L("macOS \(v.version) déjà téléchargé : ", "macOS \(v.version) already downloaded: ") + dest.path)
            return dest
        }
        guard espaceLibre() + tailleFichier(dest) > v.taille + 2_000_000_000 else {
            fin(false, L("Espace disque insuffisant pour macOS \(v.version) (\(v.taille / 1_000_000_000) Go).",
                         "Not enough disk space for macOS \(v.version) (\(v.taille / 1_000_000_000) GB)."))
            return nil
        }
        etape(L("Téléchargement de macOS \(v.version) (\(v.taille / 1_000_000_000) Go) dans Téléchargements…",
                "Downloading macOS \(v.version) (\(v.taille / 1_000_000_000) GB) to Downloads…"))
        etapeRestauration = L("Téléchargement de macOS \(v.version)", "Downloading macOS \(v.version)")
        progression = 0
        // La taille du fichier sur le disque donne la progression, même quand curl reprend un téléchargement.
        let suivi = Task {
            while !Task.isCancelled {
                progression = Double(tailleFichier(dest)) / Double(v.taille)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        var code: Int32 = 0, sortie = "", echecs = 0
        while !Task.isCancelled {
            let avant = tailleFichier(dest)
            // Un changement de VPN peut figer la connexion sans la couper : 30 s sans données = coupure.
            (code, sortie) = await lancer("/usr/bin/curl", ["-fsSL", "--connect-timeout", "15", "--speed-limit", "1", "--speed-time", "30",
                                                            "-C", "-", "-o", dest.path, v.url.absoluteString])
            echecs = tailleFichier(dest) > avant ? 0 : echecs + 1
            guard coupuresCurl.contains(code), echecs < 5, !Task.isCancelled, await attendreInternet() else { break }
            etapeRestauration = L("Téléchargement de macOS \(v.version)", "Downloading macOS \(v.version)")
        }
        suivi.cancel()
        if Task.isCancelled {
            tache = nil; progression = nil
            log(L("Téléchargement annulé : il reprendra là où il s'est arrêté.", "Download cancelled: it will resume where it stopped."))
            return nil
        }
        guard code == 0, tailleFichier(dest) == v.taille else {
            fin(false, L("Téléchargement de macOS \(v.version) impossible : ", "Couldn't download macOS \(v.version): ")
                + (code == 0 ? L("fichier incomplet.", "incomplete file.") : derniereLigne(sortie)))
            return nil
        }
        fin(true, L("macOS \(v.version) téléchargé.", "macOS \(v.version) downloaded."))
        return dest
    }
}

// MARK: - Interface

/// Icônes .icns de CoreTypes (sous-bundles compris), indexées par nom. Les numéros de sous-bundle changent selon macOS.
let imagesSysteme: [String: URL] = {
    var r: [String: URL] = [:]
    let racine = URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle")
    for case let u as URL in FileManager.default.enumerator(at: racine, includingPropertiesForKeys: nil) ?? .init()
    where u.pathExtension == "icns" {
        r[u.deletingPathExtension().lastPathComponent] = u
    }
    return r
}()

struct ImageMac: View {
    let modele: ModeleMac

    var body: some View {
        if let url = imagesSysteme[modele.image], let img = NSImage(contentsOf: url) {
            Image(nsImage: img).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            Image(systemName: modele.symbole).font(.title2).accessibilityHidden(true)
        }
    }
}

/// Logo GitHub (Octicons « mark-github », licence MIT), en modèle pour suivre le thème.
let logoGitHub: NSImage? = {
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><path d="M6.766 11.328c-2.063-.25-3.516-1.734-3.516-3.656 0-.781.281-1.625.75-2.188-.203-.515-.172-1.609.063-2.062.625-.078 1.468.25 1.968.703.594-.187 1.219-.281 1.985-.281.765 0 1.39.094 1.953.265.484-.437 1.344-.765 1.969-.687.218.422.25 1.515.046 2.047.5.593.766 1.39.766 2.203 0 1.922-1.453 3.375-3.547 3.64.531.344.89 1.094.89 1.954v1.625c0 .468.391.734.86.547C13.781 14.359 16 11.53 16 8.03 16 3.61 12.406 0 7.984 0 3.563 0 0 3.61 0 8.031a7.88 7.88 0 0 0 5.172 7.422c.422.156.828-.125.828-.547v-1.25c-.219.094-.5.156-.75.156-1.031 0-1.64-.562-2.078-1.609-.172-.422-.36-.672-.719-.719-.187-.015-.25-.093-.25-.187 0-.188.313-.328.625-.328.453 0 .844.281 1.25.86.313.452.64.655 1.031.655s.641-.14 1-.5c.266-.265.47-.5.657-.656"/></svg>"#
    let image = NSImage(data: Data(svg.utf8))
    image?.isTemplate = true
    return image
}()

struct APropos: View {
    @State var maj = EtatMiseAJour.verification
    @State var verifie = false  // « Vérifié » affiché un instant après une vérification manuelle
    @State var installation = false
    @State var erreurInstallation: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            Text("DFU Reset").font(.title2.bold())
            Text("Version \(versionApp)").foregroundStyle(.secondary)
            Divider()
            Text(L("Développé par Maxime Giquel", "Developed by Maxime Giquel")).multilineTextAlignment(.center)
            Link(destination: URL(string: "mailto:dfu-reset@gnrs.ca")!) { Label("dfu-reset@gnrs.ca", systemImage: "envelope") }
            Link(destination: URL(string: "https://github.com/\(depotGitHub)")!) {
                Label {
                    Text("github.com/\(depotGitHub)")
                } icon: {
                    if let logoGitHub { Image(nsImage: logoGitHub).resizable().scaledToFit().frame(width: 13, height: 13) }
                    else { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                }
            }
            Divider()
            Group {
                switch maj {
                case .verification:
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Recherche de mises à jour…", "Checking for updates…")) }
                case .aJour where verifie:
                    Label(L("Vérifié", "Checked"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .aJour:
                    HStack(spacing: 8) {
                        Label(L("À jour", "Up to date"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        boutonVerifier
                    }
                case let .nouvelle(tag, page, dmg):
                    VStack(spacing: 6) {
                        Label(L("Nouvelle version \(tag) disponible", "New version \(tag) available"), systemImage: "arrow.down.circle.fill").foregroundStyle(.orange)
                        if installation {
                            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Installation…", "Installing…")) }
                        } else if let dmg, erreurInstallation == nil {
                            Button(L("Installer et relancer", "Install and relaunch")) {
                                if appOccupee || apercu {
                                    erreurInstallation = L("Attends la fin de la restauration en cours.", "Wait for the current restore to finish.")
                                    return
                                }
                                installation = true
                                Task { erreurInstallation = await installerMiseAJour(dmg); installation = false }
                            }
                        }
                        if let erreurInstallation { Text(erreurInstallation).foregroundStyle(.secondary) }
                        if dmg == nil || erreurInstallation != nil { Link(L("Télécharger", "Download"), destination: page) }
                    }
                case let .erreur(message):
                    VStack(spacing: 6) { Text(message).foregroundStyle(.secondary); boutonVerifier }
                }
            }
            .font(.callout).multilineTextAlignment(.center)
            .id(cleEtat)
            .transition(.blurReplace)
        }
        .padding(20)
        .frame(width: 290)
        .task { maj = await verifierMiseAJour() }
    }

    /// Change à chaque état affiché, pour la transition floue.
    var cleEtat: String {
        switch maj {
        case .verification: "verification"
        case .aJour: verifie ? "verifie" : "ajour"
        case .nouvelle: "nouvelle"
        case .erreur: "erreur"
        }
    }

    /// Vérification manuelle : « Vérification… » au moins 1 s (sinon invisible), puis « Vérifié » un instant si c'est à jour.
    func verifierMaintenant() async {
        withAnimation(.easeInOut(duration: 0.3)) { maj = .verification }
        async let resultat = verifierMiseAJour()
        try? await Task.sleep(for: .seconds(1))
        let r = await resultat
        guard case .aJour = r else { return withAnimation(.easeInOut(duration: 0.3)) { maj = r } }
        withAnimation(.easeInOut(duration: 0.3)) { verifie = true; maj = .aJour }
        try? await Task.sleep(for: .seconds(1.5))
        withAnimation(.easeInOut(duration: 0.3)) { verifie = false }
    }

    var boutonVerifier: some View {
        Button {
            Task { await verifierMaintenant() }
        } label: { Image(systemName: "arrow.clockwise") }
            .buttonStyle(.borderless)
            .help(L("Rechercher les mises à jour", "Check for updates"))
    }
}

/// Face du Mac où se trouve le port DFU, dessinée à l'échelle (mm) d'après les illustrations d'Apple (support.apple.com/120694),
/// qu'on ne peut pas embarquer. Portable : vue rapprochée de l'arrière du côté gauche, comme chez Apple.
struct SchemaPorts: View {
    let modele: ModeleMac
    @Environment(\.colorScheme) var theme

    static let largeur: CGFloat = 340
    let k: CGFloat = 3.4  // points par mm : 100 mm de tranche visibles

    var aluminium: LinearGradient {
        LinearGradient(colors: theme == .dark ? [Color(white: 0.46), Color(white: 0.36)] : [Color(white: 0.91), Color(white: 0.84)],
                       startPoint: .top, endPoint: .bottom)
    }
    var arete: Color { theme == .dark ? Color(white: 0.58) : Color(white: 0.70) }
    var portsVerticaux: Bool { modele.nom == "iMac" || modele.image == "com.apple.macpro-2019" }
    var hauteur: CGFloat { modele.estPortable ? (modele.nom.hasPrefix("MacBook Pro") ? 10.5 : 8.5) * k : 60 }

    /// Taille (mm) de l'ouverture, à plat.
    func taille(_ c: Connecteur) -> CGSize {
        switch c {
        case .usbc: CGSize(width: 8.6, height: 3.0)
        case .magsafe: CGSize(width: 18.2, height: 3.5)
        case .jack: CGSize(width: 4.2, height: 4.2)
        case .bouton: CGSize(width: 12, height: 12)
        }
    }

    /// Centre de chaque port (points depuis le bord gauche de la vue).
    /// Portable : écarts mesurés sur le MacBook Pro d'Apple (arrière→MagSafe 28,7 mm, MagSafe→USB-C 19, USB-C→USB-C 15,5,
    /// USB-C→prise casque 13,3) ; sans MagSafe, premier USB-C à 20 mm. Bureau : groupe centré, écart 14,6 mm (iMac d'Apple).
    var centres: [CGFloat] {
        var mm: [Double] = []
        for (i, c) in modele.ports.enumerated() {
            guard let prec = i > 0 ? modele.ports[i - 1] : nil, let x = mm.last else {
                mm.append(modele.estPortable ? (c == .magsafe ? 28.7 : 20) : 0); continue
            }
            switch (prec, c) {
            case (.magsafe, _): mm.append(x + 19)
            case (_, .jack): mm.append(x + 13.3)
            case (.bouton, _): mm.append(x + 28)
            default: mm.append(x + (modele.estPortable && modele.ports.contains(.magsafe) ? 15.5 : 14.6))
            }
        }
        if modele.estPortable { return mm.map { 6 + $0 * k } }
        let decalage = (Self.largeur - (mm.last ?? 0) * k) / 2
        return mm.map { decalage + $0 * k }
    }

    var body: some View {
        let xs = centres
        VStack(spacing: 6) {
            Text(modele.vue.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                boitier
                ForEach(modele.ports.indices, id: \.self) { i in
                    port(modele.ports[i], dfu: i == modele.dfu)
                        .rotationEffect(.degrees(portsVerticaux && modele.ports[i] != .bouton ? 90 : 0))
                        .position(x: xs[i], y: hauteur / 2)
                }
            }
            .frame(width: Self.largeur, height: hauteur)
            .padding(.top, 8)  // place pour l'anneau DFU
            ZStack {
                VStack(spacing: 1) {
                    Image(systemName: "arrowtriangle.up.fill").font(.system(size: 7))
                    Text("DFU").font(.caption2.bold())
                }
                .foregroundStyle(Color.accentColor).fixedSize()
                .position(x: xs[modele.dfu], y: 12)
            }
            .frame(width: Self.largeur, height: 24)
            if !modele.reperes.0.isEmpty {
                HStack { Text(modele.reperes.0); Spacer(); Text(modele.reperes.1) }
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .frame(width: Self.largeur)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(modele.consigne)
    }

    /// Portable : tranche coupée à droite (elle continue vers l'avant) ; bureau : la face entière.
    @ViewBuilder var boitier: some View {
        if modele.estPortable {
            UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: hauteur * 0.4)
                .fill(aluminium)
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: hauteur * 0.4).strokeBorder(arete, lineWidth: 1))
                .frame(width: Self.largeur + 20, height: hauteur)
                .frame(width: Self.largeur, alignment: .leading).clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
        } else {
            RoundedRectangle(cornerRadius: 12).fill(aluminium)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(arete, lineWidth: 1))
        }
    }

    @ViewBuilder func port(_ c: Connecteur, dfu: Bool) -> some View {
        let t = taille(c), l = t.width * k, h = t.height * k
        Group {
            switch c {
            case .usbc:
                RoundedRectangle(cornerRadius: h / 2).fill(Color(white: 0.12))
                    .overlay(RoundedRectangle(cornerRadius: h / 2).fill(Color(white: 0.04)).padding(2))
                    .overlay(Capsule().fill(Color(white: 0.62)).frame(width: l * 0.6, height: 1.3))  // languette
            case .magsafe:
                Capsule().fill(theme == .dark ? Color(white: 0.30) : Color(white: 0.78))
                    .overlay(Capsule().strokeBorder(arete, lineWidth: 1))
                    .overlay(
                        Capsule().fill(Color(white: 0.16)).frame(width: l * 0.65, height: h * 0.45)
                            .overlay(HStack(spacing: l * 0.07) { ForEach(0..<5, id: \.self) { _ in Circle().fill(.white).frame(width: 2.6, height: 2.6) } })
                    )
            case .jack:
                Circle().fill(Color(white: 0.12)).overlay(Circle().strokeBorder(Color(white: 0.6), lineWidth: 1).padding(-1.5))
            case .bouton:
                Circle().fill(aluminium).overlay(Circle().strokeBorder(arete, lineWidth: 1))
                    .overlay(Image(systemName: "power").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(white: 0.2)))
            }
        }
        .frame(width: l, height: h)
        .overlay {
            if dfu {  // anneau bleu, comme sur les illustrations d'Apple
                RoundedRectangle(cornerRadius: h / 2 + 6).strokeBorder(.white, lineWidth: 2).padding(-5)
                    .overlay(RoundedRectangle(cornerRadius: h / 2 + 8).strokeBorder(Color.accentColor, lineWidth: 3).padding(-8))
            }
        }
    }
}

/// Une ligne de « Avant de commencer ».
struct Verif: Identifiable {
    let id: String
    let ok: Bool?  // nil = vérification en cours
    var avertissement = false  // ⚠️ au lieu de ❌ quand ce n'est pas bloquant
    let icone: String
    let titre: String
    let texte: String  // détail sous le titre
    var aide: String? = nil
    var action: (titre: String, faire: () -> Void)? = nil
}

/// Même mise en forme que les lignes du panneau de choix de macOS (LigneChoix) : icône, titre, détail, état à droite.
struct LigneVerif: View {
    let v: Verif

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: v.icone).font(.title3).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(v.titre).fontWeight(.medium)
                Text(v.texte).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if let a = v.action { Button(a.titre, action: a.faire).controlSize(.small) }
            Group {
                if let ok = v.ok {
                    Image(systemName: ok ? "checkmark.circle.fill" : v.avertissement ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ok ? Color.green : v.avertissement ? Color.orange : Color.red)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 18)
        }
        .padding(.horizontal, 4).padding(.vertical, 4)
        .help(v.aide ?? "")
    }
}

extension View {
    /// Carte façon Réglages Système (fond discret + liseré), commune à toute l'app ; `active` = sélectionnée.
    func carte(active: Bool = false) -> some View {
        background(RoundedRectangle(cornerRadius: 10).fill(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(active ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: active ? 1.5 : 1))
    }
}

/// Une étape numérotée ; la pastille devient une coche verte une fois l'étape faite.
struct Etape<Contenu: View>: View {
    let numero: Int
    let titre: String
    var fait = false
    @ViewBuilder let contenu: Contenu

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: fait ? "checkmark.circle.fill" : "\(numero).circle.fill")
                    .font(.title2).foregroundStyle(fait ? Color.green : Color.accentColor)
                    .frame(width: 24)
                Text(titre).font(.headline)
            }
            contenu.padding(.leading, 34)  // aligné sous le titre
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .carte()
    }
}

/// Une ligne du panneau de choix de macOS : icône, titre, explication, et coche ou flèche (lien externe) à droite.
struct LigneChoix: View {
    let icone: String
    let titre: String
    let detail: String
    var coche = false
    var externe = false
    let action: () -> Void
    @State var survol = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icone).font(.title3).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(titre).fontWeight(.medium)
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 12)
                if coche { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                if externe { Image(systemName: "arrow.up.right").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(survol ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { survol = $0 }
    }
}

/// Une touche de clavier dessinée (symbole, et son nom en dessous).
struct Touche: View {
    let symbole: String
    var nom = ""
    var sf = false  // symbole SF plutôt que caractère

    var body: some View {
        VStack(spacing: 2) {
            if sf { Image(systemName: symbole).font(.system(size: 13, weight: .medium)) }
            else { Text(symbole).font(.system(size: 15, weight: .medium)) }
            if !nom.isEmpty { Text(nom).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
        }
        .frame(minWidth: 46, minHeight: 40)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
            .shadow(color: .black.opacity(0.18), radius: 0.5, y: 1))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))
    }
}

/// Mode d'emploi du DFU à la main, seulement pour le type de Mac choisi.
struct DFUManuel: View {
    let portable: Bool

    func etape(_ n: Int, _ texte: String, @ViewBuilder touches: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "\(n).circle.fill").font(.title3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringKey(texte)).fixedSize(horizontal: false, vertical: true)
                touches()
            }
        }
    }

    func groupe(_ legende: String, @ViewBuilder _ touches: () -> some View) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) { touches() }
            Text(legende).font(.caption2).foregroundStyle(.secondary).fixedSize()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Passer en DFU à la main", "Enter DFU manually")).font(.headline)
                Text(portable ? L("Mac éteint, câble branché sur son port DFU.", "Mac turned off, cable plugged into its DFU port.")
                     : L("Câble branché sur son port DFU.", "Cable plugged into its DFU port.")).font(.callout).foregroundStyle(.secondary)
            }
            if portable {
                etape(1, L("Maintiens ces quatre touches pendant **10 secondes**.", "Hold these four keys for **10 seconds**.")) {
                    HStack(alignment: .top, spacing: 10) {
                        groupe(L("à gauche", "left")) { Touche(symbole: "⌃", nom: "control"); Touche(symbole: "⌥", nom: "option") }
                        Text("+").foregroundStyle(.secondary).padding(.top, 10)
                        groupe(L("à droite", "right")) { Touche(symbole: "⇧", nom: "shift") }
                        Text("+").foregroundStyle(.secondary).padding(.top, 10)
                        groupe(L("alimentation", "power")) { Touche(symbole: "power", sf: true) }
                    }
                }
                etape(2, L("Relâche tout **sauf** le bouton d'alimentation, garde-le encore **10 secondes**.",
                           "Release everything **except** the power button, keep holding it for **10 more seconds**.")) {
                    Touche(symbole: "power", sf: true)
                }
            } else {
                etape(1, L("Débranche le Mac du secteur.", "Unplug the Mac from power."))
                etape(2, L("Maintiens le bouton d'alimentation et rebranche le Mac.", "Hold the power button and plug the Mac back in.")) {
                    Touche(symbole: "power", sf: true)
                }
                etape(3, L("Relâche après **3 secondes**.", "Release after **3 seconds**."))
            }
            Label(L("L'écran reste noir : c'est normal. Le Mac apparaît ici dès qu'il est en DFU.",
                    "The screen stays black: that's normal. The Mac shows up here once it's in DFU."), systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(width: 400)
    }
}

struct Fenetre: View {
    @StateObject var c = Controleur()
    @AppStorage("modele") var modeleID = modeles[1].id
    @AppStorage("journalVisible") var journalVisible = false
    @State var confirmer = false
    @State var confirmerReparation = false
    @State var ipsw: URL?  // nil = dernière version de macOS, téléchargée par Apple Configurator
    @State var derniereVersion: String?  // « 27.2.1 », lu dans le catalogue d'Apple
    @State var choixOuvert = false
    @State var versions: [VersionIPSW]?  // dernière version signée de chaque macOS majeur ; nil = pas encore lue
    @State var versionsEchec = false
    @State var telechargement: Task<Void, Never>?
    @State var choisi = false
    @State var aPropos = false
    @State var majDispo = false
    @State var dfuManuel = false
    @State var verifsOuvertes = false  // popover du détail des vérifications
    @State var pointVerifs = UnitPoint.bottom  // où pointe sa flèche : l'endroit cliqué sur la carte
    @State var tailleCarte = CGSize.zero
    @State var fermeture = Date.distantPast  // dernière fermeture du popover des vérifications

    /// Ouvre le détail des vérifications, ou le referme au second clic.
    func basculerVerifs(_ point: UnitPoint) {
        // Un clic hors du popover le ferme déjà (macOS) avant d'arriver ici : sans ce délai, il le rouvrirait aussitôt.
        guard Date().timeIntervalSince(fermeture) > 0.3 else { return }
        pointVerifs = point
        verifsOuvertes.toggle()
    }

    var modele: ModeleMac { modeles.first { $0.id == modeleID } ?? modeles[1] }
    var occupe: Bool { c.tache != nil }
    /// Le Mac en DFU est bien du modèle choisi (sinon l'effacement est bloqué).
    var bonMac: Bool { c.macs.first.map { correspond($0.type, modele.nom) } ?? true }

    var ecranChoix: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                Text(L("Quel Mac veux-tu réinitialiser ?", "Which Mac do you want to reset?")).font(.title.bold())
            }
            avantDeCommencer
            groupe(L("Portables", "Laptops"), modeles.filter(\.estPortable))
            groupe(L("Mac de bureau", "Desktops"), modeles.filter { !$0.estPortable })
        }
    }

    var verifs: [Verif] { [
        Verif(id: "configurator", ok: c.configurator, icone: "wrench.and.screwdriver", titre: "Apple Configurator",
              texte: c.configurator ? L("Installé", "Installed") : L("Manquant : installe-le depuis l'App Store", "Missing: install it from the App Store")),
        Verif(id: "internet", ok: c.internet, icone: "globe", titre: L("Serveurs Apple", "Apple servers"),
              texte: c.internet == nil ? L("Vérification…", "Checking…") : c.internet == true ? L("Accessibles", "Reachable")
              : L("Inaccessibles : macOS ne pourra pas être téléchargé", "Unreachable: macOS can't be downloaded")),
        Verif(id: "disque", ok: c.disqueLibre >= 25_000_000_000, icone: "internaldrive", titre: L("Espace disque", "Disk space"),
              texte: L("\(c.disqueLibre / 1_000_000_000) Go libres (25 Go nécessaires)", "\(c.disqueLibre / 1_000_000_000) GB free (25 GB needed)")),
        Verif(id: "motDePasse", ok: c.sansMotDePasse, avertissement: true, icone: "key", titre: L("Mot de passe administrateur", "Administrator password"),
              texte: c.sansMotDePasse == true ? L("Plus demandé pour le mode DFU", "No longer needed for DFU mode")
              : L("Demandé à chaque passage en DFU", "Required each time DFU is used"),
              aide: c.sansMotDePasse == false ? L("Installe macvdmtool dans /usr/local/libexec/dfureset et une règle sudo limitée à cet outil",
                      "Installs macvdmtool in /usr/local/libexec/dfureset and a sudo rule limited to this tool") : nil,
              action: c.sansMotDePasse == false ? (L("Autoriser une fois pour toutes", "Authorize once and for all"), { Task { await c.autoriserUneFois() } }) : nil),
        Verif(id: "accessoires", ok: false, avertissement: true, icone: "cable.connector", titre: L("Accessoires USB", "USB accessories"),
              texte: L("Mets « Autoriser les accessoires à se connecter » sur « Automatiquement au déverrouillage »",
                       "Set \"Allow accessories to connect\" to \"Automatically When Unlocked\""),
              aide: L("Sinon macOS peut bloquer le Mac cible quand il redémarre pendant la restauration. Ce réglage reste protégé quand ce Mac est verrouillé, et l'app l'empêche de se verrouiller pendant la restauration. macOS ne laisse pas une app vérifier ce réglage.",
                      "Otherwise macOS may block the target Mac when it restarts during the restore. This setting stays protected while this Mac is locked, and the app keeps it from locking during the restore. macOS doesn't let an app check this setting."),
              // Ancre « Security » : section qui contient ce réglage (PrivacySecurity.searchTerms).
              action: (L("Ouvrir ce réglage", "Open this setting"), {
                  NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security")!)
              })),
        Verif(id: "veille", ok: true, icone: "moon.zzz", titre: L("Veille et verrouillage", "Sleep and lock"),
              texte: L("Bloqués sur ce Mac pendant la restauration", "Blocked on this Mac during the restore")),
    ] }

    func boutonIcone(_ symbole: String, aide: String, couleur: Color = .secondary, texte: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) { Image(systemName: symbole); if let texte { Text(texte) } }.foregroundStyle(couleur)
        }
        .buttonStyle(.borderless).help(aide)
        .onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
    }

    /// Même mise en forme que les groupes « Portables » / « Mac de bureau » : titre seul, puis une carte
    /// dont la première ligne résume l'état, avec les actions en icônes à droite. Le détail s'ouvre dans un popover ;
    /// seuls les problèmes bloquants restent affichés dans la carte (pas pendant une vérification : évite un « 0 Go libres » rouge furtif).
    var avantDeCommencer: some View {
        let enCours = verifs.contains { $0.ok == nil }
        let bloquants = enCours ? [] : verifs.filter { $0.ok == false && !$0.avertissement }
        let erreurs = verifs.filter { $0.ok == false && !$0.avertissement }.count
        let avertissements = verifs.filter { $0.ok == false && $0.avertissement }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("Avant de commencer", "Before you start")).font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    if enCours {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L("Vérification…", "Checking…")) }
                    } else if erreurs > 0 {
                        Label(erreurs == 1 ? L("1 problème à régler", "1 issue to fix") : L("\(erreurs) problèmes à régler", "\(erreurs) issues to fix"), systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    } else {
                        Label(L("Tout est prêt", "All set"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Spacer()
                    if avertissements > 0 {
                        boutonIcone("exclamationmark.triangle.fill", aide: L("Afficher les avertissements", "Show warnings"),
                                    couleur: .orange, texte: "\(avertissements)") { basculerVerifs(UnitPoint(x: 0.95, y: 0.5)) }
                    }
                    boutonIcone("arrow.clockwise", aide: L("Revérifier", "Check again")) { Task { await c.verifierTout() } }
                }
                .font(.callout)
                if !bloquants.isEmpty {
                    Divider()
                    ForEach(bloquants) { LigneVerif(v: $0) }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .carte()
            .background(GeometryReader { g in
                Color.clear.onAppear { tailleCarte = g.size }.onChange(of: g.size) { tailleCarte = g.size }
            })
            // Un clic n'importe où sur la carte ouvre le détail, la flèche du popover à l'endroit du clic.
            .contentShape(Rectangle())
            .onTapGesture { p in
                basculerVerifs(UnitPoint(x: p.x / max(tailleCarte.width, 1), y: p.y / max(tailleCarte.height, 1)))
            }
            .onChange(of: verifsOuvertes) { if !verifsOuvertes { fermeture = Date() } }
            .help(L("Afficher toutes les vérifications", "Show all checks"))
            .popover(isPresented: $verifsOuvertes, attachmentAnchor: .point(pointVerifs), arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) { ForEach(verifs) { LigneVerif(v: $0) } }
                    .padding(10)
                    .frame(width: 560)
            }
        }
    }

    func groupe(_ titre: String, _ liste: [ModeleMac]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titre).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(liste) { m in
                    Button { modeleID = m.id; choisi = true } label: {
                        HStack(spacing: 10) {
                            ImageMac(modele: m).frame(width: 56, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.nom).fontWeight(.medium).lineLimit(1)
                                Text(m.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .carte(active: m.id == modeleID)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Barre du bas, séparée comme la barre de titre.
    var piedDePage: some View {
        Button { aPropos = true } label: {
            HStack(spacing: 4) {
                Text("DFU Reset v\(versionApp)")
                if majDispo { Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange) }
            }
        }
            .buttonStyle(.link)
            .help(majDispo ? L("Mise à jour disponible", "Update available") : L("À propos et mises à jour", "About and updates"))
            .task { if case .nouvelle = await verifierMiseAJour() { majDispo = true } }
            .onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }  // .pointerStyle exige macOS 15
            .popover(isPresented: $aPropos, arrowEdge: .top) { APropos() }
        .frame(maxWidth: .infinity)
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
    }

    var body: some View {
        VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 22) {
            if !choisi { ecranChoix } else { ecranEtapes }
        }
        .padding(28)
        Divider()
        piedDePage
        }
        .frame(width: 860)
        .task {
            await c.verifierTout()
            if apercu { return }
            // Le seul mot de passe est demandé ici, au lancement, jamais pendant une restauration.
            if c.sansMotDePasse == false { await c.autoriserUneFois() }
            while !Task.isCancelled {
                await c.rafraichir()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .alert(L("Effacer complètement le Mac cible ?", "Completely erase the target Mac?"), isPresented: $confirmer) {
            Button(L("Effacer et restaurer", "Erase and restore"), role: .destructive) { Task { await c.restaurer(modele: modele.nom, ipsw: ipsw) } }
            Button(L("Annuler", "Cancel"), role: .cancel) {}
        } message: {
            let nom = c.macs.first.map { " (\($0.nom))" } ?? ""
            let version = ipsw.map { L("macOS sera installé depuis \($0.lastPathComponent)", "macOS will be installed from \($0.lastPathComponent)") }
                ?? L("la dernière version de macOS sera installée", "the latest version of macOS will be installed")
            Text(L("Toutes les données du Mac cible\(nom) seront définitivement effacées, puis \(version).",
                   "All data on the target Mac\(nom) will be permanently erased, then \(version)."))
        }
        .alert(L("Réparer le Mac cible ?", "Revive the target Mac?"), isPresented: $confirmerReparation) {
            Button(L("Réparer", "Revive")) { Task { await c.restaurer(modele: modele.nom, reparer: true) } }
            Button(L("Annuler", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("Le micrologiciel et le système de secours du Mac cible seront réinstallés avec la dernière version de macOS, sans effacer ses données. "
                   + "S'il ne démarre toujours pas ensuite, il faudra l'effacer et le restaurer.",
                   "The target Mac's firmware and recovery system will be reinstalled with the latest version of macOS, without erasing its data. "
                   + "If it still doesn't start afterwards, it will need to be erased and restored."))
        }
    }

    /// Une ligne d'état du câble : coche verte, recherche en cours (nil), ou manque (gris si `neutre`, orange sinon).
    func etatLiaison(_ ok: Bool?, oui: String, non: String, neutre: Bool = false) -> some View {
        HStack(spacing: 6) {
            switch ok {
            case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case false?: Image(systemName: neutre ? "info.circle" : "circle.dashed").foregroundStyle(neutre ? Color.secondary : Color.orange)
            case nil: ProgressView().controlSize(.mini)
            }
            Text(ok == true ? oui : ok == nil ? L("Vérification du câble…", "Checking the cable…") : non)
                .foregroundStyle(ok == true ? Color.primary : Color.secondary)
        }
    }

    /// Même langage visuel que l'écran de choix : en-tête avec le Mac choisi, puis une carte par étape.
    var ecranEtapes: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                ImageMac(modele: modele).frame(width: 56, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(modele.nom).font(.title.bold())
                    Text(modele.detail).foregroundStyle(.secondary)
                }
                Spacer()
                Button { choisi = false } label: {
                    Label(L("Choisir un autre modèle", "Choose another model"), systemImage: "chevron.left")
                }
                .controlSize(.large)
                .disabled(occupe)
            }

            VStack(spacing: 12) {
            Etape(numero: 1, titre: L(modele.famille == "iMac" ? "Connecte l'iMac" : "Connecte le \(modele.famille)", "Connect the \(modele.famille)"),
                  fait: c.cibleReliee == true) {
                HStack(alignment: .center, spacing: 32) {
                    SchemaPorts(modele: modele)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(LocalizedStringKey(L("Branche un câble USB‑C entre son port **DFU** et ce Mac.",
                                                  "Connect a USB‑C cable between its **DFU** port and this Mac.")))
                            .fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 6) {
                            etatLiaison(c.cibleReliee, oui: L("Câble branché", "Cable connected"),
                                        non: L("Câble non branché", "Cable not connected"))
                            etatLiaison(c.macs.isEmpty ? false : true, oui: L("Bon port : le Mac est en DFU", "Right port: the Mac is in DFU"),
                                        non: L("Le bon port sera confirmé à l'étape 2", "The right port will be confirmed in step 2"),
                                        neutre: true)
                        }
                        .font(.callout)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Etape(numero: 2, titre: L("Active le mode DFU", "Enable DFU mode"), fait: !c.macs.isEmpty) {
                HStack(spacing: 10) {
                    Button(L("Mettre en DFU", "Enter DFU")) { Task { await c.mettreEnDFU() } }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(occupe || !c.configurator || !c.macs.isEmpty)
                    Button(L("DFU manuel…", "Manual DFU…")) { dfuManuel = true }
                        .controlSize(.large)
                        .disabled(!c.macs.isEmpty)
                        .popover(isPresented: $dfuManuel, arrowEdge: .bottom) { DFUManuel(portable: modele.estPortable) }
                    if let mac = c.macs.first {
                        Button(L("Quitter le DFU", "Exit DFU")) { Task { await c.redemarrer() } }
                            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.large)
                            .disabled(occupe)
                            .help(L("Redémarre le Mac cible normalement, sans rien effacer.", "Restarts the target Mac normally, without erasing anything."))
                        Label(L("\(mac.nom) en DFU", "\(mac.nom) in DFU"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            .padding(.leading, 4)
                    } else {
                        Text(L("Aucun Mac en DFU pour l'instant.", "No Mac in DFU yet.")).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                }
            }

            Etape(numero: 3, titre: L("Restaure ou répare le Mac", "Restore or revive the Mac")) {
                choixMacOS
                HStack(spacing: 12) {
                    Button(L("Effacer et restaurer", "Erase and restore"), role: .destructive) { confirmer = true }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                        .disabled(occupe || c.macs.count != 1 || !bonMac)
                    if c.macs.isEmpty && !occupe {
                        Text(L("Disponible dès que le Mac est en DFU.", "Available once the Mac is in DFU.")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Réparer sans effacer", "Revive without erasing")) { confirmerReparation = true }
                        .controlSize(.large)
                        .disabled(occupe || c.macs.count != 1 || !bonMac)
                        .help(L("Réinstalle le micrologiciel et le système de secours, données conservées (toujours la dernière version de macOS). À essayer d'abord sur un Mac qui ne démarre plus.",
                                "Reinstalls the firmware and recovery system, keeping the data (always the latest version of macOS). Try this first on a Mac that won't start."))
                }
                if let mac = c.macs.first, let v = ipsw.flatMap({ versionIPSW($0.lastPathComponent) }), let vs = versions,
                   !vs.contains(where: { majeure($0.version) == majeure(v) }) {
                    Label(L("macOS \(v) ne s'installera sans doute pas sur ce \(mac.nom) : trop ancien pour sa puce, ou plus signé par Apple.",
                            "macOS \(v) probably won't install on this \(mac.nom): too old for its chip, or no longer signed by Apple."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if let mac = c.macs.first, !bonMac {
                    Label(L("Le Mac branché est un \(mac.nom), pas un \(modele.nom). Choisis le bon modèle pour continuer.",
                            "The connected Mac is a \(mac.nom), not a \(modele.nom). Choose the right model to continue."),
                          systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                }
                if let p = c.progression {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: min(max(p, 0), 1))
                            // cfgutil avance par paliers (10 %, ou 33 % à l'installation) : le chrono montre que ça travaille.
                            (Text("\(c.etapeRestauration) — \(Int(p * 100)) %")
                             + (c.enReset ? Text(L(" · depuis ", " · for ")) + Text(c.palierDepuis, style: .timer) : Text("")))
                                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            if c.enReset && c.etapeRestauration.contains("Install") {
                                Text(L("Cette étape peut rester plus de 10 min sur le même pourcentage, c'est normal.",
                                       "This step can stay on the same percentage for over 10 min, that's normal."))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let t = telechargement { Button(L("Annuler", "Cancel")) { t.cancel() } }
                    }
                }
            }
            }

            etat

            DisclosureGroup(isExpanded: $journalVisible) { vueJournal.padding(.top, 6) } label: {
                // Sur macOS seule la flèche est cliquable par défaut : le mot aussi.
                Button(L("Journal", "Log")) { withAnimation { journalVisible.toggle() } }.buttonStyle(.plain)
            }
                .font(.callout)
        }
    }

    /// Version de macOS que « Effacer et restaurer » installera : la dernière (numéro lu chez Apple) ou un fichier IPSW.
    var choixMacOS: some View {
        let versionIPSW = ipsw.flatMap { versionIPSW($0.lastPathComponent) }
        return HStack(spacing: 12) {
            Image(systemName: "apple.logo").font(.title2).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("macOS " + (ipsw == nil ? (derniereVersion ?? "") : (versionIPSW ?? ""))).fontWeight(.semibold)
                Text(ipsw?.lastPathComponent ?? L("Dernière version, téléchargée chez Apple", "Latest version, downloaded from Apple"))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { choixOuvert = true } label: {
                HStack(spacing: 4) { Text(L("Autre version", "Other version")); Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
            }
            .help(L("« Réparer sans effacer » installe toujours la dernière version.", "\"Revive without erasing\" always installs the latest version."))
            .popover(isPresented: $choixOuvert, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    LigneChoix(icone: "apple.logo", titre: L("Dernière version", "Latest version"),
                               detail: (derniereVersion.map { "macOS \($0), " } ?? "") + L("téléchargée chez Apple", "downloaded from Apple"),
                               coche: ipsw == nil) { ipsw = nil; choixOuvert = false }
                    LigneChoix(icone: "doc", titre: L("Fichier IPSW…", "IPSW file…"),
                               detail: ipsw?.lastPathComponent ?? L("Une version précise, déjà téléchargée", "A specific version, already downloaded"),
                               coche: ipsw != nil) {
                        choixOuvert = false
                        DispatchQueue.main.async { choisirIPSW() }  // après la fermeture du panneau
                    }
                    Divider().padding(.vertical, 4)
                    autresVersions
                }
                .padding(6)
                .frame(width: 340)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .disabled(occupe)
        .task { derniereVersion = await derniereVersionMacOS() }
        .task(id: c.macs.first?.type ?? modele.recent) {
            versions = nil; versionsEchec = false
            // Sans Mac en DFU : versions du Mac le plus récent du modèle choisi, installables sur tous ceux du groupe.
            if let v = await versionsSignees(c.macs.first?.type ?? modele.recent) { versions = v } else { versionsEchec = true }
        }
    }

    /// Dernière version de chaque macOS majeur qu'Apple signe encore (liste d'ipsw.me, non officiel), à télécharger dans Téléchargements.
    @ViewBuilder var autresVersions: some View {
        let autres = versions?.filter { $0.version != derniereVersion } ?? []
        let note = { (t: String) in
            Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 6)
        }
        if versionsEchec {
            note(L("ipsw.me ne répond pas : impossible de lister les autres versions.", "ipsw.me isn't responding: can't list other versions."))
        } else if versions == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(6)
        } else if autres.isEmpty {
            note(L("Aucune autre version signée par Apple pour ce Mac.", "No other version signed by Apple for this Mac."))
        } else {
            ForEach(autres) { v in
                let pret = tailleFichier(v.fichier) == v.taille
                LigneChoix(icone: pret ? "doc" : "arrow.down.circle", titre: "macOS \(v.version)",
                           detail: pret ? L("Déjà dans Téléchargements", "Already in Downloads")
                               : L("\(v.taille / 1_000_000_000) Go à télécharger dans Téléchargements", "\(v.taille / 1_000_000_000) GB to download to Downloads"),
                           coche: ipsw == v.fichier) {
                    choixOuvert = false
                    telechargement = Task {
                        if let u = await c.telecharger(v) { ipsw = u }
                        telechargement = nil
                    }
                }
            }
        }
    }

    /// Image macOS (.ipsw) à installer à la place de la dernière version. Seules les versions encore signées par Apple s'installent.
    func choisirIPSW() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "ipsw") ?? .data]
        p.message = L("Choisis une image macOS (.ipsw) compatible avec ce Mac cible.", "Choose a macOS image (.ipsw) compatible with this target Mac.")
        if p.runModal() == .OK { ipsw = p.url }
    }

    @ViewBuilder var etat: some View {
        if !c.configurator {
            Label(L("Apple Configurator est introuvable : installe-le depuis l'App Store.", "Apple Configurator not found: install it from the App Store."), systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        } else if let t = c.tache {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(t) }
        } else if let e = c.erreur {
            Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red).textSelection(.enabled)
        } else if let s = c.succes {
            Label(s, systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        }
    }

    var vueJournal: some View {
        ScrollViewReader { defil in
            ScrollView {
                Text(c.journal.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                Color.clear.frame(height: 1).id("fin")
            }
            .frame(height: 200)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .onChange(of: c.journal.count) { defil.scrollTo("fin") }
        }
    }
}

@main struct DFUResetApp: App {
    init() {
        if CommandLine.arguments.contains("--selftest") { autoTest(); exit(0) }
    }

    var body: some Scene {
        Window("DFU Reset", id: "principale") { Fenetre() }
            .windowResizability(.contentSize)
            .commands { CommandGroup(replacing: .appInfo) { MenuAPropos() } }
        // Même contenu que le popover du pied de page, ouvert par « À propos de DFU Reset ».
        Window(L("À propos de DFU Reset", "About DFU Reset"), id: "apropos") { APropos() }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
    }
}

struct MenuAPropos: View {
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Button(L("À propos de DFU Reset", "About DFU Reset")) { openWindow(id: "apropos") }
    }
}

// MARK: - Auto-test

func autoTest() {
    enFrancais = true
    let ioreg = """
        | |   |   +-o hpm3@C  <class AppleARMSPMIDevice, id 0x1>
        | |   |       | +-o Port-USB-C@4  <class AppleHPMInterfaceType10, id 0x2>
        | |   |       |   |   "ConnectionActive" = No
        | |   |       |   |   "TransportsActive" = ()
        | |   |       +-o Port-SD Card@1  <class X, id 0x3>
        | |   |             |   "ConnectionActive" = Yes
        | |   |   +-o hpm0@C  <class AppleARMSPMIDevice, id 0x4>
        | |   |   |   | +-o Port-USB-C@1  <class AppleHPMInterfaceType10, id 0x5>
        | |   |   |   |   |   "ConnectionActive" = Yes
        | |   |   |   |   |   "TransportsActive" = ("CC","USB3","USB2")
        | |   |   +-o hpm1@A  <class AppleARMSPMIDevice, id 0x6>
        | |   |   |   | +-o Port-USB-C@2  <class AppleHPMInterfaceType10, id 0x7>
        | |   |   |   |   |   "ConnectionActive" = Yes
        | |   |   |   |   |   "SOPMfgString" = "Macintosh"
        | |   |   |   |   |   "TransportsActive" = ("CC")
        | |   |   +-o hpm5@8  <class AppleARMSPMIDevice, id 0x8>
        | |   |       | +-o Port-MagSafe 3@1  <class AppleHPMInterfaceType11, id 0x9>
        | |   |       |   |   "ConnectionActive" = Yes
        """
    let p = portsUSB(ioreg)
    precondition(p.map(\.nom) == ["Port-USB-C@4", "Port-USB-C@1", "Port-USB-C@2", "Port-MagSafe 3@1"], "\(p)")
    precondition(p[1] == PortUSB(nom: "Port-USB-C@1", rid: 0, actif: true, transports: ["CC", "USB3", "USB2"]))
    precondition(p.map(\.rid) == [3, 0, 1, 5])
    // Cas réel du 10/12/2026 : dock sur @1, Mac cible éteint sur @2 (CC seul) → @2 d'abord, MagSafe exclu.
    precondition(candidatsDFU(p).map(\.rid) == [1, 0] && p.filter(\.mac).map(\.rid) == [1])
    // Un Mac identifié passe avant un port au fil CC seul qui n'en est pas un (chargeur).
    let chargeur = PortUSB(nom: "Port-USB-C@3", rid: 2, actif: true, transports: ["CC"])
    precondition(candidatsDFU([chargeur, PortUSB(nom: "Port-USB-C@1", rid: 0, actif: true, transports: ["CC", "USB2"], mac: true)]).map(\.rid) == [0, 2])

    let liste = #"{"Output":{"0xB2":{"deviceType":"iPhone15,2"},"0xA1":{"deviceType":"Mac15,12"}},"Devices":["0xA1","0xB2"]}"#
    precondition(appareilsCfgutil(liste).filter(\.estMac).map(\.ecid) == ["0xA1"])
    // Table matériel de macOS (CoreTypes) : cas réel du 10/12/2026, un MacBook Pro 14" M5 choisi comme MacBook Air.
    precondition(nomMac("Mac17,2") == "MacBook Pro" && nomMac("Mac99,9") == nil)
    precondition(correspond("Mac17,2", "MacBook Pro 14\"") && correspond("Mac17,2", "MacBook Pro 14\" / 16\""))
    precondition(!correspond("Mac17,2", "MacBook Air") && !correspond("Mac17,2", "MacBook Pro 13\"") && !correspond("Macmini9,1", "iMac"))
    precondition(correspond("Mac14,2", "MacBook Air") && correspond("Mac16,10", "Mac mini") && correspond("Mac99,9", "MacBook Air"))
    // Nom réel « Mac Mini » (macOS 27) ; un macOS plus ancien ne connaît pas Mac18,5.
    if nomMac("Mac18,5") != nil { precondition(correspond("Mac18,5", "Mac mini") && !correspond("Mac18,5", "Mac Studio")) }
    precondition(appareilsCfgutil(#"{"Command":"list","Output":{},"Devices":[]}"#).isEmpty && appareilsCfgutil("bruit").isEmpty)
    precondition(decoderUnicode(#"\U00c9tape 1 sur 4 : T\U00e9l\U00e9chargement du syst\U00e8me"#) == "Étape 1 sur 4 : Téléchargement du système")

    precondition(diagnosticDFU("execution error: User canceled. (-128)").contains("Mot de passe"))
    precondition(diagnosticDFU("Connection: SinkStatus: APP Did not get a reply to VDM within 2 seconds (255)").contains("rebranche"))
    precondition(diagnosticRestauration("Error Domain=NSURLErrorDomain Code=-1001").contains("téléchargement"))
    precondition(diagnosticRestauration("cfgutil: error: The device was disconnected").contains("déconnecté"))
    // Sortie réelle du 10/12/2026 : l'étape « Téléchargement » ne doit pas être prise pour l'erreur.
    let reel = #"""
        Step = "\U00c9tape\U00a01 sur 4\U00a0: T\U00e9l\U00e9chargement du syst\U00e8me";
        Progress = 1;
        cfgutil: error: Gave up waiting for device to transition from DFU state to DFU state.
        (Domain: com.apple.MobileDevice.MobileRestore Code: 4042)
        "restore" failed on Unknown device (ECID: 0xA45E42EE9001C).
        """#
    precondition(diagnosticRestauration(reel).contains("4042"))
    precondition(diagnosticRestauration("T\u{e9}l\u{e9}chargement du syst\u{e8}me 100%\ncfgutil: error: bizarre").contains("bizarre"))

    // Relance automatique : seulement pour une erreur réseau, et jamais une fois le téléchargement passé.
    let coupure = "\ncfgutil: error: The network connection was lost.\n(Domain: NSURLErrorDomain Code: -1005)"
    precondition(coupurePendantTelechargement(#"Step = "\U00c9tape\U00a01 sur 4\U00a0: T\U00e9l\U00e9chargement";"# + coupure))
    precondition(coupurePendantTelechargement("Step 1 of 4: Downloading [1/4] 23%" + coupure))
    // Coupure réelle du 22/12/2026 : le téléchargement était l'étape 2.
    precondition(coupurePendantTelechargement("Étape 2 sur 4 : Téléchargement du système [2/4] 0%\nTcfgutil: error: La connexion réseau a été perdue.\n(Domain: NSURLErrorDomain Code: -1005)"))
    precondition(coupurePendantTelechargement(#"Step = "\U00c9tape\U00a02 sur 4\U00a0: X";"# + coupure))
    precondition(!coupurePendantTelechargement(#"Step = "\U00c9tape\U00a03 sur 4\U00a0: X";"# + coupure))
    precondition(!coupurePendantTelechargement("Step 2 of 2: X" + coupure) && !coupurePendantTelechargement("X [2/2] 5%" + coupure))
    precondition(!coupurePendantTelechargement("Installing [4/4] 23%" + coupure) && !coupurePendantTelechargement(reel))
    precondition(!coupurePendantTelechargement("cfgutil: error: The device was disconnected"))

    precondition(plusRecente("v0.2", que: "0.1") && plusRecente("V0.10", que: "0.9") && plusRecente("1.0", que: "0.9"))
    precondition(!plusRecente("v0.1", que: "0.1") && !plusRecente("0.1", que: "0.2"))
    precondition(plusRecente("v1.0.1", que: "1.0") && !plusRecente("v1.0", que: "1.0.1"))

    // Lignes réelles du journal du 10/12/2026.
    precondition(ligneLisible("}Étape 4 sur 4 : Installation du système [4/4] 23%") == "Étape 4 sur 4 : Installation du système — 23 %")
    precondition(ligneLisible("7:189: execution error: Port RID 1") == "Port RID 1")
    precondition(ligneLisible("Connection: Source") == "Connection: Source")
    for bruit in [");", "0xA45E42EE9001C", "(255)", "Type = Step;", "Devices =     (", "Progress = 1;", "}{",
                  #"Step = "\U00c9tape\U00a04 sur 4\U00a0: Installation du syst\U00e8me";"#] {
        precondition(ligneLisible(bruit) == nil, bruit)
    }

    precondition(Set(modeles.map(\.id)).count == modeles.count, "identifiants de modèles en double")
    for m in modeles { precondition(m.ports.indices.contains(m.dfu) && m.ports[m.dfu] == .usbc, m.id) }
    for m in modeles { precondition(m.recent.wholeMatch(of: #/[A-Za-z]+\d+,\d+/#) != nil && correspond(m.recent, m.nom), m.id) }
    let absentes = modeles.filter { imagesSysteme[$0.image] == nil }.map(\.id)
    if !absentes.isEmpty { print("Images absentes sur ce macOS (icône simple à la place) : \(absentes)") }
    enFrancais = false
    precondition(diagnosticDFU("User canceled. (-128)").contains("password") && diagnosticRestauration(reel).contains("4042"))
    // Catalogue d'IPSW : la version la plus récente gagne, comparaison numérique (27.10 > 27.9).
    let catalogue: [String: Any] = ["V": ["Mac14,2": ["a": ["Restore": ["ProductVersion": "27.9"]], "b": ["Restore": ["ProductVersion": "27.10"]]],
                                          "Unknown": [["ProductVersion": "26.4"]]]]
    precondition(plusRecenteVersion(catalogue) == "27.10" && plusRecenteVersion([:] as [String: Any]) == nil)
    precondition(versionIPSW("UniversalMac_27.2.1_26B131_Restore.ipsw") == "27.2.1" && versionIPSW("macos.ipsw") == nil)
    // Forme réelle d'api.ipsw.me (11/12/2026) : une version par majeure, signée, hébergée par Apple.
    func fw(_ v: String, _ signe: Bool = true, _ url: String = "https://updates.cdn-apple.com/x/UniversalMac_V_Restore.ipsw") -> [String: Any] {
        ["version": v, "buildid": "B" + v, "signed": signe, "filesize": 25_595_954_706, "url": url.replacing("V", with: v)]
    }
    let api = try! JSONSerialization.data(withJSONObject: ["identifier": "Mac14,2", "firmwares": [
        fw("26.6.1"), fw("27.2.1"), fw("26.6.2"), fw("27.2"), fw("15.6.1", false), fw("14.6", true, "https://exemple.com/a.ipsw"),
        fw("13.6", true, "https://updates.cdn-apple.com/.."), fw("12.6")]])
    precondition(versionsParMajeure(api)?.map(\.version) == ["27.2.1", "26.6.2", "12.6"])
    precondition(versionsParMajeure(Data("{}".utf8)) == nil)
    print("selftest OK")
}
