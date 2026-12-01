import XCTest
@testable import TSF

/// L'adaptateur qui convertit la saisie du parcours en payload serveur.
///
/// Hors ligne, sans fichier, sans PDFKit : c'est ici que se décide ce qui
/// tombera dans chaque champ du 606b, donc c'est ici que cela se prouve.
///
/// Les identités sont fictives : `SOURCE_REFERENCES.md` interdit de recopier
/// celles de la vidéo ou du PDF d'exemple.
@MainActor
final class B2DraftTests: XCTestCase {

    private let beneficiaryID = UUID()

    private func makeTransport(
        direction: String = "Aller",
        supplement: String = "Aucun",
        toll: Double = 0,
        tpmr: Bool = false,
        passengers: Int = 1,
        refusesShared: Bool = false,
        attested: Bool = true,
        unableToSign: Bool = false
    ) -> PrototypeTransport {
        var trip = PrototypeTransport(
            id: UUID(), patientID: beneficiaryID, prescriptionID: UUID(),
            label: "Aller", direction: direction,
            departureDate: Date(timeIntervalSince1970: 1_787_000_000),
            arrivalDate: Date(timeIntervalSince1970: 1_787_002_100),
            driver: "MARTIN Claire", vehicle: "Berline",
            departureTitle: "Domicile", departureAddress: "3 rue des Peupliers",
            departurePostalCity: "99000 Villeneuve",
            arrivalTitle: "Hôpital", arrivalAddress: "Centre hospitalier",
            arrivalPostalCity: "99000 Villeneuve",
            forfait: "FX1", distance: 12.4, passengerCount: passengers,
            toll: toll, isTPMR: tpmr, isSolo: false, refusesShared: refusesShared,
            isSigned: true, amount: 0
        )
        trip.departureINSEE = "99001"
        trip.arrivalINSEE = "99002"
        trip.arrivalFINESS = "990000111"
        trip.vehicleRegistration = "zz-999-zz"
        trip.adsNumber = "ADS-099-412"
        trip.kilometerRate = 1.20
        trip.localSupplementCode = supplement
        trip.attestationConfirmed = attested
        trip.unableToSign = unableToSign
        trip.patientAttestationPlace = "Villeneuve"
        return trip
    }

    private func makeInvoice(
        transports: [PrototypeTransport],
        advance: PrototypeAdvanceMode = .total,
        copy: PrototypeInvoiceCopy = .insurer
    ) -> PrototypeInvoice {
        var invoice = PrototypeInvoice(
            id: UUID(), number: "F-2026-777", patientID: beneficiaryID,
            prescriptionID: UUID(), transportIDs: transports.map(\.id),
            date: Date(timeIntervalSince1970: 1_787_000_000),
            total: 0, balance: 0, status: "Brouillon",
            rejected: false, pecIntegrated: false
        )
        invoice.advanceMode = advance
        invoice.copy = copy
        invoice.coverageRate = 65
        invoice.forfaitCode = "FX1"
        return invoice
    }

    private func makeDetails(differentInsured: Bool = false) -> PrototypeB2PatientDetails {
        var details = PrototypeB2PatientDetails()
        details.beneficiaryNIR = "299999900000071"
        details.beneficiaryBirthDate = Date(timeIntervalSince1970: -374_000_000)
        details.paymentCenterName = "CPAM fictive"
        details.paymentCenterNumber = "0101"
        details.hasDifferentInsured = differentInsured
        if differentInsured {
            details.insuredLastName = "Berger"
            details.insuredFirstName = "Camille"
            details.insuredNIR = "199999900000023"
        }
        return details
    }

    private func makePrescription() -> PrototypePrescription {
        PrototypePrescription(
            id: UUID(), patientID: beneficiaryID, label: "P-0001",
            date: Date(timeIntervalSince1970: 1_785_000_000),
            prescriber: "Dr NGUYEN", doctor: "Dr NGUYEN", fund: "CPAM fictive",
            plannedTransports: 2, completedTransports: 1, validityEnd: nil,
            mutual: "Mutuelle fictive", mutualMemberNumber: "M-1",
            insuranceNature: "Maladie", proofNature: "Carte Vitale",
            exemptionCode: "4", fundShare: 65, mutualShare: 35, oldConvention: false
        )
    }

    private func makePayload(
        transports: [PrototypeTransport]? = nil,
        details: PrototypeB2PatientDetails? = nil,
        prescription: PrototypePrescription? = nil,
        invoiceOverride: PrototypeInvoice? = nil
    ) -> B2DraftPayload {
        let trips = transports ?? [makeTransport()]
        return PrototypeB2DraftAdapter.payload(
            invoiceID: nil,
            beneficiaryID: beneficiaryID,
            invoice: invoiceOverride ?? makeInvoice(transports: trips),
            details: details ?? makeDetails(),
            prescription: prescription ?? makePrescription(),
            transports: trips,
            company: PrototypeB2CompanyProfile()
        )
    }

    // MARK: - Bénéficiaire et assuré

    func testBeneficiaryCarriesTheServerIdentifierAndItsB2Fields() {
        let payload = makePayload()
        XCTAssertEqual(payload.beneficiary.id, beneficiaryID)
        XCTAssertEqual(payload.beneficiary.nir, "299999900000071")
        XCTAssertEqual(payload.beneficiary.paymentCenter, "CPAM fictive")
        // Les consignes du cahier de test fixent le rang de naissance à 1.
        XCTAssertEqual(payload.beneficiary.birthRank, 1)
    }

    func testInsuredIsOmittedWhenTheBeneficiaryIsTheInsured() {
        // Recopier l'identité du bénéficiaire créerait une seconde personne à
        // l'identique, et le formulaire imprimerait deux noms pour une seule.
        XCTAssertNil(makePayload().insured)
    }

    func testInsuredIsSentOnlyWhenItDiffers() {
        let payload = makePayload(details: makeDetails(differentInsured: true))
        let insured = try? XCTUnwrap(payload.insured)
        XCTAssertEqual(insured?.lastName, "Berger")
        XCTAssertEqual(insured?.nir, "199999900000023")
        XCTAssertNil(insured?.id, "Un assuré nouveau ne porte pas d’identifiant serveur.")
    }

    // MARK: - Identifiants réglementaires

    func testRegulatoryIdentifiersAreReducedToTheirDigits() {
        // Le serveur impose 9 chiffres pour l'AM et 11 pour le RPPS. Un préfixe
        // de saisie comme « AM- » ferait échouer la contrainte, et le message
        // d'erreur ne dirait pas lequel des champs est en cause.
        let payload = makePayload()
        XCTAssertEqual(payload.prescriber?.amNumber, "750000123")
        XCTAssertEqual(payload.prescriber?.rpps, "10009999999")
        XCTAssertEqual(payload.prescriber?.structureIdentifier, "750000999")
        XCTAssertEqual(payload.prescriber?.structureIdentifierKind, "finess")
        XCTAssertEqual(payload.vehicle?.adsNumber, "099412")
    }

    func testAmountsBecomeIntegerCents() {
        XCTAssertEqual(PrototypeB2DraftAdapter.cents(1.20), 120)
        XCTAssertEqual(PrototypeB2DraftAdapter.cents(8.00), 800)
        // 0,07 € en binaire vaut 0,070000000000000007 : l'arrondi doit tomber
        // sur 7 centimes, pas sur 6.
        XCTAssertEqual(PrototypeB2DraftAdapter.cents(0.07), 7)
        // Zéro n'est pas un montant : la case reste vide.
        XCTAssertNil(PrototypeB2DraftAdapter.cents(0))
    }

    // MARK: - Trajets

    func testTripCarriesWhatOnlyTheDriverCanObserve() {
        let payload = makePayload(transports: [makeTransport(toll: 8, tpmr: true)])
        let trip = payload.transports[0]
        XCTAssertEqual(trip.direction, "aller")
        XCTAssertEqual(trip.originInsee, "99001")
        XCTAssertEqual(trip.destinationFiness, "990000111")
        XCTAssertEqual(trip.distanceKm, 12.4)
        XCTAssertEqual(trip.kmRateCents, 120)
        XCTAssertEqual(trip.tollCents, 800)
        XCTAssertTrue(trip.isTpmr == true)
        // L'adresse et la commune sont réunies : le formulaire n'a qu'une case.
        XCTAssertEqual(trip.originAddress, "3 rue des Peupliers, 99000 Villeneuve")
    }

    func testReturnDirectionIsRecognised() {
        let payload = makePayload(transports: [makeTransport(direction: "Retour")])
        XCTAssertEqual(payload.transports[0].direction, "retour")
    }

    func testNoAmountEverLeavesTheDevice() throws {
        // Le § 9.2 du cahier des charges range les montants calculés parmi les
        // données non forçables. Les seuls chiffres transmis sont observés :
        // distance, passagers, péage, tarif kilométrique.
        let data = try JSONEncoder().encode(makePayload())
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        for forbidden in ["base_cents", "organisme_cents", "insured_cents", "amount_cents"] {
            XCTAssertFalse(json.contains(forbidden), "Le payload transporte « \(forbidden) ».")
        }
    }

    // MARK: - Supplément local

    func testSupplementIsACodeAndNeverTheWordNone() {
        // « Aucun » est l'absence de supplément, pas un code de barème : le
        // serveur n'accepte que 01, 02 ou 03.
        XCTAssertNil(makePayload().transports[0].localSupplementCode)
        let withCode = makePayload(transports: [makeTransport(supplement: "01")])
        XCTAssertEqual(withCode.transports[0].localSupplementCode, "01")
    }

    // MARK: - Attestation

    func testAttestationIsSentOnlyWhenItWasCollected() {
        // En envoyer une par défaut attesterait à la place du patient.
        let notCollected = makePayload(transports: [makeTransport(attested: false)])
        XCTAssertNil(notCollected.transports[0].attestation)

        let collected = makePayload(transports: [makeTransport(attested: true)])
        XCTAssertEqual(collected.transports[0].attestation?.place, "Villeneuve")
        XCTAssertEqual(collected.transports[0].attestation?.signatureImpossible, false)
    }

    func testInabilityToSignCountsAsCollected() {
        let payload = makePayload(transports: [makeTransport(attested: false, unableToSign: true)])
        XCTAssertEqual(payload.transports[0].attestation?.signatureImpossible, true)
    }

    // MARK: - Règle des cas non passants

    func testRefusingSharedTransportForcesDirectPaymentWithoutWaiver() {
        // Cas NP 02 du cahier de test : refuser le transport partagé implique
        // de payer directement le transporteur, sans dispense d'avance. Le
        // serveur pose la même contrainte ; envoyer autre chose ferait rejeter
        // l'écriture entière.
        let trips = [makeTransport(refusesShared: true)]
        let payload = makePayload(
            transports: trips,
            invoiceOverride: makeInvoice(transports: trips, advance: .total))

        XCTAssertEqual(payload.invoice.sharedTransportRefused, true)
        XCTAssertEqual(payload.invoice.advanceWaiver, "aucune")
        XCTAssertEqual(payload.invoice.directPayment, true)
    }

    func testRefusalIsReadFromTheTripsNotFromTheInvoice() {
        // Le refus se recueille à la fin de CHAQUE transport. Le serveur refuse
        // que le drapeau de la facture diverge de ses trajets.
        let mixed = [makeTransport(refusesShared: true), makeTransport(refusesShared: false)]
        let payload = makePayload(transports: mixed,
                                  invoiceOverride: makeInvoice(transports: mixed))
        XCTAssertEqual(payload.invoice.sharedTransportRefused, false,
                       "Un refus partiel n’en est pas un.")
    }

    func testAdvanceWaiverIsCarriedWhenSharingIsNotRefused() {
        let payload = makePayload()
        XCTAssertEqual(payload.invoice.advanceWaiver, "totale")
        XCTAssertEqual(payload.invoice.sharedTransportRefused, false)
    }

    // MARK: - Volet

    func testInvoiceCopyIsTranslatedToTheServerVocabulary() {
        let trips = [makeTransport()]
        for (copy, expected) in [(PrototypeInvoiceCopy.insurer, "organisme"),
                                 (.insured, "assure"),
                                 (.taxi, "taxi")] {
            let payload = makePayload(
                transports: trips,
                invoiceOverride: makeInvoice(transports: trips, copy: copy))
            XCTAssertEqual(payload.invoice.copy, expected)
        }
    }

    // MARK: - Sérialisation

    func testDatesAreSerialisedWithAnExplicitTimeZone() throws {
        // Une heure sans fuseau se déplacerait d'une heure deux fois par an, et
        // la majoration de nuit avec elle.
        let payload = makePayload()
        let departure = try XCTUnwrap(payload.transports[0].departureAt)
        XCTAssertTrue(departure.contains("T"), "L’horodatage n’est pas ISO 8601 : \(departure)")
        XCTAssertTrue(departure.hasSuffix("Z") || departure.contains("+") || departure.contains("-"),
                      "L’horodatage ne porte pas de fuseau : \(departure)")

        let issued = try XCTUnwrap(payload.invoice.issuedOn)
        XCTAssertEqual(issued.count, 10, "Une date de facture s’écrit AAAA-MM-JJ : \(issued)")
    }

    func testPayloadOmitsWhatWasNotFilled() throws {
        // `nil` et chaîne vide ne disent pas la même chose au serveur : la
        // fonction garde la valeur en base quand le champ n'est pas fourni, et
        // l'écraserait par du vide sinon.
        var details = makeDetails()
        details.paymentCenterName = "   "
        let payload = makePayload(details: details)
        XCTAssertNil(payload.beneficiary.paymentCenter)
    }

    // MARK: - Refus hors ligne

    func testOfflineDraftRefusesRatherThanApproximates() async {
        // Fabriquer une facture locale reviendrait à décider seul de montants
        // qui finiraient sur un document réglementaire.
        let repository = UnavailableB2DraftRepository()
        await XCTAssertThrowsErrorAsync(try await repository.materialise(makePayload())) { error in
            XCTAssertEqual(error as? B2DraftError, .unavailable)
        }
    }

    func testDraftErrorsAreExplainedInBusinessTerms() {
        XCTAssertTrue(B2DraftError.invoiceFrozen.errorDescription?.contains("validée") == true)
        XCTAssertTrue(B2DraftError.beneficiaryNotFound.errorDescription?.contains("bénéficiaire") == true)
        XCTAssertTrue(B2DraftError.unavailable.errorDescription?.contains("hors ligne") == true)
    }
}

/// Les référentiels de caisses et de mutuelles.
///
/// La partie hors ligne se prouve seule ; le reste est éprouvé contre la pile
/// réelle dans `SupabaseReferenceIntegrationTests`.
@MainActor
final class ReferenceTests: XCTestCase {

    private func makeFund(regime: String = "01", caisse: String = "348",
                          centre: String = "9881") -> HealthFundDTO {
        HealthFundDTO(id: UUID(), name: "CPAM fictive",
                      grandRegime: regime, caisse: caisse, centre: centre,
                      department: "75", supportsTeletransmission: true, isActive: true)
    }

    func testFundDecodesTheServerColumns() throws {
        let json = """
        [{"id":"b0000000-0000-0000-0000-000000000001","name":"CPAM de Paris",
          "grand_regime":"01","caisse":"348","centre":"9881","department":"75",
          "supports_teletransmission":true,"is_active":true}]
        """.data(using: .utf8)!
        let fund = try XCTUnwrap(try JSONDecoder().decode([HealthFundDTO].self, from: json).first)
        XCTAssertEqual(fund.name, "CPAM de Paris")
        XCTAssertEqual(fund.grandRegime, "01")
        XCTAssertEqual(fund.centre, "9881")
        XCTAssertTrue(fund.supportsTeletransmission)
    }

    func testAFundWithoutCodesCannotRouteAnInvoice() {
        // Une caisse sans régime ni caisse ne peut pas acheminer le type 2.
        // Le dire avant la préparation du lot évite un fichier rejeté en bloc.
        XCTAssertTrue(makeFund().canRoute)
        XCTAssertFalse(makeFund(regime: "", caisse: "").canRoute)
        XCTAssertFalse(makeFund(caisse: "").canRoute)
    }

    func testRoutingLabelReadsAsTheTripletOrSaysItIsMissing() {
        XCTAssertEqual(makeFund().routingLabel, "01-348-9881")
        XCTAssertEqual(makeFund(centre: "").routingLabel, "01-348")
        XCTAssertEqual(makeFund(regime: "", caisse: "").routingLabel, "acheminement incomplet")
    }

    func testMutualCarriesTheTwoZonesOfTheB2Record() throws {
        let json = """
        [{"id":"b1000000-0000-0000-0000-000000000001","name":"Mutuelle Générale",
          "contract_type":"07","oc_number":"OC0000001","is_active":true}]
        """.data(using: .utf8)!
        let mutual = try XCTUnwrap(try JSONDecoder().decode([MutualDTO].self, from: json).first)
        // Zones 117-118 et 119-128 du type 2, jusqu'ici laissées à blanc.
        XCTAssertEqual(mutual.contractType, "07")
        XCTAssertEqual(mutual.ocNumber, "OC0000001")
    }

    func testOfflineReferencesRefuseRatherThanReturnAnEmptyList() async {
        // Une liste vide se lirait « aucune caisse enregistrée » et pousserait
        // à en recréer une, alors que la cause est l'absence de réseau.
        let repository = UnavailableReferenceRepository()
        await XCTAssertThrowsErrorAsync(try await repository.healthFunds()) { error in
            XCTAssertEqual(error as? ReferenceError, .unavailable)
        }
        await XCTAssertThrowsErrorAsync(try await repository.mutuals()) { error in
            XCTAssertEqual(error as? ReferenceError, .unavailable)
        }
    }

    func testReferenceErrorsNameTheFieldToCorrect() {
        XCTAssertTrue(ReferenceError.invalidRoutingCode.errorDescription?.contains("2 chiffres") == true)
        XCTAssertTrue(ReferenceError.duplicateFund.errorDescription?.contains("déjà enregistrée") == true)
        XCTAssertTrue(ReferenceError.stillReferenced.errorDescription?.contains("prescriptions") == true)
    }
}
