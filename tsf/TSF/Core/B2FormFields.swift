import Foundation
import CoreGraphics

/// Les 278 champs canoniques du modèle `606b-09/2025`, et rien d'autre.
///
/// Le contrat de `ACROFORM_FIELD_MAP.md` a été confronté au modèle réel : 278
/// noms attendus, 278 présents, aucun écart dans un sens ni dans l'autre. Les
/// noms sont donc énumérés ici plutôt que devinés à l'ouverture du fichier :
/// un champ qui disparaîtrait d'une révision du formulaire doit faire ÉCHOUER
/// le rendu, pas produire une facture silencieusement incomplète.
enum B2FormField {
    /// Les 18 cases à cocher. Toutes utilisent `/Off` et `/Yes`.
    static let checkboxes: Set<String> = [
        "volet_organisme", "volet_assure", "volet_taxi", "teletransmission_b2_sefi",
        "accident_tiers_non", "accident_tiers_oui", "transports_multiples",
        "forfait_fx1", "forfait_fx2",
        "dispense_avance_totale", "dispense_avance_partielle", "paiement_direct",
        "refus_transport_partage", "impossibilite_signer",
        "annexe_subrogation", "annexe_refus_transport_partage",
        "annexe_attestation", "annexe_impossibilite_signer"
    ]

    /// Les suffixes des deux lignes de la page principale.
    static let mainTripSuffixes = [
        "majoration", "nb_patients", "trajet_seul_30km",
        "abattement_transport_partage", "distance_km", "conducteur",
        "immatriculation_vehicule", "numero_ads", "trajet_vide_hospitalisation",
        "tarif_km", "supplement_local", "numero_telepeage", "peage", "tpmr"
    ]

    /// Les 17 suffixes des dix lignes d'annexe.
    static let annexTripSuffixes = [
        "date", "depart", "arrivee", "majoration", "nb_patients",
        "trajet_seul_30km", "abattement", "distance_km", "conducteur",
        "immatriculation", "numero_ads", "trajet_vide_hospitalisation",
        "tarif_km", "supplement_local", "numero_telepeage", "peage", "tpmr"
    ]

    static let pricingComponents = ["forfait", "tarif_kilometrique", "supplement_local", "peage", "tpmr"]
    static let pricingColumns = ["depense_reelle", "part_organisme", "part_assure"]

    /// Les 93 champs de la page principale.
    static let mainPage: Set<String> = {
        var names: Set<String> = [
            "volet_organisme", "volet_assure", "volet_taxi", "date_facture",
            "numero_facture", "teletransmission_b2_sefi",
            "beneficiaire_nom_prenoms", "beneficiaire_immatriculation",
            "beneficiaire_date_naissance", "centre_paiement_nom_numero",
            "assure_nom_prenoms", "assure_immatriculation",
            "accident_tiers_non", "accident_tiers_oui", "accident_date",
            "prescripteur_nom_prenoms", "prescripteur_numero_am",
            "prescripteur_numero_rpps", "structure_raison_sociale",
            "structure_identifiant", "prescription_en_ligne_numero",
            "transports_multiples",
            "detail_supplements_locaux", "nombre_total_trajets",
            "forfait_fx1", "forfait_fx2", "taux_prise_en_charge",
            "montant_total_facture", "montant_total_organisme", "montant_total_assure",
            "dispense_avance_totale", "dispense_avance_partielle", "paiement_direct",
            "entreprise_raison_sociale", "entreprise_adresse", "entreprise_fait_a",
            "entreprise_date", "entreprise_identifiant", "entreprise_signature",
            "refus_transport_partage", "attestation_fait_a", "attestation_date",
            "attestation_signature", "impossibilite_signer"
        ]
        for prefix in ["aller", "retour"] {
            names.insert("\(prefix)_date")
            names.insert("\(prefix)_depart_heure_adresse_insee_finess")
            names.insert("\(prefix)_arrivee_heure_adresse_insee_finess")
            for suffix in mainTripSuffixes { names.insert("\(prefix)_\(suffix)") }
        }
        for component in pricingComponents {
            for column in pricingColumns { names.insert("\(component)_\(column)") }
        }
        return names
    }()

    /// Les 185 champs de la page d'annexe.
    static let annexPage: Set<String> = {
        var names: Set<String> = [
            "annexe_numero_facture", "annexe_feuillet_numero", "annexe_immatriculation",
            "annexe_personne_transportee", "annexe_assure_nom_prenoms",
            "annexe_entreprise_numero_am", "annexe_entreprise_cachet",
            "annexe_detail_supplements_locaux", "annexe_subrogation",
            "annexe_refus_transport_partage", "annexe_attestation",
            "annexe_fait_a", "annexe_date", "annexe_signature",
            "annexe_impossibilite_signer"
        ]
        for index in 1...10 {
            for suffix in annexTripSuffixes { names.insert("annexe_trajet_\(index)_\(suffix)") }
        }
        return names
    }()

    static let all: Set<String> = mainPage.union(annexPage)
}

/// Les valeurs à porter sur UNE page du formulaire.
///
/// Le remplissage est séparé du rendu : cette structure se calcule et se teste
/// sans PDFKit, sans fichier et sans écran. C'est là que se joue la
/// correction de la facture, pas dans le dessin.
struct B2FormValues: Equatable, Sendable {
    var text: [String: String] = [:]
    var checked: Set<String> = []

    /// Les champs effectivement renseignés, cases comprises.
    var fieldNames: Set<String> { Set(text.keys).union(checked) }
}

// MARK: - Mise en forme

/// Les conversions imprimées sur le formulaire, isolées pour être éprouvées.
///
/// Aucune vue ne construit ces chaînes : `ACROFORM_FIELD_MAP.md` l'interdit
/// explicitement, et une mise en forme dupliquée dans une vue divergerait à la
/// première correction.
enum B2Format {
    /// Les centimes tels que le formulaire les imprime : virgule décimale et
    /// symbole euro. Jamais de flottant en amont — l'entier arrive du serveur.
    static func euros(_ cents: Int) -> String {
        let sign = cents < 0 ? "-" : ""
        let absolute = abs(cents)
        return "\(sign)\(absolute / 100),\(String(format: "%02d", absolute % 100)) €"
    }

    /// Une date ISO du serveur en date française. Une chaîne non conforme est
    /// rendue telle quelle : la masquer ferait disparaître une anomalie.
    static func day(_ iso: String?) -> String {
        guard let iso, iso.count >= 10 else { return "" }
        let parts = iso.prefix(10).split(separator: "-")
        // Le contrôle porte sur la FORME, pas seulement sur le nombre de
        // morceaux : « pas-une-date » se découpe aussi en trois, et se serait
        // imprimé « da/une/pas » — une anomalie déguisée en date.
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return iso }
        return "\(parts[2])/\(parts[1])/\(parts[0])"
    }

    static func day(_ date: Date?, timeZone: TimeZone) -> String {
        guard let date else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day else { return "" }
        return String(format: "%02d/%02d/%04d", d, m, y)
    }

    static func time(_ date: Date?, timeZone: TimeZone) -> String {
        guard let date else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.hour, .minute], from: date)
        guard let h = c.hour, let m = c.minute else { return "" }
        return String(format: "%02dh%02d", h, m)
    }

    /// Distance imprimée en kilomètres, une décimale.
    static func kilometres(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }

    /// Le champ composite heure + adresse + INSEE + FINESS.
    ///
    /// Le formulaire ne prévoit qu'une case pour ces quatre informations. Les
    /// séparer par un point médian les garde lisibles et relisibles à
    /// l'instruction du dossier, alors qu'une concaténation nue serait
    /// ambiguë.
    static func waypoint(time: String, address: String?, insee: String?, finess: String?) -> String {
        var parts: [String] = []
        if !time.isEmpty { parts.append(time) }
        if let address, !address.trimmed.isEmpty { parts.append(address.trimmed) }
        if let insee, !insee.trimmed.isEmpty { parts.append("INSEE \(insee.trimmed)") }
        if let finess, !finess.trimmed.isEmpty { parts.append("FINESS \(finess.trimmed)") }
        return parts.joined(separator: " · ")
    }

    /// Le NIR imprimé par groupes, comme les cases du formulaire l'attendent.
    static func nir(_ value: String?) -> String {
        guard let value else { return "" }
        // Chiffres et lettres : le département corse du NIR s'écrit 2A ou 2B.
        return value.filter { $0.isASCII && ($0.isNumber || $0.isLetter) }
    }

    /// Les chiffres seuls : une case ne porte ni espace, ni tiret, ni barre.
    static func digits(_ value: String?) -> String {
        (value ?? "").filter { $0.isASCII && $0.isNumber }
    }

    /// Un numéro porté par `boxes` cases : chiffres seuls, complétés de zéros à
    /// gauche (le numéro de facture du fichier B2 compte 9 chiffres : 002026167).
    /// Un numéro plus long que les cases est rendu tel quel, jamais tronqué.
    static func boxedNumber(_ value: String?, boxes: Int) -> String {
        let d = digits(value)
        guard !d.isEmpty else { return "" }
        return d.count >= boxes ? d : String(repeating: "0", count: boxes - d.count) + d
    }

    /// Une date ISO du serveur en JJMMAAAA, une case par chiffre, sans barre.
    /// Une chaîne non conforme est rendue telle quelle (voir `day(_:)`).
    static func dayDigits(_ iso: String?) -> String {
        let printed = day(iso)
        return printed.count == 10 ? printed.replacingOccurrences(of: "/", with: "") : printed
    }

    static func name(first: String, last: String, birth: String?) -> String {
        var printed = "\(last.uppercased()) \(first)".trimmed
        if let birth, !birth.trimmed.isEmpty, birth.uppercased() != last.uppercased() {
            printed += " (née \(birth.uppercased()))"
        }
        return printed
    }
}

/// Les cases à chiffres du 606b-09/2025, mesurées sur le fond officiel
/// (`606b-09-2025.pdf`) : abscisses de début et de fin de chaque case, en points PDF.
///
/// CR CNDA du 30/11/2026 : « les digits doivent être renseignés dans les cases
/// correspondantes ». Le modèle AcroForm ne porte aucun peigne (`/Comb`), et les
/// cases du NIR sont groupées 1-2-2-2-3-3-2 avec des intervalles irréguliers : un
/// texte continu chevauche les cases. Chaque chiffre est donc dessiné au centre de
/// SA case, d'après ces mesures.
///
/// Valeurs relevées sur le fond (pages 1 et 2) ; si le modèle change, son empreinte
/// (`B2FormRenderer.templateSHA256`) change et ces mesures sont à refaire.
enum B2DigitBoxes {
    static let boxes: [String: [(min: CGFloat, max: CGFloat)]] = [
        "numero_facture": [(305.0, 316.1), (318.2, 329.3), (331.1, 342.2), (344.3, 355.4), (357.2, 368.3), (370.4, 381.5), (383.3, 394.4), (396.5, 407.6), (409.5, 420.5)],
        "date_facture": [(102.0, 113.1), (115.2, 126.3), (131.7, 142.8), (144.9, 156.0), (161.5, 172.5), (174.6, 185.7), (187.6, 198.7), (200.7, 211.8)],
        "beneficiaire_immatriculation": [(127.4, 138.4), (143.8, 154.9), (157.0, 168.1), (173.5, 184.6), (186.7, 197.8), (203.2, 214.3), (216.4, 227.5), (233.0, 244.0), (246.3, 257.4), (259.5, 270.6), (276.1, 287.1), (289.4, 300.5), (302.6, 313.7), (324.3, 335.4), (337.4, 348.5)],
        "beneficiaire_date_naissance": [(107.8, 118.9), (120.9, 132.0), (133.9, 145.0), (147.1, 158.1), (160.0, 171.1), (173.2, 184.3), (186.1, 197.2), (199.3, 210.4)],
        "assure_immatriculation": [(127.4, 138.4), (143.8, 154.9), (157.0, 168.1), (173.5, 184.6), (186.7, 197.8), (203.2, 214.3), (216.4, 227.5), (233.0, 244.0), (246.3, 257.4), (259.5, 270.6), (276.1, 287.1), (289.4, 300.5), (302.6, 313.7), (324.3, 335.4), (337.4, 348.5)],
        "prescripteur_numero_am": [(66.4, 77.4), (79.5, 90.6), (92.5, 103.5), (105.6, 116.7), (118.6, 129.7), (131.7, 142.8), (144.7, 155.8), (157.9, 168.9), (170.8, 181.9)],
        "prescripteur_numero_rpps": [(75.0, 86.1), (88.2, 99.3), (101.1, 112.2), (114.3, 125.4), (127.2, 138.3), (140.4, 151.5), (153.3, 164.4), (166.5, 177.6), (179.5, 190.5), (192.4, 203.5), (205.6, 216.7)],
        "annexe_numero_facture": [(325.0, 336.1), (338.2, 349.3), (351.1, 362.2), (364.3, 375.4), (377.2, 388.3), (390.4, 401.5), (403.3, 414.4), (416.5, 427.6), (429.5, 440.5)],
        "annexe_immatriculation": [(126.9, 138.0), (143.4, 154.5), (156.6, 167.6), (173.1, 184.2), (186.3, 197.4), (202.8, 213.9), (216.0, 227.1), (232.5, 243.6), (245.9, 257.0), (259.1, 270.2), (275.6, 286.7), (289.0, 300.1), (302.2, 313.3), (323.8, 334.9), (337.0, 348.1)],
        "annexe_entreprise_numero_am": [(663.0, 674.1), (676.2, 687.3), (689.2, 700.2), (702.3, 713.4), (715.3, 726.4), (728.4, 739.5), (741.4, 752.5), (754.6, 765.6), (767.5, 778.6)],
        "entreprise_identifiant": [(342.9, 354.0), (356.1, 367.2), (369.1, 380.1), (382.2, 393.3), (395.2, 406.3), (408.3, 419.4), (421.3, 432.4), (434.5, 445.5), (447.4, 458.5)],
    ]

    /// Ordonnée (repère UIKit, origine en haut de la page) du trait du bas des cases de chaque champ.
    ///
    /// Les champs du modèle AcroForm ne sont pas alignés sur les cases imprimées, et l'écart varie de
    /// −0,6 pt (RPPS) à −9 pt (n° AM de l'annexe) : centrer les chiffres sur le champ les faisait flotter
    /// au-dessus des cases ou tomber sur leur trait (CR CNDA du 30/11/2026 : « les digits doivent être
    /// renseignés dans les cases correspondantes »). Les chiffres se posent à `digitGap` au-dessus de ce trait.
    static let lineY: [String: CGFloat] = [
        "numero_facture": 89.5,
        "date_facture": 89.5,
        "beneficiaire_immatriculation": 164.4,
        "beneficiaire_date_naissance": 178.1,
        "assure_immatriculation": 228.9,
        "prescripteur_numero_am": 294.0,
        "prescripteur_numero_rpps": 307.6,
        "entreprise_identifiant": 667.9
    ]

    /// Distance entre la base d'un chiffre et le trait du bas de sa case, en points.
    static let digitGap: CGFloat = 2.2

    /// Les champs dont la valeur est faite de chiffres seuls, un par case.
    static func isBoxed(_ fieldName: String) -> Bool { boxes[fieldName] != nil }

    /// Le nombre de cases d'un champ (0 s'il n'en a pas).
    static func count(of fieldName: String) -> Int { boxes[fieldName]?.count ?? 0 }
}

/// Éléments IMPRIMÉS de la page principale du 606b, mesurés sur le fond officiel (`606b-09-2025.pdf`) : les
/// widgets du modèle AcroForm ne sont pas alignés sur eux, et l'écart varie d'un champ à l'autre (de 0 à
/// 9 pt). Le texte et les coches se posent donc sur ces mesures, en repère UIKit (origine en haut de la page).
/// L'annexe n'est pas concernée : elle reste placée d'après ses widgets.
enum B2PrintedGeometry {
    /// Carré imprimé de chaque case à cocher de la page principale.
    static let checkboxes: [String: CGRect] = [
        "volet_organisme": CGRect(x: 172.6, y: 67.6, width: 8.3, height: 8.2),
        "volet_assure": CGRect(x: 364.2, y: 67.6, width: 8.3, height: 8.2),
        "volet_taxi": CGRect(x: 546.3, y: 67.6, width: 8.3, height: 8.2),
        "teletransmission_b2_sefi": CGRect(x: 546.3, y: 81.2, width: 8.3, height: 8.3),
        "accident_tiers_non": CGRect(x: 273.2, y: 234.3, width: 8.3, height: 8.2),
        "accident_tiers_oui": CGRect(x: 300.7, y: 234.3, width: 8.2, height: 8.2),
        "transports_multiples": CGRect(x: 410.7, y: 322.5, width: 8.3, height: 8.2),
        "forfait_fx1": CGRect(x: 39.8, y: 514.1, width: 8.3, height: 8.2),
        "forfait_fx2": CGRect(x: 39.8, y: 535.7, width: 8.3, height: 8.3),
        "dispense_avance_totale": CGRect(x: 220.0, y: 638.0, width: 8.3, height: 8.2),
        "dispense_avance_partielle": CGRect(x: 265.7, y: 638.0, width: 8.2, height: 8.2),
        "paiement_direct": CGRect(x: 547.2, y: 639.0, width: 8.3, height: 8.2),
        "refus_transport_partage": CGRect(x: 415.3, y: 756.0, width: 8.3, height: 8.2),
        "impossibilite_signer": CGRect(x: 547.2, y: 769.1, width: 8.3, height: 8.2)
    ]

    /// Ordonnée du trait pointillé imprimé sous chaque champ texte : le texte se pose `leaderGap` au-dessus,
    /// au lieu de le traverser.
    static let leaderY: [String: CGFloat] = [
        "beneficiaire_nom_prenoms": 143.5,
        "assure_nom_prenoms": 207.9,
        "prescripteur_nom_prenoms": 279.9,
        "structure_raison_sociale": 279.9,
        "structure_identifiant": 293.6,
        "prescription_en_ligne_numero": 307.3,
        "detail_supplements_locaux": 476.4,
        "entreprise_raison_sociale": 680.7,
        "entreprise_adresse": 694.4
    ]
    static let leaderGap: CGFloat = 1.8

    /// Cellule ou cadre imprimé dans lequel le texte est centré verticalement. Les lignes du tableau de
    /// tarification dérivaient de 2 à 5 pt vers le bas du haut au bas du tableau.
    static let cells: [String: CGRect] = {
        var c: [String: CGRect] = [
            "nombre_total_trajets": CGRect(x: 335.3, y: 479.9, width: 41.4, height: 12.2),
            "taux_prise_en_charge": CGRect(x: 112.3, y: 569.0, width: 64.6, height: 17.4),
            "montant_total_facture": CGRect(x: 129.2, y: 607.9, width: 47.7, height: 20.5),
            "montant_total_organisme": CGRect(x: 320.4, y: 607.9, width: 47.5, height: 20.5),
            "montant_total_assure": CGRect(x: 507.8, y: 607.7, width: 47.5, height: 20.3)
        ]
        let lignes: [(String, CGFloat, CGFloat)] = [
            ("forfait", 529.8, 542.9), ("tarif_kilometrique", 542.9, 556.0), ("supplement_local", 556.0, 569.1),
            ("peage", 569.1, 582.1), ("tpmr", 582.1, 595.2)
        ]
        let colonnes: [(String, CGFloat)] = [("depense_reelle", 301.8), ("part_organisme", 386.5), ("part_assure", 471.2)]
        for (composant, haut, bas) in lignes {
            for (colonne, x) in colonnes {
                c["\(composant)_\(colonne)"] = CGRect(x: x, y: haut, width: 83.4, height: bas - haut)
            }
        }
        // Tableau « Transport effectué » : lignes aller et retour de l'en-tête (date, départ, arrivée), puis des
        // dix-sept colonnes du second tableau. Les widgets du modèle tombaient 1,5 pt (en-tête) à 4,5 pt (second
        // tableau) trop bas : le texte collait au trait du haut ou du bas de sa cellule.
        let enTete: [(String, CGFloat, CGFloat)] = [
            ("date", 69.5, 99.0), ("depart_heure_adresse_insee_finess", 99.0, 312.3),
            ("arrivee_heure_adresse_insee_finess", 312.3, 555.1)
        ]
        let lignesEnTete: [(String, CGFloat, CGFloat)] = [("aller", 369.7, 386.6), ("retour", 386.6, 403.6)]
        for (ligne, haut, bas) in lignesEnTete {
            for (colonne, gauche, droite) in enTete {
                c["\(ligne)_\(colonne)"] = CGRect(x: gauche, y: haut, width: droite - gauche, height: bas - haut)
            }
        }
        let colonnesTrajet: [(String, CGFloat, CGFloat)] = [
            ("majoration", 69.5, 104.8), ("nb_patients", 104.8, 132.7), ("trajet_seul_30km", 132.8, 167.4),
            ("abattement_transport_partage", 167.6, 211.1), ("distance_km", 211.1, 244.4),
            ("conducteur", 244.4, 281.2), ("immatriculation_vehicule", 281.3, 328.7),
            ("numero_ads", 328.7, 353.5), ("trajet_vide_hospitalisation", 353.5, 398.2),
            ("tarif_km", 398.2, 422.6), ("supplement_local", 422.6, 460.1),
            ("numero_telepeage", 460.3, 500.2), ("peage", 500.2, 531.4), ("tpmr", 531.4, 555.1)
        ]
        let lignesTrajet: [(String, CGFloat, CGFloat)] = [("aller", 431.5, 445.7), ("retour", 445.7, 459.9)]
        for (ligne, haut, bas) in lignesTrajet {
            for (colonne, gauche, droite) in colonnesTrajet {
                c["\(ligne)_\(colonne)"] = CGRect(x: gauche, y: haut, width: droite - gauche, height: bas - haut)
            }
        }
        return c
    }()
}
