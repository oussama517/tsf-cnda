import Foundation

/// Le seul point où le parcours en mémoire rencontre le contrat serveur.
///
/// `FRONTEND_606B_CONTRACT.md` interdit qu'un DTO dépende d'un type
/// `Prototype*`. L'inverse est permis, et c'est ce qui rend la bascule
/// progressive possible : la conversion vit ici, dans `Features/`, et le noyau
/// ignore tout de l'interface.
///
/// Fonction PURE : ni réseau, ni disque, ni PDFKit. Tout ce qui peut se tromper
/// de champ se décide ici, donc se prouve par des tests qui n'ouvrent rien.
enum PrototypeB2DraftAdapter {

    /// Convertit une facture du parcours en payload de matérialisation.
    ///
    /// `beneficiaryID` est l'identifiant SERVEUR du patient : la rubrique
    /// Patients est seule habilitée à créer une identité, le parcours de
    /// facturation ne fait que compléter sa fiche.
    static func payload(
        invoiceID: UUID?,
        beneficiaryID: UUID,
        invoice: PrototypeInvoice,
        details: PrototypeB2PatientDetails,
        prescription: PrototypePrescription?,
        transports: [PrototypeTransport],
        company: PrototypeB2CompanyProfile
    ) -> B2DraftPayload {

        let ordered = transports
        let first = ordered.first

        return B2DraftPayload(
            invoiceID: invoiceID,
            beneficiary: beneficiary(from: details, id: beneficiaryID),
            insured: insured(from: details),
            prescriber: prescriber(from: prescription),
            prescription: prescriptionPayload(from: prescription),
            // Conducteur et véhicule sont rattachés au trajet, pas à la
            // facture : rien ne dit que l'aller et le retour ont été assurés
            // par la même voiture. Le premier trajet sert de référence, faute
            // d'un modèle par trajet dans le parcours actuel.
            driver: driver(from: first),
            vehicle: vehicle(from: first),
            transports: ordered.map(transport(from:)),
            invoice: invoicePayload(from: invoice, company: company, transports: ordered)
        )
    }

    // MARK: - Personnes

    private static func beneficiary(
        from details: PrototypeB2PatientDetails, id: UUID
    ) -> B2DraftPayload.Beneficiary {
        B2DraftPayload.Beneficiary(
            id: id,
            birthName: nil,
            nir: trimmedOrNil(details.beneficiaryNIR),
            birthDate: B2DraftDate.day(details.beneficiaryBirthDate),
            // Le rang de naissance vaut 1 sauf jumeaux déclarés ; les consignes
            // du cahier de test le fixent explicitement à 1.
            birthRank: 1,
            address: nil,
            postalCode: nil,
            paymentCenter: trimmedOrNil(details.paymentCenterName),
            mutualSection: trimmedOrNil(details.paymentCenterNumber),
            amGrandRegime: nil,
            amCaisse: nil,
            amCentre: nil,
            thirdPartyAccident: nil,
            thirdPartyAccidentOn: nil
        )
    }

    /// L'assuré n'est transmis QUE s'il diffère du bénéficiaire.
    ///
    /// Recopier l'identité du bénéficiaire créerait une seconde personne à
    /// l'identique, et le formulaire imprimerait deux noms là où il n'y en a
    /// qu'un.
    private static func insured(from details: PrototypeB2PatientDetails) -> B2DraftPayload.Insured? {
        guard details.hasDifferentInsured else { return nil }
        return B2DraftPayload.Insured(
            id: nil,
            firstName: details.insuredFirstName.trimmed,
            lastName: details.insuredLastName.trimmed,
            birthName: trimmedOrNil(details.insuredBirthName),
            nir: trimmedOrNil(details.insuredNIR),
            birthDate: nil
        )
    }

    private static func prescriber(from prescription: PrototypePrescription?) -> B2DraftPayload.Prescriber? {
        guard let prescription else { return nil }
        return B2DraftPayload.Prescriber(
            id: nil,
            firstName: prescription.prescriberFirstName.trimmed,
            lastName: prescription.prescriberLastName.trimmed,
            // Les identifiants réglementaires sont NUMÉRIQUES : le serveur
            // impose 9 chiffres pour l'AM et 11 pour le RPPS. Un préfixe de
            // saisie comme « AM- » ferait échouer la contrainte.
            amNumber: digitsOrNil(prescription.prescriberAMNumber),
            rpps: digitsOrNil(prescription.prescriberRPPSNumber),
            structureName: trimmedOrNil(prescription.prescriberStructure),
            structureIdentifier: digitsOrNil(prescription.prescriberStructureIdentifier),
            structureIdentifierKind: prescription.prescriberStructureIdentifierType
                .trimmed.lowercased().isEmpty ? nil
                : prescription.prescriberStructureIdentifierType.trimmed.lowercased()
        )
    }

    private static func prescriptionPayload(
        from prescription: PrototypePrescription?
    ) -> B2DraftPayload.Prescription? {
        guard let prescription else { return nil }
        return B2DraftPayload.Prescription(
            number: trimmedOrNil(prescription.label),
            issuedOn: B2DraftDate.day(prescription.date),
            validUntil: B2DraftDate.day(prescription.validityEnd),
            onlineNumber: trimmedOrNil(prescription.onlinePrescriptionNumber),
            fund: trimmedOrNil(prescription.fund),
            mutual: trimmedOrNil(prescription.mutual),
            exemptionCode: trimmedOrNil(prescription.exemptionCode),
            coverageRate: prescription.fundShare
        )
    }

    // MARK: - Moyens

    private static func driver(from transport: PrototypeTransport?) -> B2DraftPayload.Driver? {
        guard let transport, !transport.driver.trimmed.isEmpty else { return nil }
        // Le parcours saisit un nom complet dans un seul champ. Le serveur en
        // attend deux : le dernier mot est le prénom par convention d'affichage
        // « NOM Prénom », le reste est le nom.
        let parts = transport.driver.trimmed.split(separator: " ").map(String.init)
        let firstName = parts.count > 1 ? parts.last! : ""
        let lastName = parts.count > 1 ? parts.dropLast().joined(separator: " ") : transport.driver.trimmed
        return B2DraftPayload.Driver(
            id: nil, firstName: firstName, lastName: lastName, licenceNumber: nil
        )
    }

    private static func vehicle(from transport: PrototypeTransport?) -> B2DraftPayload.Vehicle? {
        guard let transport, !transport.vehicleRegistration.trimmed.isEmpty else { return nil }
        let insee = transport.departureINSEE.trimmed
        return B2DraftPayload.Vehicle(
            id: nil,
            registration: transport.vehicleRegistration.trimmed.uppercased(),
            adsNumber: digitsOrNil(transport.adsNumber),
            isTpmr: transport.isTPMR,
            adsInsee: insee.isEmpty ? nil : insee,
            // Le département se lit sur les deux premiers caractères du code
            // commune, Corse comprise.
            adsDepartment: insee.count >= 2 ? String(insee.prefix(2)) : nil,
            adsLocalOrganisme: insee.count >= 3 ? String(insee.prefix(3)) : nil
        )
    }

    // MARK: - Trajets

    private static func transport(from trip: PrototypeTransport) -> B2DraftPayload.Transport {
        B2DraftPayload.Transport(
            id: nil,
            originAddress: joined(trip.departureAddress, trip.departurePostalCity),
            destinationAddress: joined(trip.arrivalAddress, trip.arrivalPostalCity),
            departureAt: B2DraftDate.instant(trip.departureDate),
            arrivalAt: B2DraftDate.instant(trip.arrivalDate),
            direction: trip.direction.trimmed.lowercased().hasPrefix("ret") ? "retour" : "aller",
            originInsee: trimmedOrNil(trip.departureINSEE),
            destinationInsee: trimmedOrNil(trip.arrivalINSEE),
            originFiness: trimmedOrNil(trip.departureFINESS),
            destinationFiness: trimmedOrNil(trip.arrivalFINESS),
            passengerCount: max(1, trip.passengerCount),
            isSoloLongDistance: trip.soloOver30KM,
            distanceKm: trip.distance,
            emptyLegHospitalisation: trip.emptyHospitalReturn,
            kmRateCents: cents(trip.kilometerRate),
            localSupplementCode: supplementCode(trip.localSupplementCode),
            tollBadgeNumber: trimmedOrNil(trip.tollBadgeNumber),
            tollCents: cents(trip.toll),
            isTpmr: trip.isTPMR,
            attestation: attestation(from: trip)
        )
    }

    /// L'attestation n'est transmise que si elle a été RECUEILLIE.
    ///
    /// En envoyer une par défaut attesterait à la place du patient, ce qui est
    /// exactement ce que le formulaire cherche à empêcher.
    private static func attestation(from trip: PrototypeTransport) -> B2DraftPayload.Attestation? {
        guard trip.attestationConfirmed || trip.unableToSign else { return nil }
        return B2DraftPayload.Attestation(
            place: trimmedOrNil(trip.patientAttestationPlace),
            attestedOn: B2DraftDate.day(trip.patientAttestationDate),
            signatureImpossible: trip.unableToSign,
            sharedTransportRefused: trip.refusesShared
        )
    }

    /// « Aucun » n'est pas un code de barème : c'est l'absence de supplément.
    private static func supplementCode(_ raw: String) -> String? {
        let value = raw.trimmed
        guard ["01", "02", "03"].contains(value) else { return nil }
        return value
    }

    // MARK: - Facture

    private static func invoicePayload(
        from invoice: PrototypeInvoice,
        company: PrototypeB2CompanyProfile,
        transports: [PrototypeTransport]
    ) -> B2DraftPayload.Invoice {
        // Le refus du transport partagé se constate sur les TRAJETS : c'est là
        // qu'il est recueilli, à la fin de chacun. Le serveur refuse d'ailleurs
        // qu'il diverge entre la facture et ses trajets.
        let refused = !transports.isEmpty && transports.allSatisfy(\.refusesShared)
        let attested = transports.first { $0.attestationConfirmed || $0.unableToSign }

        return B2DraftPayload.Invoice(
            title: "Transport sanitaire",
            copy: {
                switch invoice.copy {
                case .insurer: "organisme"
                case .insured: "assure"
                case .taxi:    "taxi"
                }
            }(),
            forfaitKind: invoice.forfaitCode.trimmed.lowercased() == "fx2" ? "fx2" : "fx1",
            coverageRate: invoice.coverageRate,
            // Refuser le transport partagé impose le paiement direct sans
            // dispense : c'est le texte du formulaire, et le serveur le
            // contraint. Envoyer autre chose ferait rejeter l'écriture.
            advanceWaiver: refused ? "aucune" : {
                switch invoice.advanceMode {
                case .none:    "aucune"
                case .total:   "totale"
                case .partial: "partielle"
                }
            }(),
            directPayment: refused ? true : invoice.directPayment,
            sharedTransportRefused: refused,
            subrogation: invoice.subrogationAuthorized,
            localSupplementDetail: transports
                .map(\.supplementDetails)
                .filter { !$0.trimmed.isEmpty }
                .joined(separator: " · "),
            attestationCity: attested.map { $0.patientAttestationPlace.trimmed }
                ?? company.defaultSignaturePlace.trimmed,
            attestationOn: B2DraftDate.day(attested?.patientAttestationDate),
            issuedOn: B2DraftDate.day(invoice.date)
        )
    }

    // MARK: - Conversions

    /// Les euros saisis deviennent des centimes ENTIERS.
    ///
    /// Le formulaire imprime « dépense réelle = organisme + assuré » ; un
    /// arrondi binaire romprait cette identité au centime près, et le serveur
    /// refuserait la ligne.
    static func cents(_ value: Double) -> Int? {
        guard value > 0 else { return nil }
        return Int((value * 100).rounded())
    }

    static func trimmedOrNil(_ value: String) -> String? {
        let trimmed = value.trimmed
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Ne garde que les chiffres d'un identifiant réglementaire.
    static func digitsOrNil(_ value: String) -> String? {
        let digits = value.filter(\.isNumber)
        return digits.isEmpty ? nil : digits
    }

    private static func joined(_ first: String, _ second: String) -> String? {
        let parts = [first.trimmed, second.trimmed].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
