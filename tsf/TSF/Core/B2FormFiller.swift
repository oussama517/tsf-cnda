import Foundation

/// Le remplissage du 606b : un instantané figé en valeurs de champs.
///
/// Fonction PURE. Aucun accès au disque, au réseau, à PDFKit ni à une vue. Tout
/// ce qui peut être faux dans une facture se décide ici, et se prouve donc par
/// des tests qui n'ouvrent aucun fichier.
enum B2FormFiller {

    /// Un ou deux trajets : la page principale les porte. Plus de deux : la zone
    /// « Transport effectué » reste VIDE, la case « transports multiples » est
    /// cochée et tous les trajets vont en annexe (CDC § 10.1, CR CNDA du 25/11/2026).
    static func mainTrips(of snapshot: B2InvoiceSnapshot) -> [B2InvoiceSnapshot.Transport] {
        let trips = snapshot.orderedTransports
        return trips.count > 2 ? [] : trips
    }

    static func annexTrips(of snapshot: B2InvoiceSnapshot, sheet: Int) -> [B2InvoiceSnapshot.Transport] {
        let trips = snapshot.orderedTransports
        guard trips.count > 2 else { return [] }
        let start = sheet * 10
        guard start < trips.count else { return [] }
        return Array(trips[start..<min(start + 10, trips.count)])
    }

    /// Le supplément local d'un trajet, en euros (CR CNDA : « ce sont les montants,
    /// en euros, qui sont attendus »), le tarif de base avant abattement.
    static func supplementAmount(_ trip: B2InvoiceSnapshot.Transport) -> String {
        guard let cents = trip.localSupplementCents, cents > 0 else { return "" }
        return B2Format.euros(cents)
    }

    /// Le détail des suppléments locaux, TRAJET PAR TRAJET (CR CNDA du 30/11/2026 :
    /// « le détail des suppléments locaux doit préciser le détail de chaque trajet »).
    ///
    /// `firstNumber` est le numéro du premier trajet de la liste dans la facture : un
    /// feuillet d'annexe numérote ses trajets à la suite des feuillets précédents.
    /// Un trajet sans supplément n'apparaît pas. Exemple :
    /// « Trajet n° 1 : 01 = 7,11 € ; Trajet n° 2 : 01 + 03 = 18,22 € ».
    static func supplementDetail(of trips: [B2InvoiceSnapshot.Transport], firstNumber: Int = 1) -> String {
        var parts: [String] = []
        for (offset, trip) in trips.enumerated() {
            guard let cents = trip.localSupplementCents, cents > 0 else { continue }
            let codes = (trip.localSupplementCode ?? "")
                .split(whereSeparator: { !$0.isNumber })
                .map(String.init)
                .joined(separator: " + ")
            let amount = B2Format.euros(cents)
            let label = "Trajet n° \(firstNumber + offset)"
            parts.append(codes.isEmpty ? "\(label) : \(amount)" : "\(label) : \(codes) = \(amount)")
        }
        return parts.joined(separator: " ; ")
    }

    // MARK: - Page principale

    static func mainPageValues(
        for snapshot: B2InvoiceSnapshot,
        timeZone: TimeZone = TimeZone(identifier: "Europe/Paris") ?? .gmt
    ) -> B2FormValues {
        var values = B2FormValues()
        let invoice = snapshot.invoice
        let company = snapshot.company
        let beneficiary = snapshot.beneficiary

        // --- Volet et identification du document ---------------------------
        // Un seul volet est actif : trois cases cochées feraient trois
        // documents contradictoires portant le même numéro.
        switch invoice.copy {
        case "organisme": values.checked.insert("volet_organisme")
        case "assure":    values.checked.insert("volet_assure")
        default:          values.checked.insert("volet_taxi")
        }
        // Cases à chiffres (CR CNDA du 30/11/2026) : JJMMAAAA, une case par chiffre ; le
        // numéro de facture est celui du fichier B2 (9 chiffres, 002026167).
        values.text["date_facture"] = B2Format.dayDigits(invoice.issuedOn)
        values.text["numero_facture"] = B2Format.boxedNumber(
            invoice.number, boxes: B2DigitBoxes.count(of: "numero_facture"))
        if company.b2AgreementNumber?.trimmed.isEmpty == false {
            values.checked.insert("teletransmission_b2_sefi")
        }

        // --- Bénéficiaire, assuré, accident --------------------------------
        values.text["beneficiaire_nom_prenoms"] = B2Format.name(
            first: beneficiary.firstName, last: beneficiary.lastName, birth: beneficiary.birthName)
        values.text["beneficiaire_immatriculation"] = B2Format.nir(beneficiary.nir)
        values.text["beneficiaire_date_naissance"] = B2Format.dayDigits(beneficiary.birthDate)
        values.text["centre_paiement_nom_numero"] =
            [beneficiary.paymentCenter, beneficiary.mutualSection]
                .compactMap { $0?.trimmed.isEmpty == false ? $0 : nil }
                .joined(separator: " — ")

        if let insured = snapshot.insured {
            values.text["assure_nom_prenoms"] = B2Format.name(
                first: insured.firstName, last: insured.lastName, birth: insured.birthName)
            values.text["assure_immatriculation"] = B2Format.nir(insured.nir)
        } else {
            // Le bénéficiaire EST l'assuré : les cases restent vides plutôt que
            // de recopier une identité, ce qui laisserait croire à deux
            // personnes distinctes.
            values.text["assure_nom_prenoms"] = ""
            values.text["assure_immatriculation"] = ""
        }

        // Les deux cases s'excluent, et la date ne s'imprime que sur « oui ».
        if beneficiary.thirdPartyAccident {
            values.checked.insert("accident_tiers_oui")
            values.text["accident_date"] = B2Format.day(beneficiary.thirdPartyAccidentOn)
        } else {
            values.checked.insert("accident_tiers_non")
            values.text["accident_date"] = ""
        }

        // --- Prescription et prescripteur ----------------------------------
        let prescriber = snapshot.prescription?.prescriber
        values.text["prescripteur_nom_prenoms"] = prescriber.map {
            B2Format.name(first: $0.firstName, last: $0.lastName, birth: nil)
        } ?? ""
        values.text["prescripteur_numero_am"] = B2Format.digits(prescriber?.amNumber)
        values.text["prescripteur_numero_rpps"] = B2Format.digits(prescriber?.rpps)
        values.text["structure_raison_sociale"] = prescriber?.structureName ?? ""
        // Le formulaire attend la valeur ET son type : un numéro seul ne dit
        // pas s'il s'agit d'un AM, d'un FINESS ou d'un SIRET.
        values.text["structure_identifiant"] = {
            guard let identifier = prescriber?.structureIdentifier, !identifier.trimmed.isEmpty else { return "" }
            guard let kind = prescriber?.structureIdentifierKind, !kind.trimmed.isEmpty else { return identifier }
            return "\(kind.uppercased()) \(identifier)"
        }()
        values.text["prescription_en_ligne_numero"] = snapshot.prescription?.onlineNumber ?? ""

        // --- Les deux lignes de trajet -------------------------------------
        let trips = mainTrips(of: snapshot)
        // La case est DÉRIVÉE du nombre de trajets, jamais saisie.
        if snapshot.orderedTransports.count > 2 { values.checked.insert("transports_multiples") }

        for (index, prefix) in ["aller", "retour"].enumerated() {
            let trip = index < trips.count ? trips[index] : nil
            values.merge(tripValues(trip, prefix: prefix, timeZone: timeZone))
        }

        // --- Tarification ---------------------------------------------------
        // Le détail ne figure QUE sur la facture ou sur son annexe, selon ce qui est rempli
        // (CR CNDA du 30/11/2026) : au-delà de deux trajets, les trajets vont en annexe et
        // le détail aussi ; la page principale n'en porte alors aucun.
        values.text["detail_supplements_locaux"] =
            snapshot.orderedTransports.count > 2 ? "" : supplementDetail(of: trips)
        values.text["nombre_total_trajets"] = String(snapshot.orderedTransports.count)
        // FX1 et FX2 s'excluent.
        if invoice.forfaitKind == "fx2" {
            values.checked.insert("forfait_fx2")
        } else {
            values.checked.insert("forfait_fx1")
        }
        values.text["taux_prise_en_charge"] = invoice.coverageRate.map { "\($0) %" } ?? ""

        // Les cinq lignes du formulaire, dans l'ordre imprimé. Un compartiment
        // absent de l'instantané s'imprime à zéro : une case vide se lirait
        // comme un oubli de saisie.
        let byCode = Dictionary(uniqueKeysWithValues: snapshot.lines.map { ($0.code, $0) })
        let mapping: [(component: String, code: String)] = [
            ("forfait", "fx"), ("tarif_kilometrique", "kxn"),
            ("supplement_local", "sx1"), ("peage", "pea"), ("tpmr", "tmr")
        ]
        for (component, code) in mapping {
            let line = byCode[code]
            values.text["\(component)_depense_reelle"] = B2Format.euros(line?.baseCents ?? 0)
            values.text["\(component)_part_organisme"] = B2Format.euros(line?.organismeCents ?? 0)
            values.text["\(component)_part_assure"]    = B2Format.euros(line?.insuredCents ?? 0)
        }

        values.text["montant_total_facture"]   = B2Format.euros(snapshot.totals.baseCents)
        values.text["montant_total_organisme"] = B2Format.euros(snapshot.totals.organismeCents)
        values.text["montant_total_assure"]    = B2Format.euros(snapshot.totals.insuredCents)

        // Dispense et paiement direct : le refus du transport partagé impose le
        // paiement direct sans dispense, ce que le serveur contraint déjà.
        // CR CNDA du 11/12/2026 (cas 16, maternité à 100 %) : une dispense « partielle » est
        // incohérente quand la part de l'assuré est nulle — l'organisme règle tout et l'assuré
        // n'avance rien. Le papier porte alors « totale ». Le fichier B2 n'est pas touché : son
        // destinataire du règlement reste celui de l'Annexe 30.
        let partAssureNulle = snapshot.totals.insuredCents == 0 && snapshot.totals.organismeCents > 0
        switch invoice.advanceWaiver {
        case "totale":    values.checked.insert("dispense_avance_totale")
        case "partielle":
            values.checked.insert(partAssureNulle ? "dispense_avance_totale" : "dispense_avance_partielle")
        default: break
        }
        if invoice.directPayment { values.checked.insert("paiement_direct") }

        // --- Entreprise ------------------------------------------------------
        values.text["entreprise_raison_sociale"] = company.name
        values.text["entreprise_adresse"] = company.postalLine
        // Le lieu et la date de SIGNATURE viennent du bloc dédié : les
        // confondre avec l'attestation du patient ferait imprimer une date pour
        // l'autre, alors que le formulaire porte deux blocs « Fait à … le … »
        // séparés et remplis à des moments différents.
        values.text["entreprise_fait_a"] =
            snapshot.companySignature?.place ?? company.signatureCity ?? ""
        values.text["entreprise_date"] = B2Format.day(snapshot.companySignature?.signedOn)
        values.text["entreprise_identifiant"] = company.amNumber ?? ""
        // La signature du transporteur est un TRACÉ, apposé par le moteur de
        // rendu depuis l'actif privé de la facture. Le champ texte reste vide :
        // y écrire un nom vaudrait signature dactylographiée, ce que le
        // formulaire n'admet pas.
        values.text["entreprise_signature"] = ""

        // --- Attestation du patient ------------------------------------------
        if invoice.sharedTransportRefused { values.checked.insert("refus_transport_partage") }
        values.text["attestation_fait_a"] = snapshot.insuredAttestation?.place ?? ""
        values.text["attestation_date"] = B2Format.day(snapshot.insuredAttestation?.attestedOn)
        values.text["attestation_signature"] = ""
        if snapshot.insuredAttestation?.signatureImpossible == true {
            values.checked.insert("impossibilite_signer")
        }

        return values
    }

    /// Une ligne de trajet de la page principale.
    ///
    /// Un trajet absent laisse la ligne VIDE plutôt que de recopier le
    /// précédent : une facture qui invente un retour serait fausse.
    private static func tripValues(
        _ trip: B2InvoiceSnapshot.Transport?,
        prefix: String,
        timeZone: TimeZone
    ) -> B2FormValues {
        var values = B2FormValues()
        guard let trip else {
            values.text["\(prefix)_date"] = ""
            values.text["\(prefix)_depart_heure_adresse_insee_finess"] = ""
            values.text["\(prefix)_arrivee_heure_adresse_insee_finess"] = ""
            for suffix in B2FormField.mainTripSuffixes { values.text["\(prefix)_\(suffix)"] = "" }
            return values
        }

        values.text["\(prefix)_date"] = B2Format.day(trip.departureAt, timeZone: timeZone)
        values.text["\(prefix)_depart_heure_adresse_insee_finess"] = B2Format.waypoint(
            time: B2Format.time(trip.departureAt, timeZone: timeZone),
            address: trip.originAddress, insee: trip.originInsee, finess: trip.originFiness)
        values.text["\(prefix)_arrivee_heure_adresse_insee_finess"] = B2Format.waypoint(
            time: B2Format.time(trip.arrivalAt, timeZone: timeZone),
            address: trip.destinationAddress, insee: trip.destinationInsee, finess: trip.destinationFiness)

        values.text["\(prefix)_majoration"] = Self.surchargeLabel(trip.surchargeKind)
        values.text["\(prefix)_nb_patients"] = String(trip.passengerCount)
        values.text["\(prefix)_trajet_seul_30km"] = trip.isSoloLongDistance ? "Oui" : "Non"
        values.text["\(prefix)_abattement_transport_partage"] =
            trip.sharedDiscountPercent > 0 ? "\(trip.sharedDiscountPercent) %" : ""
        values.text["\(prefix)_distance_km"] = B2Format.kilometres(trip.distanceKm)
        values.text["\(prefix)_conducteur"] = trip.driver?.printedName ?? ""
        values.text["\(prefix)_immatriculation_vehicule"] = trip.vehicle?.registration ?? ""
        values.text["\(prefix)_numero_ads"] = trip.vehicle?.adsNumber ?? ""
        // CR CNDA 15/12 (cahier § 5.1.4, points 012 et 023) : « aller ou retour à vide » et
        // « TPMR » sont laissées vides ou valorisées par « X » — jamais « Oui »/« Non ».
        values.text["\(prefix)_trajet_vide_hospitalisation"] = trip.emptyLegHospitalisation ? "X" : ""
        values.text["\(prefix)_tarif_km"] = trip.kmRateCents.map(B2Format.euros) ?? ""
        // Le supplément est imprimé en EUROS ; les numéros de barème figurent au
        // « Détail des suppléments locaux ».
        values.text["\(prefix)_supplement_local"] = supplementAmount(trip)
        values.text["\(prefix)_numero_telepeage"] = trip.tollBadgeNumber ?? ""
        values.text["\(prefix)_peage"] = trip.tollCents > 0 ? B2Format.euros(trip.tollCents) : ""
        values.text["\(prefix)_tpmr"] = trip.isTpmr ? "X" : ""
        return values
    }

    static func surchargeLabel(_ kind: String?) -> String {
        switch kind {
        case "nuit":  "N"
        case "ferie": "F"
        default:      ""
        }
    }

    // MARK: - Feuillets d'annexe

    /// Les valeurs d'un feuillet d'annexe. `sheet` est indexé à partir de zéro.
    ///
    /// Les lignes inutilisées sont explicitement VIDÉES : un feuillet cloné
    /// conserverait sinon les valeurs du précédent, et dix trajets fantômes
    /// s'imprimeraient.
    static func annexPageValues(
        for snapshot: B2InvoiceSnapshot,
        sheet: Int,
        timeZone: TimeZone = TimeZone(identifier: "Europe/Paris") ?? .gmt
    ) -> B2FormValues {
        var values = B2FormValues()
        let invoice = snapshot.invoice
        let trips = annexTrips(of: snapshot, sheet: sheet)

        values.text["annexe_numero_facture"] = B2Format.boxedNumber(
            invoice.number, boxes: B2DigitBoxes.count(of: "annexe_numero_facture"))
        values.text["annexe_feuillet_numero"] = "\(sheet + 1) / \(max(snapshot.annexSheetCount, 1))"
        values.text["annexe_immatriculation"] = B2Format.nir(snapshot.beneficiary.nir)
        values.text["annexe_personne_transportee"] = B2Format.name(
            first: snapshot.beneficiary.firstName,
            last: snapshot.beneficiary.lastName,
            birth: snapshot.beneficiary.birthName)
        values.text["annexe_assure_nom_prenoms"] = snapshot.insured.map {
            B2Format.name(first: $0.firstName, last: $0.lastName, birth: $0.birthName)
        } ?? ""
        values.text["annexe_entreprise_numero_am"] = B2Format.digits(snapshot.company.amNumber)
        // Le cachet permanent de la société, distinct de la signature manuelle
        // du transporteur : le confondre reviendrait à signer d'avance.
        values.text["annexe_entreprise_cachet"] = ""

        for index in 1...10 {
            let trip = index <= trips.count ? trips[index - 1] : nil
            values.merge(annexTripValues(trip, index: index, timeZone: timeZone))
        }

        // Détail trajet par trajet, numéroté à la suite des feuillets précédents.
        values.text["annexe_detail_supplements_locaux"] =
            supplementDetail(of: trips, firstNumber: sheet * 10 + 1)
        if invoice.subrogation { values.checked.insert("annexe_subrogation") }
        if invoice.sharedTransportRefused { values.checked.insert("annexe_refus_transport_partage") }
        // L'attestation du feuillet n'est cochée que si TOUS les trajets qu'il
        // porte ont été attestés : une case cochée pour un trajet non attesté
        // attesterait à la place du patient.
        if !trips.isEmpty, trips.allSatisfy({ $0.attestation?.attestedOn != nil }) {
            values.checked.insert("annexe_attestation")
        }
        values.text["annexe_fait_a"] = snapshot.insuredAttestation?.place ?? ""
        values.text["annexe_date"] = B2Format.day(snapshot.insuredAttestation?.attestedOn)
        values.text["annexe_signature"] = ""
        if trips.contains(where: { $0.attestation?.signatureImpossible == true }) {
            values.checked.insert("annexe_impossibilite_signer")
        }
        return values
    }

    private static func annexTripValues(
        _ trip: B2InvoiceSnapshot.Transport?,
        index: Int,
        timeZone: TimeZone
    ) -> B2FormValues {
        var values = B2FormValues()
        let prefix = "annexe_trajet_\(index)_"
        guard let trip else {
            for suffix in B2FormField.annexTripSuffixes { values.text[prefix + suffix] = "" }
            return values
        }

        values.text[prefix + "date"] = B2Format.day(trip.departureAt, timeZone: timeZone)
        values.text[prefix + "depart"] = B2Format.waypoint(
            time: B2Format.time(trip.departureAt, timeZone: timeZone),
            address: trip.originAddress, insee: trip.originInsee, finess: trip.originFiness)
        values.text[prefix + "arrivee"] = B2Format.waypoint(
            time: B2Format.time(trip.arrivalAt, timeZone: timeZone),
            address: trip.destinationAddress, insee: trip.destinationInsee, finess: trip.destinationFiness)
        values.text[prefix + "majoration"] = surchargeLabel(trip.surchargeKind)
        values.text[prefix + "nb_patients"] = String(trip.passengerCount)
        values.text[prefix + "trajet_seul_30km"] = trip.isSoloLongDistance ? "Oui" : "Non"
        values.text[prefix + "abattement"] =
            trip.sharedDiscountPercent > 0 ? "\(trip.sharedDiscountPercent) %" : ""
        values.text[prefix + "distance_km"] = B2Format.kilometres(trip.distanceKm)
        values.text[prefix + "conducteur"] = trip.driver?.printedName ?? ""
        values.text[prefix + "immatriculation"] = trip.vehicle?.registration ?? ""
        values.text[prefix + "numero_ads"] = trip.vehicle?.adsNumber ?? ""
        values.text[prefix + "trajet_vide_hospitalisation"] = trip.emptyLegHospitalisation ? "X" : ""
        values.text[prefix + "tarif_km"] = trip.kmRateCents.map(B2Format.euros) ?? ""
        values.text[prefix + "supplement_local"] = supplementAmount(trip)
        values.text[prefix + "numero_telepeage"] = trip.tollBadgeNumber ?? ""
        values.text[prefix + "peage"] = trip.tollCents > 0 ? B2Format.euros(trip.tollCents) : ""
        values.text[prefix + "tpmr"] = trip.isTpmr ? "X" : ""
        return values
    }
}

private extension B2FormValues {
    mutating func merge(_ other: B2FormValues) {
        text.merge(other.text) { _, new in new }
        checked.formUnion(other.checked)
    }
}
