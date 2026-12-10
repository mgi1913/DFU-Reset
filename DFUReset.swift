// DFU Reset v2 : met un Mac Apple Silicon éteint (relié en USB-C) en mode DFU, puis l'efface et le restaure.
// Compilation : ./build.sh   —   Auto-test : "build/DFU Reset.app/Contents/MacOS/DFUReset" --selftest
import SwiftUI
import AppKit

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
// Dépôt public dont la dernière release (tag « v0.2 » ou « 0.2 ») sert à vérifier les mises à jour.
let depotGitHub = "Go0ners/DFU-Reset"

/// true si le tag GitHub `distante` (« v » facultatif) est plus récent que `locale` (0.10 > 0.9).
func plusRecente(_ distante: String, que locale: String) -> Bool {
    let d = distante.lowercased().hasPrefix("v") ? String(distante.dropFirst()) : distante
    return d.compare(locale, options: .numeric) == .orderedDescending
}

enum EtatMiseAJour { case verification, aJour, nouvelle(String, URL), erreur(String) }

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
        return plusRecente(tag, que: versionApp) ? .nouvelle(tag, page) : .aJour
    } catch {
        return .erreur(L("Impossible de joindre GitHub : ", "Can't reach GitHub: ") + error.localizedDescription)
    }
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

    var id: String { nom + " " + detail }
    var estPortable: Bool { nom.hasPrefix("MacBook") }
    var symbole: String {
        estPortable ? "laptopcomputer" : nom.hasPrefix("iMac") ? "desktopcomputer"
            : nom.hasPrefix("Mac mini") ? "macmini" : nom.hasPrefix("Mac Studio") ? "macstudio" : "macpro.gen3"
    }
}

private let cote = (L("← arrière", "← back"), L("avant →", "front →")), dos = (L("gauche", "left"), L("droite", "right"))
let modeles: [ModeleMac] = [
    .init(nom: "MacBook Air", detail: "M1 · 2020", image: "com.apple.macbookair-2018-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port.")),
    .init(nom: "MacBook Air", detail: "M2, M3 · 2022 – 2024", image: "com.apple.macbookair-13-2022-midnight",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc], dfu: 1,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche (à côté du MagSafe).", "Facing the left side: the leftmost USB-C port (next to MagSafe).")),
    .init(nom: "MacBook Air", detail: L("M4 et après · 2025 et après", "M4 and later · 2025 and later"), image: "com.apple.macbookair-13-2025-sky-blue",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc], dfu: 2,
          consigne: L("Face au côté gauche : le port USB-C le plus à droite.", "Facing the left side: the rightmost USB-C port.")),
    .init(nom: "MacBook Pro 13\"", detail: "M1, M2 · 2020 – 2022", image: "com.apple.macbookpro-13-retina-touchid-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port.")),
    .init(nom: "MacBook Pro 14\"", detail: L("M4, M5, M6 · puce de base", "M4, M5, M6 · base chip"), image: "com.apple.macbookpro-14-late-2023-2-space-black",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc, .jack], dfu: 2,
          consigne: L("Face au côté gauche : le port USB-C le plus à droite (près de la prise casque).", "Facing the left side: the rightmost USB-C port (near the headphone jack).")),
    .init(nom: "MacBook Pro 14\" / 16\"", detail: L("Tous les autres modèles", "All other models"), image: "com.apple.macbookpro-16-2021-space-gray",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.magsafe, .usbc, .usbc, .jack], dfu: 1,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche (à côté du MagSafe).", "Facing the left side: the leftmost USB-C port (next to MagSafe).")),
    .init(nom: "MacBook Neo", detail: "Tous les modèles", image: "com.apple.macbookneo-citrus",
          vue: L("Côté gauche", "Left side"), reperes: cote, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au côté gauche : le port USB-C le plus à gauche.", "Facing the left side: the leftmost USB-C port.")),
    .init(nom: "iMac", detail: L("Apple Silicon · tous", "Apple silicon · all"), image: "com.apple.imac-2024-blue",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc, .usbc], dfu: 3,
          consigne: L("Face au dos : le port USB-C le plus à droite.", "Facing the back: the rightmost USB-C port.")),
    .init(nom: "Mac mini", detail: "M1, M2 · 2020 – 2023", image: "com.apple.macmini-2020",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc], dfu: 0,
          consigne: L("Face au dos : le port USB-C le plus à gauche.", "Facing the back: the leftmost USB-C port.")),
    .init(nom: "Mac mini", detail: L("M4 et après · 2024 et après", "M4 and later · 2024 and later"), image: "com.apple.macmini-2024",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc], dfu: 1,
          consigne: L("Face au dos : le port USB-C du milieu.", "Facing the back: the middle USB-C port.")),
    .init(nom: "Mac Studio", detail: "Tous les modèles", image: "com.apple.macstudio",
          vue: L("Dos", "Back"), reperes: dos, ports: [.usbc, .usbc, .usbc, .usbc], dfu: 3,
          consigne: L("Face au dos : le port USB-C le plus à droite.", "Facing the back: the rightmost USB-C port.")),
    .init(nom: "Mac Pro", detail: L("Tour", "Tower"), image: "com.apple.macpro-2019",
          vue: L("Dessus", "Top"), reperes: ("", ""), ports: [.bouton, .usbc, .usbc], dfu: 2,
          consigne: L("Sur le dessus : le port USB-C le plus loin du bouton d'alimentation.", "On top: the USB-C port farthest from the power button.")),
    .init(nom: "Mac Pro", detail: "Rack", image: "com.apple.macpro-2019-rackmount",
          vue: L("Face avant", "Front"), reperes: ("", ""), ports: [.bouton, .usbc, .usbc], dfu: 1,
          consigne: L("Face avant : le port USB-C le plus proche du bouton d'alimentation.", "On the front: the USB-C port closest to the power button.")),
]

// MARK: - Logique pure (testée par --selftest)

struct PortUSB: Equatable {
    let nom: String
    let rid: Int?  // n° du contrôleur hpmN = RID que macvdmtool accepte dans MACVDMTOOL_RID
    var actif = false
    var transports: [String] = []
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
            if let m = l.firstMatch(of: #/"TransportsActive" = \((.*)\)/#) {
                ports[i].transports = m.1.matches(of: #/"([^"]+)"/#).map { String($0.1) }
            }
        }
    }
    return ports
}

/// Ports USB-C branchés, ceux qui ressemblent à un Mac éteint (fil CC seul) d'abord, le dock et le reste ensuite.
/// La commande DFU est un message propre à Apple : un dock ou un chargeur tiers l'ignore.
func candidatsDFU(_ ports: [PortUSB]) -> [PortUSB] {
    ports.filter { $0.actif && $0.rid != nil && $0.nom.contains("USB-C") }
        .sorted { $0.transports.count < $1.transports.count }
}

struct Appareil: Equatable {
    let ecid: String
    let type: String
    var estMac: Bool { type.contains("Mac") }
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
        return L("Ce Mac ne sait pas envoyer la commande DFU par câble (il faut un Mac Apple Silicon).",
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

// shortcut: classement par mots-clés des lignes d'erreur de cfgutil ; à affiner avec les vrais messages vus dans le journal.
func diagnosticRestauration(_ sortie: String) -> String {
    // Seules les lignes d'erreur comptent : la progression contient « Téléchargement du système » même quand tout va bien.
    let erreurs = sortie.split(whereSeparator: \.isNewline)
        .filter { $0.localizedCaseInsensitiveContains("error") || $0.contains("failed") || $0.contains("Code:") }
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
    if ["nsurlerror", "download", "télécharg", "network", "réseau", "internet", "timed out", "offline"].contains(where: s.contains) {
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
func lancer(_ chemin: String, _ args: [String], ligne: @escaping (String) -> Void = { _ in }) async -> (Int32, String) {
    await Task.detached {
        let p = Process(), tuyau = Pipe()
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
    }.value
}

// MARK: - Actions

@MainActor final class Controleur: ObservableObject {
    @Published var macs: [Appareil] = []  // Mac en DFU
    @Published var tache: String?         // étape en cours ; nil = rien en cours
    @Published var erreur: String?
    @Published var succes: String?
    @Published var progression: Double?   // 0…1 pendant la restauration
    @Published var etapeRestauration = ""
    @Published var journal: [String] = []
    @Published var internet: Bool?        // nil = vérification en cours
    @Published var disqueLibre: Int64 = 0
    @Published var sansMotDePasse: Bool?
    var enReset = false
    let configurator = FileManager.default.isExecutableFile(atPath: cfgutil)

    func verifierTout() async {
        internet = nil; sansMotDePasse = nil
        disqueLibre = espaceLibre()
        internet = await lancer("/usr/bin/curl", ["-s", "-o", "/dev/null", "--max-time", "10", "https://updates.cdn-apple.com"]).0 == 0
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
        log(code == 0 ? L("Autorisation installée : plus de mot de passe pour le DFU.", "Authorization installed: no more password for DFU.")
            : L("Erreur : autorisation non installée : ", "Error: authorization not installed: ") + derniereLigne(sortie))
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
        if configurator && !enReset { await lireMacs() }  // ne pas interroger cfgutil pendant qu'il restaure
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
        guard FileManager.default.isExecutableFile(atPath: vdmtool) else {
            return fin(false, L("macvdmtool est absent de l'app : relance ./build.sh.", "macvdmtool is missing from the app: run ./build.sh again."))
        }
        let ports = candidatsDFU(portsUSB(await lancer("/usr/sbin/ioreg", ["-l", "-w0"]).1))
        guard !ports.isEmpty else {
            return fin(false, L("Aucun câble détecté : branche le Mac cible sur son port DFU avec un câble USB-C de données (USB 3 / Thunderbolt).",
                                "No cable detected: connect the target Mac's DFU port with a USB-C data cable (USB 3 / Thunderbolt)."))
        }
        log(L("Ports branchés : ", "Connected ports: ") + ports.map { "\($0.nom) (\($0.transports.joined(separator: ", ")))" }.joined(separator: ", "))
        var (code, sortie): (Int32, String) = (0, "")
        if sansMotDePasse == true {
            etape(L("Envoi de la commande DFU…", "Sending the DFU command…"))
            for rid in ports.compactMap(\.rid) {
                log("  Port RID \(rid)")
                let r = await lancer("/usr/bin/sudo", ["-n", "MACVDMTOOL_RID=\(rid)", vdmInstalle, "dfu"],
                                     ligne: versJournalLisible)
                code = r.0; sortie += r.1
            }
        } else {
            etape(L("Envoi de la commande DFU : saisis ton mot de passe administrateur…", "Sending the DFU command: enter your administrator password…"))
            let rids = ports.compactMap(\.rid).map(String.init).joined(separator: " ")  // uniquement des chiffres
            (code, sortie) = await lancer("/usr/bin/osascript", [
                "-e", "on run argv",
                "-e", "do shell script \"for r in \" & item 2 of argv & \"; do echo \\\"Port RID $r\\\"; MACVDMTOOL_RID=$r \" & (quoted form of item 1 of argv) & \" dfu; done 2>&1\" with administrator privileges",
                "-e", "end run", vdmtool, rids,
            ], ligne: versJournalLisible)
        }
        if sortie.contains("-128") { return fin(false, diagnosticDFU(sortie)) }
        // Hôtes M4/M5 : la réponse peut manquer alors que la commande est passée, on juge donc à l'effet.
        etape(L("Attente du Mac cible en DFU (1 min max). Si macOS demande d'autoriser l'accessoire, clique « Autoriser ».",
                 "Waiting for the target Mac in DFU (1 min max). If macOS asks to allow the accessory, click Allow."))
        for _ in 0..<20 {
            await lireMacs()
            if let mac = macs.first { return fin(true, L("Mac cible en DFU (\(mac.type)).", "Target Mac in DFU (\(mac.type)).")) }
            try? await Task.sleep(for: .seconds(3))
        }
        fin(false, code == 0 ? diagnosticDFU("") : diagnosticDFU(sortie))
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

    func effacer() async {
        guard !apercu else { erreur = L("Mode aperçu : actions désactivées.", "Preview mode: actions disabled."); return }
        erreur = nil; succes = nil
        etape(L("Vérifications : Mac cible, Internet, espace disque…", "Checking: target Mac, internet, disk space…"))
        await lireMacs()
        guard macs.count == 1, let mac = macs.first else {
            return fin(false, L("Il faut exactement un Mac en DFU pour lancer l'effacement (trouvé : \(macs.count)).", "Exactly one Mac must be in DFU to erase (found: \(macs.count))."))
        }
        let (net, _) = await lancer("/usr/bin/curl", ["-s", "-o", "/dev/null", "--max-time", "10", "https://updates.cdn-apple.com"])
        guard net == 0 else {
            return fin(false, L("Pas d'accès aux serveurs Apple (updates.cdn-apple.com) : vérifie Internet, macOS ne pourra pas être téléchargé.",
                                "No access to Apple servers (updates.cdn-apple.com): check the internet, macOS can't be downloaded."))
        }
        let libre = espaceLibre()
        guard libre >= 25_000_000_000 else {
            return fin(false, L("Espace disque insuffisant : \(libre / 1_000_000_000) Go libres, il en faut environ 25 pour l'image macOS.",
                                "Not enough disk space: \(libre / 1_000_000_000) GB free, about 25 GB are needed for the macOS image."))
        }
        enReset = true
        etapeRestauration = L("Préparation…", "Preparing…")
        progression = 0
        etape(L("Restauration de \(mac.type) : 30 à 90 min, ne débranche rien et ne ferme pas ce Mac.", "Restoring \(mac.type): 30 to 90 min, don't unplug anything and don't close this Mac."))
        // Ni veille ni verrouillage : verrouillé, ce Mac bloque le Mac cible quand il redémarre (« nouvel accessoire », erreur 4042).
        let activite = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated], reason: "Restauration DFU")
        let (code, sortie) = await lancer(cfgutil, ["-e", mac.ecid, "--progress", "restore"],
                                          ligne: versPrincipal { c, l in c.ligneRestauration(l) })
        ProcessInfo.processInfo.endActivity(activite)
        if code == 0 {
            fin(true, L("Reset terminé : le Mac cible redémarre. S'il le demande, connecte-le au Wi-Fi pour l'activer "
                        + "(et, si le verrouillage d'activation était actif, le compte Apple de son ancien propriétaire), puis suis l'assistant de configuration.",
                        "Reset complete: the target Mac is restarting. If asked, connect it to Wi-Fi to activate it "
                        + "(and, if Activation Lock was on, its previous owner's Apple Account), then follow Setup Assistant."))
        } else {
            fin(false, diagnosticRestauration(sortie))
        }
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

struct APropos: View {
    @State var maj = EtatMiseAJour.verification

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            Text("DFU Reset").font(.title2.bold())
            Text("Version \(versionApp)").foregroundStyle(.secondary)
            Divider()
            Text(L("Développé par Maxime Giquel", "Developed by Maxime Giquel"))
            Link("maxime@gnrs.ca", destination: URL(string: "mailto:maxime@gnrs.ca")!)
            Divider()
            Group {
                switch maj {
                case .verification:
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Recherche de mises à jour…", "Checking for updates…")) }
                case .aJour:
                    Label(L("Tu as la dernière version", "You have the latest version"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case let .nouvelle(tag, page):
                    VStack(spacing: 4) {
                        Label(L("Nouvelle version \(tag) disponible", "New version \(tag) available"), systemImage: "arrow.down.circle.fill").foregroundStyle(.orange)
                        Link(L("Télécharger", "Download"), destination: page)
                    }
                case let .erreur(message):
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .font(.callout).multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(width: 290)
        .task { maj = await verifierMiseAJour() }
    }
}

struct SchemaPorts: View {
    let modele: ModeleMac

    var body: some View {
        VStack(spacing: 6) {
            Text(modele.vue.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 18) {
                ForEach(modele.ports.indices, id: \.self) { i in
                    let dfu = i == modele.dfu
                    VStack(spacing: 5) {
                        connecteur(modele.ports[i]).foregroundStyle(dfu ? Color.accentColor : Color.secondary.opacity(0.55))
                        Text("DFU").font(.caption2.bold()).foregroundStyle(Color.accentColor).opacity(dfu ? 1 : 0)
                    }
                }
            }
            .padding(.horizontal, 30).padding(.top, 16).padding(.bottom, 8)
            .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.6)))
            HStack {
                Text(modele.reperes.0)
                Spacer()
                Text(modele.reperes.1)
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(width: 300)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(modele.consigne)
    }

    @ViewBuilder func connecteur(_ c: Connecteur) -> some View {
        switch c {
        case .usbc: Capsule().frame(width: 30, height: 11)
        case .magsafe: Capsule().frame(width: 42, height: 11)
        case .jack: Circle().frame(width: 11, height: 11)
        case .bouton: Image(systemName: "power").font(.system(size: 14, weight: .semibold))
        }
    }
}

struct LigneVerif: View {
    let ok: Bool?  // nil = vérification en cours
    let texte: String
    var avertissement = false  // ⚠️ au lieu de ❌ quand ce n'est pas bloquant

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let ok {
                    Image(systemName: ok ? "checkmark.circle.fill" : avertissement ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ok ? Color.green : avertissement ? Color.orange : Color.red)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 16)
            Text(texte).font(.callout)
        }
    }
}

struct Section<Contenu: View>: View {
    let numero: Int
    let titre: String
    @ViewBuilder let contenu: Contenu

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(numero)").font(.callout.bold()).frame(width: 26, height: 26)
                .background(Circle().fill(.quaternary))
            VStack(alignment: .leading, spacing: 10) {
                Text(titre).font(.headline)
                contenu
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Fenetre: View {
    @StateObject var c = Controleur()
    @AppStorage("modele") var modeleID = modeles[1].id
    @AppStorage("journalVisible") var journalVisible = false
    @State var confirmer = false
    @State var choisi = false
    @State var aPropos = false  // écran de choix du modèle à chaque lancement

    var modele: ModeleMac { modeles.first { $0.id == modeleID } ?? modeles[1] }
    var occupe: Bool { c.tache != nil }

    var ecranChoix: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                Text(L("Quel Mac veux-tu réinitialiser ?", "Which Mac do you want to reset?")).font(.title.bold())
            }
            groupe(L("Portables", "Laptops"), modeles.filter(\.estPortable))
            groupe(L("Mac de bureau", "Desktops"), modeles.filter { !$0.estPortable })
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
                        .background(RoundedRectangle(cornerRadius: 10)
                            .fill(m.id == modeleID ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Barre du bas, séparée comme la barre de titre.
    var piedDePage: some View {
        HStack {
            Button("Version \(versionApp)") { aPropos = true }
                .buttonStyle(.link)
                .popover(isPresented: $aPropos, arrowEdge: .top) { APropos() }
            Spacer()
            Link("Contact", destination: URL(string: "mailto:maxime@gnrs.ca")!)
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
    }

    var body: some View {
        VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 22) {
            if !choisi { ecranChoix } else {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                Text("DFU Reset").font(.title.bold())
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 7) {
                    LigneVerif(ok: c.configurator, texte: c.configurator ? L("Apple Configurator installé", "Apple Configurator installed")
                               : L("Apple Configurator manquant : installe-le depuis l'App Store", "Apple Configurator missing: install it from the App Store"))
                    LigneVerif(ok: c.internet, texte: c.internet == false
                               ? L("Pas d'accès aux serveurs Apple : macOS ne pourra pas être téléchargé", "No access to Apple servers: macOS can't be downloaded")
                               : L("Accès aux serveurs Apple", "Access to Apple servers"))
                    LigneVerif(ok: c.disqueLibre >= 25_000_000_000, texte: L("\(c.disqueLibre / 1_000_000_000) Go libres (25 Go nécessaires)", "\(c.disqueLibre / 1_000_000_000) GB free (25 GB needed)"))
                    HStack {
                        LigneVerif(ok: c.sansMotDePasse, texte: c.sansMotDePasse == true ? L("Mode DFU sans mot de passe", "DFU mode without password")
                                   : L("Mot de passe demandé à chaque passage en DFU", "Password asked each time DFU is used"), avertissement: true)
                        if c.sansMotDePasse == false {
                            Button(L("Autoriser une fois pour toutes", "Authorize once and for all")) { Task { await c.autoriserUneFois() } }
                                .controlSize(.small)
                                .help(L("Installe macvdmtool dans /usr/local/libexec/dfureset et une règle sudo limitée à cet outil",
                                         "Installs macvdmtool in /usr/local/libexec/dfureset and a sudo rule limited to this tool"))
                        }
                    }
                    HStack {
                        LigneVerif(ok: false, texte: L("Mets « Autoriser les accessoires à se connecter » sur « Automatiquement au déverrouillage »",
                                                        "Set \"Allow accessories to connect\" to \"Automatically When Unlocked\""), avertissement: true)
                            .help(L("Sinon macOS peut bloquer le Mac cible quand il redémarre pendant la restauration. Ce réglage reste protégé quand ce Mac est verrouillé, et l'app l'empêche de se verrouiller pendant la restauration. macOS ne laisse pas une app vérifier ce réglage.",
                                     "Otherwise macOS may block the target Mac when it restarts during the restore. This setting stays protected while this Mac is locked, and the app keeps it from locking during the restore. macOS doesn't let an app check this setting."))
                        // Ancre « Security » : section qui contient ce réglage (PrivacySecurity.searchTerms).
                        Button(L("Ouvrir ce réglage", "Open this setting")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security")!)
                        }
                        .controlSize(.small)
                    }
                    LigneVerif(ok: true, texte: L("Veille et verrouillage de ce Mac bloqués pendant la restauration", "Sleep and lock of this Mac blocked during the restore"))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            } label: {
                HStack {
                    Text(L("Avant de commencer", "Before you start")).font(.headline)
                    Button(L("Revérifier", "Check again")) { Task { await c.verifierTout() } }.buttonStyle(.link).font(.callout)
                }
            }

            Section(numero: 1, titre: L("Branche le câble", "Connect the cable")) {
                HStack {
                    ImageMac(modele: modele).frame(width: 34, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(modele.nom).fontWeight(.medium)
                        Text(modele.detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Button(L("Changer", "Change")) { choisi = false }.buttonStyle(.link).disabled(occupe)
                }
                HStack(alignment: .center, spacing: 18) {
                    SchemaPorts(modele: modele)
                    Text(LocalizedStringKey(L("Branche le câble USB-C sur le port **DFU**.", "Plug the USB-C cable into the **DFU** port.")))
                }
            }

            Section(numero: 2, titre: L("Passe-le en mode DFU", "Put it in DFU mode")) {
                HStack(spacing: 12) {
                    Button(L("Mettre en DFU", "Enter DFU")) { Task { await c.mettreEnDFU() } }
                        .disabled(occupe || !c.configurator)
                    if let mac = c.macs.first {
                        Label(L("\(mac.type) en DFU", "\(mac.type) in DFU"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Text(L("Aucun Mac en DFU pour l'instant.", "No Mac in DFU yet.")).foregroundStyle(.secondary)
                    }
                }
                DisclosureGroup(L("Ça ne marche pas ? DFU manuel", "Not working? Manual DFU")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey(L("**MacBook**, éteint :", "**MacBook**, turned off:")))
                        Text(LocalizedStringKey(L("1. Maintiens **⌃ ⌥** (à gauche) **+ ⇧** (à droite) **+ ⏻** pendant 10 s.", "1. Hold **⌃ ⌥** (left) **+ ⇧** (right) **+ ⏻** for 10 s.")))
                        Text(LocalizedStringKey(L("2. Relâche tout sauf **⏻**, garde-le encore 10 s.", "2. Release everything except **⏻**, keep holding it for 10 more s.")))
                        Text(LocalizedStringKey(L("**Mac de bureau** : débranche-le, maintiens **⏻**, rebranche-le, relâche après 3 s.", "**Desktop Mac**: unplug it, hold **⏻**, plug it back in, release after 3 s."))).padding(.top, 4)
                        Text(L("L'écran reste noir : c'est normal.", "The screen stays black: that's normal.")).foregroundStyle(.secondary).padding(.top, 4)
                    }
                    .font(.callout).padding(.top, 4)
                }
                .font(.callout)
            }

            Section(numero: 3, titre: L("Efface et réinstalle macOS", "Erase and reinstall macOS")) {
                Button(L("Effacer et restaurer", "Erase and restore"), role: .destructive) { confirmer = true }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(occupe || c.macs.count != 1)
                if let p = c.progression {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: min(max(p, 0), 1))
                        Text("\(c.etapeRestauration) — \(Int(p * 100)) %").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }

            etat

            VStack(alignment: .leading, spacing: 8) {
                Toggle(L("Afficher le journal", "Show log"), isOn: $journalVisible).toggleStyle(.switch).controlSize(.small)
                if journalVisible { vueJournal }
            }
            }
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
            Button(L("Effacer et restaurer", "Erase and restore"), role: .destructive) { Task { await c.effacer() } }
            Button(L("Annuler", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("Toutes les données de \(c.macs.first?.type ?? "ce Mac") seront définitivement perdues, puis la dernière version de macOS sera installée.",
                    "All data on \(c.macs.first?.type ?? "this Mac") will be permanently lost, then the latest version of macOS will be installed."))
        }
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
    precondition(candidatsDFU(p).map(\.rid) == [1, 0])

    let liste = #"{"Output":{"0xB2":{"deviceType":"iPhone15,2"},"0xA1":{"deviceType":"Mac15,12"}},"Devices":["0xA1","0xB2"]}"#
    precondition(appareilsCfgutil(liste).filter(\.estMac).map(\.ecid) == ["0xA1"])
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

    precondition(plusRecente("v0.2", que: "0.1") && plusRecente("V0.10", que: "0.9") && plusRecente("1.0", que: "0.9"))
    precondition(!plusRecente("v0.1", que: "0.1") && !plusRecente("0.1", que: "0.2"))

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
    let absentes = modeles.filter { imagesSysteme[$0.image] == nil }.map(\.id)
    if !absentes.isEmpty { print("Images absentes sur ce macOS (icône simple à la place) : \(absentes)") }
    enFrancais = false
    precondition(diagnosticDFU("User canceled. (-128)").contains("password") && diagnosticRestauration(reel).contains("4042"))
    print("selftest OK")
}
