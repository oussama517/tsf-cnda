import XCTest
import Supabase
import SwiftData
@testable import TSF

/// Tests hors ligne de la couche facturation B2.
///
/// Ils n'ouvrent aucune connexion : ils portent sur ce que l'application décide
/// elle-même — décodage des objets d'échange, contrôle de largeur des
/// enregistrements, refus explicite du mode hors ligne.
@MainActor
final class BillingTests: XCTestCase {

    // MARK: - Contrat de présentation 606b

    func testOfficialTemplateDescriptorIsFrozen() {
        let template = B2FormTemplateDescriptor.current
        XCTAssertEqual(template.version, "606b-09/2025")
        XCTAssertEqual(template.resourceName, "606b-09-2025")
        XCTAssertEqual(template.canonicalFieldCount, 278)
    }

    func testPrototypePricingPreviewAlwaysContainsFiveBalancedLines() {
        let store = PrototypeWorkflowStore()
        let selected = Set(store.transports.prefix(3).map(\.id))
        store.invoiceDraft.selectedTransportIDs = selected
        store.invoiceDraft.coverageRate = 65

        let lines = store.pricingPreview()

        XCTAssertEqual(lines.map(\.code), PrototypeB2PricingCode.allCases)
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(lines.allSatisfy(\.isBalanced))
        XCTAssertEqual(
            lines.reduce(0) { $0 + $1.baseCents },
            lines.reduce(0) { $0 + $1.organismeCents + $1.insuredCents }
        )
    }

    func testAnnexesAreDerivedInGroupsOfTenAfterTheFirstTwoTrips() {
        func invoice(tripCount: Int) -> PrototypeInvoice {
            PrototypeInvoice(
                id: UUID(), number: "TEST", patientID: UUID(), prescriptionID: UUID(),
                transportIDs: (0..<tripCount).map { _ in UUID() }, date: .now,
                total: 0, balance: 0, status: "Brouillon", rejected: false,
                pecIntegrated: false
            )
        }

        XCTAssertEqual(invoice(tripCount: 1).annexSheetCount, 0)
        XCTAssertEqual(invoice(tripCount: 2).annexSheetCount, 0)
        XCTAssertEqual(invoice(tripCount: 3).annexSheetCount, 1)
        XCTAssertEqual(invoice(tripCount: 12).annexSheetCount, 1)
        XCTAssertEqual(invoice(tripCount: 13).annexSheetCount, 2)
        XCTAssertEqual(invoice(tripCount: 13).documentPageCount, 3)
    }

    func testSignatureCaptureRetainsEveryStrokeAndPoint() {
        let strokes = [
            [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)],
            [CGPoint(x: 8, y: 13)]
        ]
        let capture = PrototypeSignatureCapture(strokes: strokes)

        XCTAssertEqual(capture.points, strokes)
        XCTAssertFalse(capture.isEmpty)
    }

    // MARK: - Objets d'échange

    func testIssueDecodesTheServerContract() throws {
        // Le contrat de B2_BACKEND_CONTRACT.md : code, sourceModule, sourceID,
        // fieldKey, message, severity.
        let json = """
        [{"code":"transport.attestation_missing","source_module":"transport",
          "source_id":"50000000-0000-0000-0000-000000000002",
          "field_key":"transport.attestation",
          "message":"Attestation de fin de transport non recueillie","severity":"error"}]
        """.data(using: .utf8)!

        let issues = try JSONDecoder().decode([InvoiceIssue].self, from: json)
        let issue = try XCTUnwrap(issues.first)

        XCTAssertEqual(issue.code, "transport.attestation_missing")
        XCTAssertEqual(issue.sourceModule, .transport)
        XCTAssertEqual(issue.fieldKey, "transport.attestation")
        XCTAssertTrue(issue.isBlocking)
        // La fiche à ouvrir doit être identifiable : c'est ce qui permet de
        // renvoyer l'utilisateur au bon écran sans perdre son brouillon.
        XCTAssertNotNil(issue.sourceID)
    }

    func testWarningDoesNotBlock() throws {
        let json = """
        [{"code":"patient.address_missing","source_module":"patient",
          "source_id":null,"field_key":"patient.address",
          "message":"Adresse postale absente","severity":"warning"}]
        """.data(using: .utf8)!

        let issue = try XCTUnwrap(try JSONDecoder().decode([InvoiceIssue].self, from: json).first)
        XCTAssertFalse(issue.isBlocking)
        XCTAssertNil(issue.sourceID)
    }

    func testPricingLineDetectsAnImbalance() throws {
        let json = """
        [{"code":"kxn","base_cents":1848,"organisme_cents":1201,"insured_cents":647},
         {"code":"fx","base_cents":2600,"organisme_cents":1690,"insured_cents":900}]
        """.data(using: .utf8)!

        let lines = try JSONDecoder().decode([InvoiceLineDTO].self, from: json)
        // Le formulaire imprime « part assuré = base − part organisme ».
        XCTAssertTrue(lines[0].isBalanced)
        // 1690 + 900 = 2590, et non 2600 : l'écart doit être visible.
        XCTAssertFalse(lines[1].isBalanced)
    }

    func testPricingLineCarriesTheComplementaryShare() throws {
        // Tiers payant AMO ET AMC : la complémentaire règle le ticket
        // modérateur, la part assuré est nulle. Cas 15, 15 Bis, 21 et 22 du
        // cahier de test CNDA.
        let json = #"""
        [{"code":"fx","base_cents":9108,"organisme_cents":5920,
          "amc_cents":3188,"insured_cents":0}]
        """#.data(using: .utf8)!

        let line = try XCTUnwrap(try JSONDecoder().decode([InvoiceLineDTO].self, from: json).first)
        XCTAssertEqual(line.amcCents, 3188)
        // Le recoupement est ternaire depuis que la part complémentaire existe.
        XCTAssertTrue(line.isBalanced)
        // Le 606b n'a pas de colonne complémentaire : sa part assuré est la
        // part non couverte par l'AMO, quel qu'en soit le payeur.
        XCTAssertEqual(line.paperInsuredCents, 3188)
    }

    func testPricingLineToleratesPayloadsWithoutTheComplementaryShare() throws {
        // Une facture figée avant l'introduction de la part complémentaire ne
        // se réécrit pas : son absence vaut zéro, jamais un échec de décodage.
        let json = #"""
        [{"code":"fx","base_cents":2600,"organisme_cents":1690,"insured_cents":910}]
        """#.data(using: .utf8)!

        let line = try XCTUnwrap(try JSONDecoder().decode([InvoiceLineDTO].self, from: json).first)
        XCTAssertEqual(line.amcCents, 0)
        XCTAssertTrue(line.isBalanced)
    }

    func testB2FileIdentifierIsReadAtTheNormPosition() {
        // Colonne « ID Fichier B2 — T0 (50-55) » du plan de tests personnalisé.
        // La zone est cadrée à gauche et complétée d'espaces.
        let head = String(repeating: " ", count: 49) + "107   " + String(repeating: " ", count: 73)
        let file = makeFile(records: [head])
        XCTAssertEqual(file.b2FileIdentifier, "107")
    }

    func testTestPlanExportMatchesTheCndaWorkbookColumns() {
        let joue = CndaTestPlanRowDTO(
            caseCode: "03", noteCode: "CONV", requiredEvidence: "B2",
            selectedForExam: false, psNumber: "992521013",
            invoiceNumber: "F-CAS-0003", batchNumber: "LOT-2026-703",
            b2FileID: "703", sentAt: Date(timeIntervalSince1970: 1_751_356_800),
            returnReference: "531", status: "paye"
        )
        let aJouer = CndaTestPlanRowDTO(
            caseCode: "NP 01", noteCode: "Cas non passant",
            requiredEvidence: "Copies d'écran", selectedForExam: true,
            psNumber: nil, invoiceNumber: nil, batchNumber: nil, b2FileID: nil,
            sentAt: nil, returnReference: "", status: "a_jouer"
        )
        let export = TestPlanExport(rows: [joue, aJouer])

        // Un tableur français lit la virgule comme séparateur décimal : le
        // point-virgule est le seul séparateur de colonnes qui ne casse rien.
        XCTAssertTrue(export.csv.contains("N° CAS;Notes;N° Facturation;N° Facture;N° Lot;"))
        XCTAssertTrue(export.csv.contains("03;CONV;992521013;F-CAS-0003;LOT-2026-703;703;"))
        // Un cas non joué garde sa ligne, colonnes vides : c'est ce qui rend
        // visible ce qui reste à faire avant le dépôt.
        XCTAssertTrue(export.csv.contains("NP 01;Cas non passant;;;;;"))
        XCTAssertEqual(export.aJouer, 1)

        XCTAssertTrue(joue.selectedForExam == false && aJouer.selectedForExam)
        XCTAssertTrue(aJouer.needsPaper == false)
        XCTAssertEqual(joue.statusLabel, "Payé")
        XCTAssertEqual(aJouer.statusLabel, "À jouer")
    }

    func testPreflightSeparatesBlockingFromInformational() {
        // Le contrôle avant envoi ne doit pas tout bloquer : une position du
        // plan encore à confirmer se signale sans empêcher la transmission.
        let bloquant = PreflightIssue(
            code: "file.declared_amount", severity: "error",
            message: "Le pied de lot déclare 999999 centimes, la somme des factures vaut 9108."
        )
        let avertissement = PreflightIssue(
            code: "layout.unconfirmed", severity: "warning",
            message: "6 positions du plan B2 restent à confirmer."
        )
        XCTAssertTrue(bloquant.isBlocking)
        XCTAssertFalse(avertissement.isBlocking)

        let rapport = PreflightReport(batchNumber: "LOT-2026-703",
                                      issues: [bloquant, avertissement])
        XCTAssertEqual(rapport.bloquantes.count, 1)
        XCTAssertEqual(rapport.avertissements.count, 1)
    }

    // MARK: - Largeur des enregistrements

    private func makeFile(records: [String]) -> TransmissionFileDTO {
        TransmissionFileDTO(
            id: UUID(), batchID: UUID(), filename: "751234567_LOT-2026-046.b2",
            content: records.joined(separator: "\n"),
            sha256: String(repeating: "a", count: 64),
            recordCount: records.count, totalCents: 8668, isTest: true
        )
    }

    func testRecordWidthIsChecked() {
        // Un enregistrement d'une autre largeur fait rejeter le fichier en bloc
        // par le serveur Frontal, sans message exploitable. Le détecter avant
        // l'export évite un aller-retour de deux jours.
        let valid = makeFile(records: [
            String(repeating: " ", count: 128),
            String(repeating: "X", count: 128)
        ])
        XCTAssertTrue(valid.hasValidRecordWidth)

        let truncated = makeFile(records: [
            String(repeating: " ", count: 128),
            String(repeating: "X", count: 127)
        ])
        XCTAssertFalse(truncated.hasValidRecordWidth)
    }

    // MARK: - Refus hors ligne

    func testOfflineRepositoryRefusesRatherThanApproximates() async {
        // La facturation B2 exige le barème conventionnel et les contrôles
        // serveur. Rendre un montant approximatif serait pire que ne rien
        // rendre : il finirait sur un document réglementaire.
        let repository = UnavailableBillingRepository()

        await XCTAssertThrowsErrorAsync(try await repository.batches()) { error in
            XCTAssertEqual(error as? BillingError, .unavailable)
        }
        await XCTAssertThrowsErrorAsync(try await repository.pricing(invoiceID: UUID())) { error in
            XCTAssertEqual(error as? BillingError, .unavailable)
        }
        await XCTAssertThrowsErrorAsync(try await repository.validate(invoiceID: UUID())) { error in
            XCTAssertEqual(error as? BillingError, .unavailable)
        }
    }

    func testErrorsAreExplainedInBusinessTerms() {
        // Un code SQL brut n'aide pas l'utilisateur : chaque refus du serveur a
        // une traduction métier.
        XCTAssertTrue(BillingError.fileMissing.errorDescription?.contains("fichier B2") == true)
        XCTAssertTrue(BillingError.batchTooOld.errorDescription?.contains("90 jours") == true)
        XCTAssertTrue(BillingError.testNumberInProduction.errorDescription?.contains("test") == true)

        // Cas non passant NP 02 du cahier de test CNDA. C'est ce message que
        // l'examinateur verra en copie d'écran : il doit énoncer la règle, et
        // non le nom de la contrainte SQL qui l'a fait échouer.
        let refusal = BillingError.sharedRefusalExcludesThirdParty.errorDescription
        XCTAssertTrue(refusal?.contains("transport partagé") == true)
        XCTAssertTrue(refusal?.contains("paiement direct") == true)
        XCTAssertFalse(refusal?.contains("constraint") == true)
    }

    func testARefusedValidationStatesTheServerReasons() throws {
        // Cas non passants NP 01 et NP 03 : la validation est refusée, et c'est
        // le motif du serveur que l'utilisateur doit lire, pas un compte de
        // points à corriger.
        let json = Data("""
        [{"code": "transport.chain_broken", "source_module": "transport", "source_id": null,
          "field_key": "transport.origin_insee", "severity": "error",
          "message": "Trajets du 01/07/2025 incohérents : celui de 17h00 part de la commune 38185 alors que le précédent a déposé le patient à 26362."}]
        """.utf8)
        let issues = try JSONDecoder().decode([InvoiceIssue].self, from: json)
        let message = CndaBillingView.refusDeValidation(issues)
        XCTAssertTrue(message.hasPrefix("Validation refusée par le serveur"))
        XCTAssertTrue(message.contains("part de la commune 38185 alors que le précédent a déposé le patient à 26362"))
        // Sans motif lisible, le refus générique reste affiché.
        XCTAssertEqual(CndaBillingView.refusDeValidation([]),
                       BillingError.incomplete(blocking: 1).errorDescription)
    }

    func testTariffHistoryDecodesTheServerDayDates() throws {
        // Réponse réelle de `tariff_referential_history`, relevée le 18/09/2026 :
        // les dates d'effet sont des `date` PostgreSQL, sans heure. Le décodeur
        // du SDK les refusait, et l'écran de sécurisation restait vide.
        let json = Data("""
        [{"effective_from": "2025-07-01", "effective_to": null, "is_current": true,
          "is_editable": false, "parameter_key": "tarif_km", "scope": "departement",
          "scope_value": "38", "source": "Convention-cadre du 29/07/2025, annexe 2",
          "value_cents": 122, "value_numeric": null},
         {"effective_from": "2024-01-01", "effective_to": "2025-07-01", "is_current": false,
          "is_editable": false, "parameter_key": "majoration_nuit", "scope": "national",
          "scope_value": "", "source": "Barème antérieur", "value_cents": null, "value_numeric": 0.5}]
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601   // celle d'un SDK : horodatages complets seulement
        let rows = try decoder.decode([TariffHistoryDTO].self, from: json)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(PostgresDay.text(from: rows[0].effectiveFrom), "2025-07-01")
        XCTAssertNil(rows[0].effectiveTo)
        XCTAssertEqual(rows[0].valueCents, 122)
        XCTAssertFalse(rows[0].isEditable)
        XCTAssertEqual(PostgresDay.text(from: rows[1].effectiveTo), "2025-07-01")
        XCTAssertEqual(rows[1].valueNumeric, 0.5)
    }

    func testSecuredDataShowsRatesAsPercentagesAndForfaitTypes() {
        // § 2.7 du cahier : « % d'abattement selon le nombre de malades »,
        // « coefficient de majoration », « type de forfait ».
        XCTAssertEqual(SecuredDataRow.numeric(0.23, key: "abattement_2_patients"), "23 %")
        XCTAssertEqual(SecuredDataRow.numeric(0.05, key: "abattement_trajet_seul"), "5 %")
        XCTAssertEqual(SecuredDataRow.numeric(0.5, key: "majoration_nuit"), "50 %")
        XCTAssertEqual(SecuredDataRow.numeric(33, key: "seuil_trajet_seul_km"), "33")
        XCTAssertEqual(SecuredDataRow.numeric(0.5, key: "vide_coefficient_avant_seuil"), "0,5")
        XCTAssertEqual(SecuredDataRow.forfaitType("forfait_fx1"), "FX1")
        XCTAssertEqual(SecuredDataRow.forfaitType("forfait_fx2"), "FX2")
        XCTAssertNil(SecuredDataRow.forfaitType("forfait_distance_min_km"))
    }

    func testAServiceMessageDiagnosticIsDecodedFromItsOwnKeys() throws {
        // Le message de service 2111 reçu le 18/09/2026 pour le test technique
        // CNDA, en-têtes réduits : corps BASE64, texte « CLÉ=VALEUR ».
        let brut = """
        Subject: IR/00000992521013/2026091822114883822/2111
        Content-Description: SERVICE/REJET_FICHIER
        Content-Transfer-Encoding: BASE64

        W0ZJQ0hJRVJdCkRBVEVfUkVDPTE4LzA5LzIwMjYKSEVVUkVfUkVDPTIyOjExOjQ4CltESUFH
        XQpEQVRFX1JFSkVUPTE4LzA5LzIwMjYKSEVVUkVfUkVKRVQ9MjI6MTE6NDgKQ09ERV9SRUpF
        VD0yMTExCkxJQl9SRUpFVD1UMDAwIDogbnVtZXJvIGVtZXR0ZXVyIG5vbiBudW1lcmlxdWUK
        REVTQ19DSEFNUD1OdW1FbWV0LgpWQUxfQ0hBTVA9WFhYWFhYWFhYWFhYWFgKT0ZGU0VUPTYK
        VFlQRV9FTlI9MApNT1RJRj1ub24gbnVtZXJpcXVlCg==
        """
        let item = ReturnFileDTO(
            id: UUID(), kind: "message_service", reference: "2111",
            filename: "IR/00000992521013/2026091822114883822/2111", content: brut,
            batchID: UUID(), invoiceID: nil, receivedAt: nil, acknowledgedAt: nil,
            parsed: false, parseErrorCode: "SPEC_ABSENTE", parseErrorMessage: "")
        let diagnostic = item.serviceDiagnostic
        XCTAssertEqual(diagnostic["CODE_REJET"], "2111")
        XCTAssertEqual(diagnostic["LIB_REJET"], "T000 : numero emetteur non numerique")
        XCTAssertEqual(diagnostic["VAL_CHAMP"], "XXXXXXXXXXXXXX")
        XCTAssertEqual(diagnostic["OFFSET"], "6")
        XCTAssertEqual(diagnostic["DATE_REJET"], "18/09/2026")

        // Un RSP n'est pas un message de service ; un corps illisible ne rend rien.
        let rsp = ReturnFileDTO(
            id: UUID(), kind: "rsp", reference: "531", filename: "RSP", content: brut,
            batchID: nil, invoiceID: nil, receivedAt: nil, acknowledgedAt: nil,
            parsed: false, parseErrorCode: "", parseErrorMessage: "")
        XCTAssertTrue(rsp.serviceDiagnostic.isEmpty)
        let illisible = ReturnFileDTO(
            id: UUID(), kind: "message_service", reference: "2111", filename: "X",
            content: "Content-Transfer-Encoding: BASE64\n\n%%%pas du base64%%%",
            batchID: nil, invoiceID: nil, receivedAt: nil, acknowledgedAt: nil,
            parsed: false, parseErrorCode: "", parseErrorMessage: "")
        XCTAssertTrue(illisible.serviceDiagnostic.isEmpty)
    }

    // MARK: - Statuts de lot

    func testBatchStatusesAreTranslatedAndGated() throws {
        let json = """
        [{"id":"c7f0d553-258b-4e88-9711-2c2031f45bad","number":"LOT-2026-046",
          "status":"prepare","prepared_at":null,"sent_at":null},
         {"id":"c7f0d553-258b-4e88-9711-2c2031f45bae","number":"LOT-2026-045",
          "status":"envoye","prepared_at":null,"sent_at":null}]
        """.data(using: .utf8)!

        let batches = try JSONDecoder().decode([TransmissionBatchDTO].self, from: json)
        XCTAssertEqual(batches[0].statusLabel, "Préparé")
        XCTAssertTrue(batches[0].canBeSent)
        // Un lot déjà envoyé ne se renvoie pas : le numéro de lot doit changer
        // à chaque transmission pendant les 160 jours de rétention du serveur.
        XCTAssertEqual(batches[1].statusLabel, "Envoyé")
        XCTAssertFalse(batches[1].canBeSent)
    }
}

/// Équivalent asynchrone de `XCTAssertThrowsError`, absent de XCTest.
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ handler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Aucune erreur levée.", file: file, line: line)
    } catch {
        handler(error)
    }
}
