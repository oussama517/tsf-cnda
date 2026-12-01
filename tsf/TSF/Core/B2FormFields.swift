import Foundation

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
        return value.filter { !$0.isWhitespace }
    }

    static func name(first: String, last: String, birth: String?) -> String {
        var printed = "\(last.uppercased()) \(first)".trimmed
        if let birth, !birth.trimmed.isEmpty, birth.uppercased() != last.uppercased() {
            printed += " (née \(birth.uppercased()))"
        }
        return printed
    }
}
