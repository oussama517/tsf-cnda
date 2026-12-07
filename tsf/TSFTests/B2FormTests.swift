import XCTest
import CryptoKit
import PDFKit
@testable import TSF

/// Tests du moteur 606b.
///
/// Le mappage est une fonction pure : la majorité de ces tests n'ouvre aucun
/// fichier. Deux d'entre eux rendent réellement le PDF, parce que la promesse
/// « aplati, sans champ modifiable » ne se prouve pas autrement.
///
/// Aucune donnée du PDF d'exemple rempli n'est reprise : les identités sont
/// fictives, comme `SOURCE_REFERENCES.md` l'exige.
final class B2FormTests: XCTestCase {

    // MARK: - Accès au modèle

    /// Le modèle est une ressource de l'APPLICATION, pas du bundle de tests.
    ///
    /// Ce bundle n'a pas d'application hôte : `Bundle.main` y désigne le
    /// lanceur de tests, qui n'embarque aucune ressource. Le fichier est donc
    /// lu depuis le dépôt, à partir du chemin de ce source. Ajouter la
    /// ressource à la cible de tests aurait dupliqué un fichier de 583 Ko dans
    /// le bundle et touché la configuration Xcode, que la passation gèle.
    private func templateData() throws -> Data {
        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent().deletingLastPathComponent()
        let url = root
            .appendingPathComponent("TSF/Resources/Forms/606b-09-2025-acroform.pdf")
        return try Data(contentsOf: url)
    }

    private func makeRenderer() throws -> B2FormRenderer {
        try B2FormRenderer(templateData: try templateData())
    }

    // MARK: - Instantané fictif

    private static let paris = TimeZone(identifier: "Europe/Paris")!

    private func makeDate(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    private func makeTrip(
        leg: Int,
        departure: String,
        arrival: String,
        tpmr: Bool = false,
        passengers: Int = 1,
        toll: Int = 0,
        supplement: String? = nil,
        surcharge: String = "aucune",
        attested: Bool = true
    ) -> B2InvoiceSnapshot.Transport {
        B2InvoiceSnapshot.Transport(
            id: UUID(), legPosition: leg,
            direction: leg == 1 ? "aller" : "retour",
            departureAt: makeDate(departure), arrivalAt: makeDate(arrival),
            originAddress: "3 rue des Peupliers, Villeneuve",
            destinationAddress: "Centre hospitalier",
            originInsee: "99001", destinationInsee: "99002",
            originFiness: nil, destinationFiness: "990000111",
            surchargeKind: surcharge, passengerCount: passengers,
            isSoloLongDistance: false, sharedDiscountPercent: passengers > 1 ? 23 : 0,
            distanceKm: 12.4, emptyLegHospitalisation: false,
            kmRateCents: 120, localSupplementCode: supplement,
            localSupplementCents: supplement == nil ? nil : 711,
            tollBadgeNumber: toll > 0 ? "TP-0099" : "", tollCents: toll, isTpmr: tpmr,
            driver: .init(lastName: "Martin", firstName: "Claire"),
            vehicle: .init(registration: "AA-000-BB", adsNumber: "9900412",
                           adsInsee: "99001", adsDepartment: "99", adsLocalOrganisme: "991"),
            attestation: .init(place: "Villeneuve",
                               attestedOn: attested ? "2026-08-20" : nil,
                               signatureImpossible: false, sharedTransportRefused: false)
        )
    }

    private func makeSnapshot(
        trips: Int = 2,
        transports custom: [B2InvoiceSnapshot.Transport]? = nil,
        forfaitKind: String = "fx1"
    ) -> B2InvoiceSnapshot {
        let transports = custom ?? (1...trips).map { index in
            makeTrip(leg: index,
                     departure: "2026-08-20T06:45:00Z",
                     arrival: "2026-08-20T07:20:00Z",
                     tpmr: index == 2,
                     toll: index == 1 ? 800 : 0,
                     supplement: index == 1 ? "01" : nil)
        }
        return B2InvoiceSnapshot(
            formVersion: "606b-09/2025", generatedAt: Date(),
            company: .init(id: UUID(), name: "Taxis de la Vallée",
                           address: "4 place du Marché", postalCode: "99000", city: "Villeneuve",
                           siret: "00000000000000", amNumber: "990123456",
                           signatureCity: "Villeneuve",
                           b2AgreementNumber: "TESTCNDA0100", b2TestMode: true),
            invoice: .init(id: UUID(), number: "F-2026-777", issuedOn: "2026-08-21",
                           copy: "organisme", tripCount: transports.count, forfaitKind: forfaitKind,
                           coverageRate: 65, advanceWaiver: "totale", directPayment: true,
                           sharedTransportRefused: false, subrogation: false,
                           hasAnnex: transports.count > 2, annexSheetCount: 0,
                           localSupplementDetail: "Supplément 01"),
            beneficiary: .init(id: UUID(), firstName: "Camille", lastName: "Berger",
                               birthName: "Noel", nir: "299999900000071",
                               birthDate: "1958-02-23", birthRank: 1,
                               address: "3 rue des Peupliers", postalCode: "99000",
                               city: "Villeneuve", paymentCenter: "CPAM fictive",
                               mutualSection: "Section 01",
                               thirdPartyAccident: false, thirdPartyAccidentOn: nil),
            insured: nil,
            prescription: .init(id: UUID(), number: "P-0001", issuedOn: "2026-08-01",
                                onlineNumber: "PEL-0001", coverageRate: 65,
                                exemptionCode: "4", fund: "CPAM fictive", mutual: nil,
                                prescriber: .init(id: UUID(), firstName: "Alex", lastName: "Nguyen",
                                                  amNumber: "991122334", rpps: "10101010101",
                                                  structureName: "Centre fictif",
                                                  structureIdentifier: "990000111",
                                                  structureIdentifierKind: "finess")),
            transports: transports,
            lines: [
                .init(code: "fx", baseCents: 2600, organismeCents: 1690, insuredCents: 910),
                .init(code: "kxn", baseCents: 1848, organismeCents: 1201, insuredCents: 647),
                .init(code: "sx1", baseCents: 420, organismeCents: 273, insuredCents: 147),
                .init(code: "pea", baseCents: 800, organismeCents: 520, insuredCents: 280),
                .init(code: "tmr", baseCents: 3000, organismeCents: 1950, insuredCents: 1050)
            ],
            totals: .init(baseCents: 8668, organismeCents: 5634, insuredCents: 3034),
            // Deux blocs SÉPARÉS, comme sur le formulaire : le transporteur
            // signe sa facture, le patient atteste son transport, et les deux
            // « Fait à … le … » peuvent différer.
            companySignature: .init(place: "Villeneuve", signedOn: "2026-08-21",
                                    signedAt: nil, signatureSHA256: String(repeating: "b", count: 64)),
            insuredAttestation: .init(place: "Villeneuve", attestedOn: "2026-08-20",
                                      signatureImpossible: false, signatureSHA256: nil)
        )
    }

    // MARK: - Inventaire des champs

    func testTheContractCoversExactlyTwoHundredSeventyEightFields() {
        XCTAssertEqual(B2FormField.mainPage.count, 93)
        XCTAssertEqual(B2FormField.annexPage.count, 185)
        XCTAssertEqual(B2FormField.all.count, 278)
        // Les deux pages ne partagent aucun nom : un champ commun rendrait
        // ambigu le feuillet auquel il appartient.
        XCTAssertTrue(B2FormField.mainPage.isDisjoint(with: B2FormField.annexPage))
    }

    func testEveryFieldOfTheContractExistsInTheEmbeddedTemplate() throws {
        // C'est le test qui empêche une facture silencieusement incomplète : si
        // une révision du formulaire renommait un champ, le contrat et le
        // modèle divergeraient ici et non en production.
        let renderer = try makeRenderer()
        let document = try XCTUnwrap(PDFDocument(data: renderer.templateData))
        XCTAssertEqual(document.pageCount, 2)

        var found: Set<String> = []
        for index in 0..<document.pageCount {
            for annotation in try XCTUnwrap(document.page(at: index)).annotations {
                if let name = annotation.fieldName { found.insert(name) }
            }
        }
        XCTAssertEqual(found.count, 278, "Le modèle ne porte pas 278 widgets.")
        XCTAssertTrue(B2FormField.all.subtracting(found).isEmpty,
                      "Champs du contrat absents du modèle : \(B2FormField.all.subtracting(found).sorted())")
        XCTAssertTrue(found.subtracting(B2FormField.all).isEmpty,
                      "Champs du modèle absents du contrat : \(found.subtracting(B2FormField.all).sorted())")
    }

    // MARK: - Mise en forme

    func testAmountsArePrintedFromCentsWithoutFloatingPoint() {
        XCTAssertEqual(B2Format.euros(8668), "86,68 €")
        XCTAssertEqual(B2Format.euros(0), "0,00 €")
        XCTAssertEqual(B2Format.euros(5), "0,05 €")
        XCTAssertEqual(B2Format.euros(120), "1,20 €")
    }

    func testDatesAreConvertedFromTheServerFormat() {
        XCTAssertEqual(B2Format.day("2026-08-21"), "21/08/2026")
        XCTAssertEqual(B2Format.day(nil), "")
        // Une chaîne non conforme est rendue telle quelle : la masquer ferait
        // disparaître l'anomalie du document.
        XCTAssertEqual(B2Format.day("pas-une-date"), "pas-une-date")
    }

    func testWaypointJoinsOnlyWhatExists() {
        XCTAssertEqual(
            B2Format.waypoint(time: "06h45", address: "3 rue A", insee: "99001", finess: nil),
            "06h45 · 3 rue A · INSEE 99001")
        XCTAssertEqual(B2Format.waypoint(time: "", address: nil, insee: nil, finess: nil), "")
    }

    // MARK: - Mappage

    func testMainPageOnlyUsesFieldsOfTheMainPage() {
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        XCTAssertTrue(values.fieldNames.isSubset(of: B2FormField.mainPage),
                      "Champs hors page principale : \(values.fieldNames.subtracting(B2FormField.mainPage))")
    }

    func testMutuallyExclusiveBoxesAreNeverBothChecked() {
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        XCTAssertTrue(values.checked.contains("forfait_fx1"))
        XCTAssertFalse(values.checked.contains("forfait_fx2"))
        XCTAssertTrue(values.checked.contains("accident_tiers_non"))
        XCTAssertFalse(values.checked.contains("accident_tiers_oui"))
        // Un seul volet, sinon trois documents contradictoires porteraient le
        // même numéro de facture.
        let volets = ["volet_organisme", "volet_assure", "volet_taxi"].filter(values.checked.contains)
        XCTAssertEqual(volets, ["volet_organisme"])
    }

    func testPricingLinesAreCarriedInTheImposedOrderAndBalance() {
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        XCTAssertEqual(values.text["forfait_depense_reelle"], "26,00 €")
        XCTAssertEqual(values.text["tarif_kilometrique_depense_reelle"], "18,48 €")
        XCTAssertEqual(values.text["supplement_local_depense_reelle"], "4,20 €")
        XCTAssertEqual(values.text["peage_depense_reelle"], "8,00 €")
        XCTAssertEqual(values.text["tpmr_depense_reelle"], "30,00 €")
        XCTAssertEqual(values.text["montant_total_facture"], "86,68 €")
        XCTAssertEqual(values.text["montant_total_organisme"], "56,34 €")
        XCTAssertEqual(values.text["montant_total_assure"], "30,34 €")
    }

    func testSignatureFieldsStayEmptyBecauseTheyAreDrawnNotTyped() {
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        // Un nom dactylographié dans la case signature vaudrait signature :
        // le formulaire ne l'admet pas, et le cachet permanent de la société
        // ne remplace jamais la signature manuelle du transporteur.
        XCTAssertEqual(values.text["entreprise_signature"], "")
        XCTAssertEqual(values.text["attestation_signature"], "")
    }

    // MARK: - CR CNDA du 30/11/2026 : cases à chiffres et détail des suppléments

    func testBoxedHelpersKeepOnlyDigits() {
        XCTAssertEqual(B2Format.dayDigits("1958-02-23"), "23021958")
        XCTAssertEqual(B2Format.dayDigits(nil), "")
        // Une chaîne non conforme reste visible plutôt que d'être masquée.
        XCTAssertEqual(B2Format.dayDigits("pas-une-date"), "pas-une-date")
        XCTAssertEqual(B2Format.boxedNumber("F-2026-167", boxes: 9), "002026167")
        XCTAssertEqual(B2Format.boxedNumber("", boxes: 9), "")
        XCTAssertEqual(B2Format.boxedNumber("1234567890", boxes: 9), "1234567890")   // jamais tronqué
        XCTAssertEqual(B2Format.nir("2 75 12 26 220 075 01"), "275122622007501")
        XCTAssertEqual(B2Format.nir("1 79 2A 26 220 075 01"), "1792A2622007501")   // Corse
    }

    func testBoxGeometryMatchesTheOfficialForm() {
        // Nombre de cases mesuré sur le fond 606b-09/2025.
        let expected: [String: Int] = [
            "numero_facture": 9, "date_facture": 8,
            "beneficiaire_immatriculation": 15, "assure_immatriculation": 15,
            "beneficiaire_date_naissance": 8,
            "prescripteur_numero_am": 9, "prescripteur_numero_rpps": 11,
            "annexe_numero_facture": 9, "annexe_immatriculation": 15, "annexe_entreprise_numero_am": 9,
            "entreprise_identifiant": 9
        ]
        for (name, count) in expected {
            XCTAssertEqual(B2DigitBoxes.count(of: name), count, name)
            // Chaque champ à cases a la ligne de ses cases : sans elle, les chiffres flotteraient ou
            // tomberaient sur le trait (le champ du modèle n'est pas aligné sur les cases imprimées).
            if B2FormField.mainPage.contains(name) { XCTAssertNotNil(B2DigitBoxes.lineY[name], name) }
            XCTAssertTrue(B2FormField.mainPage.contains(name) || B2FormField.annexPage.contains(name), name)
            // Les cases se suivent de gauche à droite, sans se chevaucher.
            let boxes = B2DigitBoxes.boxes[name] ?? []
            for (left, right) in zip(boxes, boxes.dropFirst()) {
                XCTAssertLessThan(left.max, right.min, name)
            }
        }
    }

    func testDigitFieldsCarryOnlyDigitsOneForEachBox() {
        let main = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        XCTAssertEqual(main.text["numero_facture"], "002026777")
        XCTAssertEqual(main.text["date_facture"], "21082026")
        XCTAssertEqual(main.text["beneficiaire_date_naissance"], "23021958")
        XCTAssertEqual(main.text["beneficiaire_immatriculation"], "299999900000071")
        XCTAssertEqual(main.text["prescripteur_numero_am"], "991122334")
        XCTAssertEqual(main.text["prescripteur_numero_rpps"], "10101010101")
        XCTAssertEqual(main.text["entreprise_identifiant"], "990123456")
        for name in B2DigitBoxes.boxes.keys where main.text[name] != nil {
            let value = main.text[name] ?? ""
            XCTAssertLessThanOrEqual(value.count, B2DigitBoxes.count(of: name), name)
            XCTAssertTrue(value.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }, "\(name) : « \(value) »")
        }
        let annex = B2FormFiller.annexPageValues(for: makeSnapshot(trips: 3), sheet: 0, timeZone: Self.paris)
        XCTAssertEqual(annex.text["annexe_numero_facture"], "002026777")
        XCTAssertEqual(annex.text["annexe_entreprise_numero_am"], "990123456")
        XCTAssertEqual(annex.text["annexe_feuillet_numero"], "1 / 1")
    }

    func testPrintedGeometryOnlyConcernsFieldsOfTheMainPage() {
        // Mesures du fond officiel : l'annexe n'en a aucune (elle reste placée d'après ses widgets).
        for name in B2PrintedGeometry.checkboxes.keys { XCTAssertTrue(B2FormField.checkboxes.contains(name), name) }
        for name in B2PrintedGeometry.leaderY.keys { XCTAssertTrue(B2FormField.mainPage.contains(name), name) }
        for name in B2PrintedGeometry.cells.keys { XCTAssertTrue(B2FormField.mainPage.contains(name), name) }
        for name in B2DigitBoxes.lineY.keys { XCTAssertTrue(B2FormField.mainPage.contains(name), name) }
        // 15 cellules du tableau de tarification + 5 cadres (nombre de trajets, taux, 3 totaux), 6 cellules d'en-tête
        // du tableau « Transport effectué » et 28 de son second tableau (aller et retour), et 14 cases à cocher.
        XCTAssertEqual(B2PrintedGeometry.cells.count, 54)
        XCTAssertEqual(B2PrintedGeometry.checkboxes.count, 14)
        // Une cellule est plus grande qu'une ligne de texte.
        for (name, cell) in B2PrintedGeometry.cells { XCTAssertGreaterThan(cell.height, 7, name) }
    }

    func testSupplementDetailNamesEveryTripAndItsCodes() {
        let trips = [
            makeTrip(leg: 1, departure: "2026-08-20T06:45:00Z", arrival: "2026-08-20T07:20:00Z", supplement: "01"),
            makeTrip(leg: 2, departure: "2026-08-20T08:45:00Z", arrival: "2026-08-20T09:20:00Z"),
            makeTrip(leg: 3, departure: "2026-08-21T06:45:00Z", arrival: "2026-08-21T07:20:00Z", supplement: "01-03")
        ]
        XCTAssertEqual(B2FormFiller.supplementDetail(of: trips),
                       "Trajet n° 1 : 01 = 7,11 € ; Trajet n° 3 : 01 + 03 = 7,11 €")
        // Un feuillet numérote ses trajets à la suite des précédents.
        XCTAssertEqual(B2FormFiller.supplementDetail(of: [trips[0]], firstNumber: 11), "Trajet n° 11 : 01 = 7,11 €")
        XCTAssertEqual(B2FormFiller.supplementDetail(of: [trips[1]]), "")
    }

    func testSupplementDetailAppearsOnlyOnTheMainPageOrOnTheAnnexNeverBoth() {
        // Deux trajets ou moins : pas d'annexe, le détail est sur la facture.
        let two = makeSnapshot(trips: 2)
        XCTAssertEqual(B2FormFiller.mainPageValues(for: two, timeZone: Self.paris).text["detail_supplements_locaux"],
                       "Trajet n° 1 : 01 = 7,11 €")
        XCTAssertEqual(two.annexSheetCount, 0)
        // Plus de deux trajets : tout est en annexe, le détail y est et la facture n'en porte aucun.
        let three = makeSnapshot(trips: 3)
        XCTAssertEqual(B2FormFiller.mainPageValues(for: three, timeZone: Self.paris).text["detail_supplements_locaux"], "")
        XCTAssertEqual(B2FormFiller.annexPageValues(for: three, sheet: 0, timeZone: Self.paris)
            .text["annexe_detail_supplements_locaux"], "Trajet n° 1 : 01 = 7,11 €")
    }

    func testSupplementIsPrintedInEuros() {
        // CR CNDA du 25/11/2026 : la case « supplément local » attend le montant en euros.
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(), timeZone: Self.paris)
        XCTAssertEqual(values.text["aller_supplement_local"], "7,11 €")
        XCTAssertEqual(values.text["retour_supplement_local"], "")
    }

    func testAbsentReturnLeavesTheLineEmptyRatherThanRepeatingTheOutbound() {
        let values = B2FormFiller.mainPageValues(for: makeSnapshot(trips: 1), timeZone: Self.paris)
        XCTAssertFalse(values.text["aller_date"]!.isEmpty)
        XCTAssertEqual(values.text["retour_date"], "")
        XCTAssertEqual(values.text["retour_conducteur"], "")
        XCTAssertEqual(values.text["retour_distance_km"], "")
    }

    // MARK: - Annexes

    func testAnnexSheetsAreDerivedNotDeclared() {
        XCTAssertEqual(makeSnapshot(trips: 1).annexSheetCount, 0)
        XCTAssertEqual(makeSnapshot(trips: 2).annexSheetCount, 0)
        // Au troisième trajet la première annexe apparaît.
        XCTAssertEqual(makeSnapshot(trips: 3).annexSheetCount, 1)
        // Au-delà de deux trajets, TOUS vont en annexe, dix par feuillet (CDC § 10.1).
        XCTAssertEqual(makeSnapshot(trips: 10).annexSheetCount, 1)
        XCTAssertEqual(makeSnapshot(trips: 12).annexSheetCount, 2)
        XCTAssertEqual(makeSnapshot(trips: 13).annexSheetCount, 2)
        XCTAssertEqual(makeSnapshot(trips: 22).annexSheetCount, 3)
        XCTAssertEqual(makeSnapshot(trips: 23).annexSheetCount, 3)
        XCTAssertEqual(makeSnapshot(trips: 13).documentPageCount, 3)
    }

    func testMultipleTransportsBoxIsDerived() {
        XCTAssertFalse(B2FormFiller.mainPageValues(for: makeSnapshot(trips: 2))
            .checked.contains("transports_multiples"))
        XCTAssertTrue(B2FormFiller.mainPageValues(for: makeSnapshot(trips: 3))
            .checked.contains("transports_multiples"))
    }

    func testUnusedAnnexLinesAreExplicitlyCleared() {
        // Un feuillet cloné garderait les valeurs du précédent : dix trajets
        // fantômes s'imprimeraient sur le dernier feuillet.
        let snapshot = makeSnapshot(trips: 3)   // plus de 2 trajets : tout en annexe
        let values = B2FormFiller.annexPageValues(for: snapshot, sheet: 0, timeZone: Self.paris)
        XCTAssertFalse(values.text["annexe_trajet_3_date"]!.isEmpty)
        for index in 4...10 {
            XCTAssertEqual(values.text["annexe_trajet_\(index)_date"], "",
                           "La ligne \(index) devrait être vide.")
            XCTAssertEqual(values.text["annexe_trajet_\(index)_conducteur"], "")
        }
        XCTAssertTrue(values.fieldNames.isSubset(of: B2FormField.annexPage))
    }

    func testSecondSheetCarriesTheFollowingTenTrips() {
        let snapshot = makeSnapshot(trips: 15)  // 10 + 5 : tout en annexe
        XCTAssertEqual(B2FormFiller.annexTrips(of: snapshot, sheet: 0).count, 10)
        XCTAssertEqual(B2FormFiller.annexTrips(of: snapshot, sheet: 1).count, 5)
        XCTAssertEqual(B2FormFiller.annexTrips(of: snapshot, sheet: 2).count, 0)

        let second = B2FormFiller.annexPageValues(for: snapshot, sheet: 1, timeZone: Self.paris)
        XCTAssertEqual(second.text["annexe_feuillet_numero"], "2 / 2")
    }

    // MARK: - Cas papier du cahier CNDA : 15, 16, 19, 22, 23
    //
    // Le 606b produit le 18/09/2026 pour les cas 19 et 23 était faux : dates
    // coupées (« 14/07/202 »), majoration et tarif kilométrique vides, case
    // FX1 cochée pour un flux transmis en FX2, FINESS coupé. Le serveur rend
    // désormais la majoration, le tarif et le forfait du moteur ; ces tests
    // prouvent que le document les imprime, en entier, pour chaque cas papier.
    // Horaires et adresses sont ceux du cahier (heure de Paris, UTC+2 en juillet).

    private static let grenoble = (address: "3 Rue de la Liberté, 38000 Grenoble", insee: "38185")
    private static let bourgoin = (address: "Rue de la Gare, 38300 Bourgoin-Jallieu", insee: "38053")
    private static let valence = (address: "CH de Valence, Rue de la Gare, 26000 Valence", insee: "26362")
    private static let bourgoinDomicile = (address: "179 Bd Maréchal Juin, 38300 Bourgoin-Jallieu", insee: "38053")
    private static let lyon = (address: "Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon", insee: "69123")

    private func makeCaseTrip(
        leg: Int, departure: String, arrival: String,
        from: (address: String, insee: String), to: (address: String, insee: String),
        originFiness: String? = nil, surcharge: String, kmRateCents: Int? = 122
    ) -> B2InvoiceSnapshot.Transport {
        B2InvoiceSnapshot.Transport(
            id: UUID(), legPosition: leg, direction: leg == 1 ? "aller" : "retour",
            departureAt: makeDate(departure), arrivalAt: makeDate(arrival),
            originAddress: from.address, destinationAddress: to.address,
            originInsee: from.insee, destinationInsee: to.insee,
            originFiness: originFiness, destinationFiness: nil,
            surchargeKind: surcharge, passengerCount: 1,
            isSoloLongDistance: false, sharedDiscountPercent: 0,
            distanceKm: 68, emptyLegHospitalisation: false,
            kmRateCents: kmRateCents, localSupplementCode: nil, localSupplementCents: nil,
            tollBadgeNumber: "", tollCents: 0, isTpmr: false,
            driver: .init(lastName: "Martin", firstName: "Claire"),
            vehicle: .init(registration: "AD-001-EF", adsNumber: "381851",
                           adsInsee: "38185", adsDepartment: "38", adsLocalOrganisme: "381"),
            attestation: .init(place: "Grenoble", attestedOn: "2025-07-14",
                               signatureImpossible: false, sharedTransportRefused: false))
    }

    private func case15() -> B2InvoiceSnapshot {
        makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-01T08:00:00Z", arrival: "2025-07-01T09:51:00Z",
                         from: Self.bourgoinDomicile, to: Self.valence, surcharge: "aucune"),
            makeCaseTrip(leg: 2, departure: "2025-07-01T18:00:00Z", arrival: "2025-07-01T19:21:00Z",
                         from: Self.valence, to: Self.bourgoinDomicile, surcharge: "nuit"),
            makeCaseTrip(leg: 3, departure: "2025-07-14T08:00:00Z", arrival: "2025-07-14T09:21:00Z",
                         from: Self.bourgoinDomicile, to: Self.valence, surcharge: "ferie")
        ])
    }

    private func case16() -> B2InvoiceSnapshot {
        makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-01T08:00:00Z", arrival: "2025-07-01T09:16:00Z",
                         from: Self.grenoble, to: Self.lyon, surcharge: "aucune"),
            makeCaseTrip(leg: 2, departure: "2025-07-14T08:00:00Z", arrival: "2025-07-14T09:16:00Z",
                         from: Self.lyon, to: Self.grenoble, surcharge: "ferie"),
            makeCaseTrip(leg: 3, departure: "2025-07-14T15:00:00Z", arrival: "2025-07-14T16:16:00Z",
                         from: Self.grenoble, to: Self.lyon, surcharge: "ferie"),
            makeCaseTrip(leg: 4, departure: "2025-07-15T08:00:00Z", arrival: "2025-07-15T09:16:00Z",
                         from: Self.lyon, to: Self.grenoble, surcharge: "aucune"),
            makeCaseTrip(leg: 5, departure: "2025-07-15T18:00:00Z", arrival: "2025-07-15T19:51:00Z",
                         from: Self.grenoble, to: Self.lyon, surcharge: "nuit")
        ])
    }

    private func case19() -> B2InvoiceSnapshot {
        makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-01T18:00:00Z", arrival: "2025-07-01T18:45:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "nuit"),
            makeCaseTrip(leg: 2, departure: "2025-07-14T08:00:00Z", arrival: "2025-07-14T08:45:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "ferie")
        ])
    }

    private func case22() -> B2InvoiceSnapshot {
        makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-05T17:00:00Z", arrival: "2025-07-05T18:07:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "ferie"),
            makeCaseTrip(leg: 2, departure: "2025-07-12T17:50:00Z", arrival: "2025-07-12T18:57:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "ferie"),
            makeCaseTrip(leg: 3, departure: "2025-07-20T05:00:00Z", arrival: "2025-07-20T06:07:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "ferie"),
            makeCaseTrip(leg: 4, departure: "2025-07-27T05:50:00Z", arrival: "2025-07-27T06:57:00Z",
                         from: Self.grenoble, to: Self.bourgoin, surcharge: "ferie")
        ])
    }

    private func case23() -> B2InvoiceSnapshot {
        makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-01T08:00:00Z", arrival: "2025-07-01T08:40:00Z",
                         from: (address: "Hôpital Fictif, 160 Rue Léon Blum, 69100 Villeurbanne", insee: "69266"),
                         to: Self.bourgoin, originFiness: "690123456", surcharge: "aucune")
        ], forfaitKind: "fx2")
    }

    /// Les majorations imprimées, trajet par trajet : page principale puis
    /// lignes d'annexe.
    private func printedSurcharges(_ snapshot: B2InvoiceSnapshot) -> [String] {
        let main = B2FormFiller.mainPageValues(for: snapshot, timeZone: Self.paris)
        let annex = B2FormFiller.annexPageValues(for: snapshot, sheet: 0, timeZone: Self.paris)
        let count = snapshot.orderedTransports.count
        if count > 2 {
            return (0..<count).map { annex.text["annexe_trajet_\($0 + 1)_majoration"] ?? "?" }
        }
        return ["aller", "retour"].prefix(count).map { main.text["\($0)_majoration"] ?? "?" }
    }

    func testEachPaperCasePrintsTheSurchargeOfEveryTrip() {
        XCTAssertEqual(printedSurcharges(case15()), ["", "N", "F"])
        XCTAssertEqual(printedSurcharges(case16()), ["", "F", "F", "", "N"])
        XCTAssertEqual(printedSurcharges(case19()), ["N", "F"])
        XCTAssertEqual(printedSurcharges(case22()), ["F", "F", "F", "F"])
        XCTAssertEqual(printedSurcharges(case23()), [""])
    }

    func testEachPaperCasePrintsTheKilometreRateOnEveryTrip() {
        for (name, snapshot) in [("15", case15()), ("16", case16()), ("19", case19()),
                                 ("22", case22()), ("23", case23())] {
            let main = B2FormFiller.mainPageValues(for: snapshot, timeZone: Self.paris)
            let annex = B2FormFiller.annexPageValues(for: snapshot, sheet: 0, timeZone: Self.paris)
            let count = snapshot.orderedTransports.count
            if count <= 2 {
                XCTAssertEqual(main.text["aller_tarif_km"], "1,22 €", "Cas \(name), aller")
                if count > 1 { XCTAssertEqual(main.text["retour_tarif_km"], "1,22 €", "Cas \(name), retour") }
            } else {
                XCTAssertEqual(main.text["aller_tarif_km"] ?? "", "", "Cas \(name) : page principale vide")
            }
            for index in stride(from: 1, through: count > 2 ? count : 0, by: 1) {
                XCTAssertEqual(annex.text["annexe_trajet_\(index)_tarif_km"], "1,22 €",
                               "Cas \(name), ligne d'annexe \(index)")
            }
        }
    }

    func testGrandeVilleCaseChecksFX2AndOnlyFX2() {
        let values = B2FormFiller.mainPageValues(for: case23(), timeZone: Self.paris)
        XCTAssertTrue(values.checked.contains("forfait_fx2"))
        XCTAssertFalse(values.checked.contains("forfait_fx1"))
        XCTAssertEqual(values.text["aller_depart_heure_adresse_insee_finess"],
                       "10h00 · Hôpital Fictif, 160 Rue Léon Blum, 69100 Villeurbanne · INSEE 69266 · FINESS 690123456")
    }

    func testFullDatesAndAddressesReachTheRenderedDocumentOfEveryPaperCase() throws {
        // PDFKit coupe un texte trop long SANS ERREUR, et le texte extrait du
        // document aplati est celui qui s'imprime : « 14/07/202 » y apparaît
        // quand la date est coupée. On y cherche donc chaque valeur entière.
        let renderer = try makeRenderer()
        let cases: [(String, B2InvoiceSnapshot, [String])] = [
            ("15", case15(), ["01/07/2025", "14/07/2025", "INSEE 26362"]),
            // En annexe, l'adresse passe sur deux lignes : c'est sa FIN, que
            // la coupe ferait disparaître, qu'on y cherche.
            ("16", case16(), ["01/07/2025", "14/07/2025", "15/07/2025", "INSEE 69123", "INSEE 38185"]),
            ("19", case19(), ["01/07/2025", "14/07/2025", "20h00 · 3 Rue de la Liberté, 38000 Grenoble · INSEE 38185"]),
            ("22", case22(), ["05/07/2025", "12/07/2025", "20/07/2025", "27/07/2025"]),
            ("23", case23(), ["01/07/2025", "690123456"])
        ]
        for (name, snapshot, expected) in cases {
            let text = textOf(try renderer.render(snapshot).pdf)
            for value in expected {
                XCTAssertTrue(text.contains(value), "Cas \(name) : « \(value) » est absent ou coupé dans le 606b rendu.")
            }
            XCTAssertTrue(text.contains("1,22"), "Cas \(name) : le tarif kilométrique n'est pas imprimé.")
        }
    }

    func testTheFontShrinksOnlyWhenNeededAndOnlyToWholePoints() throws {
        let helvetica = try XCTUnwrap(UIFont(name: "Helvetica", size: 7))
        let dateBox = CGSize(width: 29.9, height: 15.5)      // case date d'un trajet
        let annexBox = CGSize(width: 115.8, height: 17.2)    // case adresse d'annexe
        // Une valeur courte garde le corps du modèle.
        XCTAssertEqual(B2FormRenderer.fit("N", font: helvetica, in: dateBox),
                       .init(size: 7, lines: 1))
        // La date du cas 19 : le corps baisse, en points entiers — l'apparence
        // PDFKit n'en connaît pas d'autres —, et reste sur une ligne.
        let date = try XCTUnwrap(B2FormRenderer.fit("14/07/2025", font: helvetica, in: dateBox))
        XCTAssertLessThan(date.size, 7)
        XCTAssertEqual(date.size, date.size.rounded(.down))
        XCTAssertEqual(date.lines, 1)
        // Une adresse d'annexe passe sur deux lignes plutôt que de descendre
        // à un corps illisible.
        let annex = try XCTUnwrap(B2FormRenderer.fit(
            "10h00 · Centre Léon Bérard, 28 Rue Laënnec, 69008 Lyon · INSEE 69123",
            font: helvetica.withSize(5), in: annexBox, maximumLength: 100))
        XCTAssertEqual(annex, .init(size: 5, lines: 2))
        // Ce qui ne tient même pas au plus petit corps n'est pas imprimé coupé,
        // ni ce qui dépasse la longueur maximale du champ.
        XCTAssertNil(B2FormRenderer.fit(
            String(repeating: "Adresse beaucoup trop longue ", count: 20), font: helvetica, in: dateBox))
        XCTAssertNil(B2FormRenderer.fit(
            String(repeating: "a", count: 101), font: helvetica, in: CGSize(width: 2000, height: 15.5),
            maximumLength: 100))
    }

    func testAValueThatCannotFitIsRefusedRatherThanPrintedCut() throws {
        let renderer = try makeRenderer()
        let long = String(repeating: "Rue sans fin ", count: 40)
        let snapshot = makeSnapshot(transports: [
            makeCaseTrip(leg: 1, departure: "2025-07-01T08:00:00Z", arrival: "2025-07-01T08:40:00Z",
                         from: (address: long, insee: "38185"), to: Self.bourgoin, surcharge: "aucune")
        ])
        XCTAssertThrowsError(try renderer.render(snapshot)) { error in
            guard case .valueDoesNotFit(let field, _)? = error as? B2RenderError else {
                return XCTFail("Erreur inattendue : \(error)")
            }
            XCTAssertEqual(field, "aller_depart_heure_adresse_insee_finess")
        }
    }

    func testSupplementDetailLongerThanTheModelLimitIsPrintedInFull() throws {
        // Cas 16 : quatre trajets avec deux suppléments chacun, soit 129 caractères pour une limite de 100 du modèle.
        let trips = (1...5).map { index in
            makeTrip(leg: index, departure: "2026-08-20T06:45:00Z", arrival: "2026-08-20T07:20:00Z",
                     supplement: index == 1 ? nil : "01-03")
        }
        let snapshot = makeSnapshot(transports: trips)
        let detail = B2FormFiller.supplementDetail(of: trips, firstNumber: 1)
        XCTAssertGreaterThan(detail.count, 100)
        let output = try makeRenderer().render(snapshot)   // ne doit pas lever valueDoesNotFit
        XCTAssertTrue(textOf(output.pdf).contains("Trajet n° 5"), "Le détail du trajet 5 ne figure pas.")
        // Au-delà de la limite relevée, le refus d'un texte coupé reste la règle.
        XCTAssertGreaterThan(B2FormRenderer.supplementDetailLimit, 129)
    }

    // MARK: - Rendu réel

    func testRenderProducesAFlatDocumentWithNoEditableField() throws {
        let renderer = try makeRenderer()
        let output = try renderer.render(makeSnapshot(trips: 2))

        XCTAssertEqual(output.pageCount, 1, "Deux trajets tiennent sur la page principale.")
        XCTAssertEqual(output.formVersion, "606b-09/2025")
        XCTAssertEqual(output.sha256.count, 64)

        let final = try XCTUnwrap(PDFDocument(data: output.pdf))
        XCTAssertEqual(final.pageCount, 1)
        // Zéro widget : un PDF encore modifiable après transmission ne
        // prouverait plus rien.
        for index in 0..<final.pageCount {
            let widgets = try XCTUnwrap(final.page(at: index)).annotations.filter { $0.fieldName != nil }
            XCTAssertTrue(widgets.isEmpty, "Il reste \(widgets.count) champ(s) modifiable(s).")
        }
    }

    func testRenderAddsOnePageForEveryAnnexSheet() throws {
        let renderer = try makeRenderer()
        XCTAssertEqual(try renderer.render(makeSnapshot(trips: 3)).pageCount, 2)
        XCTAssertEqual(try renderer.render(makeSnapshot(trips: 13)).pageCount, 3)
    }

    func testRenderIsReproducibleForTheSameSnapshot() throws {
        // L'empreinte est ce qui rattache le PDF conservé à celui qui a été
        // transmis. Deux rendus du même instantané doivent porter le même
        // contenu imprimé.
        let renderer = try makeRenderer()
        let snapshot = makeSnapshot(trips: 4)
        let first = try renderer.render(snapshot)
        let second = try renderer.render(snapshot)
        XCTAssertEqual(first.pageCount, second.pageCount)
        XCTAssertEqual(textOf(first.pdf), textOf(second.pdf))
    }

    func testCarrierSignatureIsDrawnOnlyWhenItsDigestMatches() throws {
        let renderer = try makeRenderer()
        let png = try XCTUnwrap(SignatureRasteriser.png(
            strokes: [[CGPoint(x: 0, y: 40), CGPoint(x: 60, y: 0), CGPoint(x: 120, y: 40)]]))
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let base = makeSnapshot()
        let signed = B2InvoiceSnapshot(
            formVersion: base.formVersion, generatedAt: base.generatedAt, company: base.company,
            invoice: base.invoice, beneficiary: base.beneficiary, insured: base.insured,
            prescription: base.prescription, transports: base.transports, lines: base.lines,
            totals: base.totals,
            companySignature: .init(place: "Villeneuve", signedOn: "2026-08-21",
                                    signedAt: nil, signatureSHA256: digest),
            insuredAttestation: base.insuredAttestation)

        let without = try renderer.render(signed)
        let with = try renderer.render(signed, carrierSignaturePNG: png)
        XCTAssertNotEqual(without.sha256, with.sha256)
        try with.pdf.write(to: URL(fileURLWithPath: "/private/tmp/tsf-signature-606b.pdf"))

        // Un tracé qui n'est pas celui de la facture est refusé.
        XCTAssertThrowsError(try renderer.render(base, carrierSignaturePNG: png)) { error in
            XCTAssertEqual(error as? B2RenderError, .carrierSignatureMismatch)
        }
    }

    func testUnbalancedPricingIsRefusedBeforeAnythingIsDrawn() throws {
        let renderer = try makeRenderer()
        var snapshot = makeSnapshot()
        snapshot = B2InvoiceSnapshot(
            formVersion: snapshot.formVersion, generatedAt: snapshot.generatedAt,
            company: snapshot.company, invoice: snapshot.invoice,
            beneficiary: snapshot.beneficiary, insured: snapshot.insured,
            prescription: snapshot.prescription, transports: snapshot.transports,
            lines: snapshot.lines,
            // 5634 + 3034 ≠ 8669 : l'identité imprimée sur le formulaire est rompue.
            totals: .init(baseCents: 8669, organismeCents: 5634, insuredCents: 3034),
            companySignature: snapshot.companySignature,
            insuredAttestation: snapshot.insuredAttestation)
        XCTAssertThrowsError(try renderer.render(snapshot)) { error in
            XCTAssertEqual(error as? B2RenderError, .unbalancedPricing)
        }
    }

    func testATamperedTemplateIsRefused() {
        var data = Data("%PDF-1.7\n".utf8)
        data.append(Data(repeating: 0x20, count: 64))
        XCTAssertThrowsError(try B2FormRenderer(templateData: data)) { error in
            guard case .templateTampered = error as? B2RenderError else {
                return XCTFail("Un modèle substitué a été accepté.")
            }
        }
    }

    func testPrintedValuesReachTheDocument() throws {
        // La preuve que le remplissage n'est pas seulement « accepté » mais
        // réellement peint : le texte du PDF final porte les montants.
        let renderer = try makeRenderer()
        let text = textOf(try renderer.render(makeSnapshot()).pdf)
        XCTAssertTrue(text.contains("86,68"), "Le total ne figure pas dans le document rendu.")
        // Le numéro de facture se dessine chiffre par chiffre dans ses cases : sa preuve est
        // la valeur de champ (voir testDigitFieldsCarryOnlyDigitsOneForEachBox).
    }

    private func textOf(_ pdf: Data) -> String {
        guard let document = PDFDocument(data: pdf) else { return "" }
        return (0..<document.pageCount)
            .compactMap { document.page(at: $0)?.string }
            .joined(separator: "\n")
    }
}

/// La conversion d'un tracé de signature en image.
///
/// Fonction pure : aucun réseau, aucun stockage. C'est elle qui décide de ce
/// qui sera déposé et empreint, donc elle se prouve seule.
final class SignatureRasteriserTests: XCTestCase {

    private func stroke(_ points: [(Double, Double)]) -> [CGPoint] {
        points.map { CGPoint(x: $0.0, y: $0.1) }
    }

    func testAStrokeBecomesAPNG() throws {
        let data = try XCTUnwrap(SignatureRasteriser.png(
            strokes: [stroke([(10, 10), (40, 30), (80, 12), (120, 40)])]))
        XCTAssertFalse(data.isEmpty)
        // Signature PNG : les huit premiers octets sont normalisés.
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testAnEmptyOrSinglePointCaptureProducesNothing() {
        // Un point isolé n'est pas un tracé : le déposer créerait un actif de
        // signature qui ne prouve rien.
        XCTAssertNil(SignatureRasteriser.png(strokes: []))
        XCTAssertNil(SignatureRasteriser.png(strokes: [[]]))
        XCTAssertNil(SignatureRasteriser.png(strokes: [stroke([(5, 5)])]))
    }

    func testTheSameStrokeAlwaysProducesTheSameImage() {
        // Le chemin de stockage EST l'empreinte du contenu : un rendu instable
        // créerait un actif nouveau à chaque enregistrement du même tracé.
        let points = [stroke([(0, 0), (30, 60), (90, 10)])]
        XCTAssertEqual(SignatureRasteriser.png(strokes: points),
                       SignatureRasteriser.png(strokes: points))
    }

    func testTheDrawingIsNormalisedToTheCanvasWhateverTheDeviceSize() {
        // Les points arrivent dans le repère de la vue de saisie, qui varie
        // d'un iPhone à l'autre. Deux tracés de même forme mais d'échelle
        // différente doivent produire la même image.
        let small = [stroke([(0, 0), (10, 20), (30, 5)])]
        let large = [stroke([(0, 0), (100, 200), (300, 50)])]
        XCTAssertEqual(SignatureRasteriser.png(strokes: small),
                       SignatureRasteriser.png(strokes: large))
    }

    func testTheThreeAssetKindsAreDistinct() {
        // Le cachet de société ne vaut pas signature du transporteur, et la
        // signature du transporteur ne vaut pas attestation du patient.
        XCTAssertEqual(Set(SignatureAssetKind.allCases.map(\.rawValue)).count, 3)
        XCTAssertEqual(SignatureAssetKind.carrierSignature.rawValue, "signature_transporteur")
        XCTAssertEqual(SignatureAssetKind.patientAttestation.rawValue, "attestation_patient")
        XCTAssertEqual(SignatureAssetKind.companyStamp.rawValue, "cachet_societe")
    }

    func testOfflineSignatureRefusesRatherThanDefers() async {
        // Une signature conservée localement en attendant le réseau est une
        // signature dont personne ne peut prouver la date.
        let repository = await UnavailableSignatureAssetRepository()
        await XCTAssertThrowsErrorAsync(
            try await repository.register(kind: .carrierSignature,
                                          strokes: [self.stroke([(0, 0), (10, 10)])])
        ) { error in
            XCTAssertEqual(error as? SignatureError, .unavailable)
        }
    }
}

/// Rend les 606b des instantanés déposés dans /private/tmp/tsf-606b/in/*.json, vers .../out/.
/// Outil de vérification visuelle : sans fichier d'entrée, le test ne fait rien.
final class B2RenderHarnessTests: XCTestCase {
    func testRenderPayloads() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/tsf-606b")
        let inDir = dir.appendingPathComponent("in"), outDir = dir.appendingPathComponent("out")
        guard let files = try? FileManager.default.contentsOfDirectory(at: inDir, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "json" }), !files.isEmpty else { return }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter(); plain.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { d in
            let raw = try d.singleValueContainer().decode(String.self)
            if let v = fractional.date(from: raw) { return v }
            if let v = plain.date(from: raw) { return v }
            throw DecodingError.dataCorruptedError(in: try d.singleValueContainer(), debugDescription: raw)
        }
        let renderer = try B2FormRenderer()
        // Chaque fichier est traité à part : une erreur sur un cas n'empêche pas les autres, et sa cause
        // exacte (décodage, champ, valeur qui ne tient pas) est écrite dans erreurs.txt.
        var echecs: [String] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                let snapshot = try decoder.decode(B2InvoiceSnapshot.self, from: Data(contentsOf: file))
                let output = try renderer.render(snapshot)
                try output.pdf.write(to: outDir.appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".pdf"))
            } catch {
                echecs.append("\(file.lastPathComponent) : \(error.localizedDescription) | \(error)")
            }
        }
        if !echecs.isEmpty {
            let rapport = echecs.joined(separator: "\n")
            try rapport.write(to: dir.appendingPathComponent("erreurs.txt"), atomically: true, encoding: .utf8)
            XCTFail("Rendu en échec :\n" + rapport)
        }
    }
}
