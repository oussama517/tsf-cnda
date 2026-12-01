import XCTest
import SwiftData
@testable import TSF

/// Tests hors ligne de la rubrique Patients.
///
/// Ils n'ouvrent aucune connexion : ils portent sur les règles que
/// l'application applique elle-même — forme et clé du NIR, normalisation,
/// recherche, cache SwiftData. Les mêmes règles sont éprouvées côté serveur par
/// `supabase/tests/09_b2_referentials.sql` : c'est voulu, la validation locale
/// sert la saisie, le serveur reste l'autorité.
@MainActor
final class PatientTests: XCTestCase {
    private var container: ModelContainer!
    private var repository: SwiftDataPatientRepository!
    private let companyID = UUID()

    override func setUpWithError() throws {
        try super.setUpWithError()
        container = try DatabaseFactory.make(inMemory: true)
        repository = SwiftDataPatientRepository(context: ModelContext(container))
    }

    override func tearDownWithError() throws {
        repository = nil
        container = nil
        try super.tearDownWithError()
    }

    // MARK: - NIR

    func testNIRAcceptsThirteenCharactersWithoutKey() throws {
        // Le formulaire 606b sépare le numéro de sa clé, et les fiches déjà
        // saisies ne portent que le numéro : les refuser condamnerait le stock.
        XCTAssertEqual(try NIR.validate("1800175123456"), "1800175123456")
    }

    func testNIRVerifiesTheControlKeyWhenItIsSupplied() throws {
        XCTAssertEqual(NIR.controlKey(forBody: "1800175123456"), 60)
        XCTAssertEqual(try NIR.validate("180017512345660"), "180017512345660")

        XCTAssertThrowsError(try NIR.validate("180017512345661")) { error in
            XCTAssertEqual(error as? PatientValidationError, .invalidNIRKey)
        }
    }

    func testNIRAppliesTheCorsicanSubstitution() throws {
        // 2A devient 19 puis l'on retranche 1 000 000 ; sans cette règle, tout
        // assuré corse serait refusé.
        XCTAssertEqual(NIR.controlKey(forBody: "180012A123456"), 47)
        XCTAssertEqual(try NIR.validate("180012A12345647"), "180012A12345647")
        XCTAssertNotEqual(NIR.controlKey(forBody: "180012B123456"),
                          NIR.controlKey(forBody: "180012A123456"))
    }

    func testNIRNormalisesSeparatorsInsteadOfRejectingThem() throws {
        XCTAssertEqual(try NIR.validate("1 80 01 75 123 456 60"), "180017512345660")
        XCTAssertEqual(try NIR.validate("1-80-01-75-123-456"), "1800175123456")
    }

    func testNIRRejectsMalformedValues() {
        for value in ["12345", "9800175123456", "1800175123456789", "1800175X23456"] {
            XCTAssertThrowsError(try NIR.validate(value), "« \(value) » aurait dû être refusé.") { error in
                XCTAssertEqual(error as? PatientValidationError, .malformedNIR)
            }
        }
    }

    func testEmptyNIRIsAbsenceNotAnError() throws {
        // Une fiche incomplète doit pouvoir être enregistrée : c'est le contrôle
        // de complétude de la facture qui refusera, pas la saisie du patient.
        XCTAssertNil(try NIR.validate(""))
        XCTAssertNil(try NIR.validate("   "))
    }

    func testNIRIsFormattedByGroupsForDisplay() {
        XCTAssertEqual(NIR.formatted("180017512345660"), "1 80 01 75 123 456 60")
        XCTAssertEqual(NIR.formatted("1800175123456"), "1 80 01 75 123 456")
    }

    // MARK: - Statut de dossier

    func testLegacyFrenchStatusesRemainReadable() {
        // Les fiches créées par la version précédente portaient des libellés
        // français ; la bascule ne doit pas les rendre illisibles.
        XCTAssertEqual(PatientRecordStatus.fromStoredValue("Dossier complet"), .complet)
        XCTAssertEqual(PatientRecordStatus.fromStoredValue("À vérifier"), .aVerifier)
        XCTAssertEqual(PatientRecordStatus.fromStoredValue("a_verifier"), .aVerifier)
        XCTAssertEqual(PatientRecordStatus.fromStoredValue("n’importe quoi"), .incomplet)
        // « ALD » n'est pas un état de dossier mais un motif d'exonération : il
        // est relu comme « à vérifier » plutôt que perdu.
        XCTAssertEqual(PatientRecordStatus.fromStoredValue("ALD"), .aVerifier)
    }

    // MARK: - Validation d'une fiche

    func testValidationTrimsAndRejectsMissingNames() throws {
        let record = PatientRecord(companyID: companyID, firstName: "  Jean ", lastName: " Dupont  ",
                                   phone: " 06 11 22 33 44 ", city: " Paris ")
        let clean = try record.validated()
        XCTAssertEqual(clean.firstName, "Jean")
        XCTAssertEqual(clean.lastName, "Dupont")
        XCTAssertEqual(clean.city, "Paris")

        XCTAssertThrowsError(try PatientRecord(companyID: companyID, firstName: "Jean", lastName: " ").validated()) {
            XCTAssertEqual($0 as? PatientValidationError, .missingLastName)
        }
        XCTAssertThrowsError(try PatientRecord(companyID: companyID, firstName: "", lastName: "Dupont").validated()) {
            XCTAssertEqual($0 as? PatientValidationError, .missingFirstName)
        }
    }

    func testValidationRefusesABirthDateInTheFuture() {
        let record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont",
                                   birthDate: .now.addingTimeInterval(86_400))
        XCTAssertThrowsError(try record.validated()) {
            XCTAssertEqual($0 as? PatientValidationError, .birthDateInFuture)
        }
    }

    func testValidationDropsAnAccidentDateWithoutAccident() throws {
        // Sans cette règle, le 606b porterait une date d'accident sans que la
        // case correspondante soit cochée.
        let record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont",
                                   thirdPartyAccident: false, thirdPartyAccidentOn: .now)
        XCTAssertNil(try record.validated().thirdPartyAccidentOn)
    }

    // MARK: - Recherche

    func testSearchMatchesNameCityAndNIRDigits() {
        let record = PatientRecord(companyID: companyID, firstName: "Sofia", lastName: "Bernard",
                                   nir: "180017512345660", city: "Issy-les-Moulineaux")
        XCTAssertTrue(record.matches(""))
        XCTAssertTrue(record.matches("bernard"))
        XCTAssertTrue(record.matches("BERNARD"))
        // Un régulateur tape « issy » sans le tiret ni la casse d'origine.
        XCTAssertTrue(record.matches("issy"))
        // Le NIR est saisi par groupes : la recherche doit ignorer les espaces.
        XCTAssertTrue(record.matches("1 80 01"))
        XCTAssertFalse(record.matches("dupont"))
    }

    func testSearchIgnoresDiacritics() {
        let record = PatientRecord(companyID: companyID, firstName: "Hélène", lastName: "Rousséau")
        XCTAssertTrue(record.matches("rousseau"))
        XCTAssertTrue(record.matches("helene"))
    }

    // MARK: - Échange avec le serveur

    func testDTOUsesTheServerColumnNamesAndDateFormat() throws {
        let record = PatientRecord(
            id: UUID(), companyID: companyID, firstName: "Jean", lastName: "Dupont",
            birthName: "Durand", nir: "180017512345660",
            birthDate: PostgresDay.formatter.date(from: "1958-02-23"),
            phone: "06", city: "Paris", paymentCenter: "CPAM de Paris",
            mutualSection: "Section 01", status: .complet,
            thirdPartyAccident: true,
            thirdPartyAccidentOn: PostgresDay.formatter.date(from: "2026-01-04")
        )

        let json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(PatientDTO(record))
        ) as? [String: Any]

        XCTAssertEqual(json?["birth_date"] as? String, "1958-02-23")
        XCTAssertEqual(json?["third_party_accident_on"] as? String, "2026-01-04")
        XCTAssertEqual(json?["record_status"] as? String, "complet")
        XCTAssertEqual(json?["payment_center"] as? String, "CPAM de Paris")
        XCTAssertEqual(json?["mutual_section"] as? String, "Section 01")
        XCTAssertEqual(json?["birth_name"] as? String, "Durand")
    }

    func testDTORoundTripPreservesTheRecord() throws {
        let record = PatientRecord(
            companyID: companyID, firstName: "Claire", lastName: "Martin",
            nir: "1800175123456",
            birthDate: PostgresDay.formatter.date(from: "1970-04-11"),
            city: "Paris", status: .aVerifier
        )
        let data = try JSONEncoder().encode(PatientDTO(record))
        let decoded = try JSONDecoder().decode(PatientDTO.self, from: data).record

        XCTAssertEqual(decoded, record)
    }

    func testDTOCarriesNoSecret() throws {
        // Règle de la passation : aucun DTO ne transporte de mot de passe ni de
        // jeton. La fiche patient ne fait pas exception.
        let record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont")
        let json = String(data: try JSONEncoder().encode(PatientDTO(record)), encoding: .utf8) ?? ""
        for forbidden in ["password", "token", "secret", "anon_key", "service_role"] {
            XCTAssertFalse(json.lowercased().contains(forbidden),
                           "Le DTO patient contient « \(forbidden) ».")
        }
    }

    // MARK: - Dépôt local et cache

    func testLocalRepositoryStoresReadsAndDeletes() throws {
        let record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont",
                                   nir: "1800175123456", city: "Paris", status: .complet)
        _ = try repository.save(record)

        var list = try repository.patients(companyID: companyID)
        XCTAssertEqual(list.records.count, 1)
        XCTAssertEqual(list.records.first?.nir, "1800175123456")
        // Le dépôt local ne prétend jamais servir des données fraîches.
        XCTAssertEqual(list.source, .cache)

        var updated = try XCTUnwrap(list.records.first)
        updated.city = "Lyon"
        _ = try repository.save(updated)
        list = try repository.patients(companyID: companyID)
        XCTAssertEqual(list.records.count, 1, "La mise à jour a créé un doublon.")
        XCTAssertEqual(list.records.first?.city, "Lyon")

        try repository.delete(id: record.id, companyID: companyID)
        XCTAssertTrue(try repository.patients(companyID: companyID).records.isEmpty)
    }

    func testLocalRepositoryIsolatesCompanies() throws {
        let other = UUID()
        _ = try repository.save(PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont"))
        _ = try repository.save(PatientRecord(companyID: other, firstName: "Claire", lastName: "Martin"))

        XCTAssertEqual(try repository.patients(companyID: companyID).records.map(\.lastName), ["Dupont"])
        XCTAssertEqual(try repository.patients(companyID: other).records.map(\.lastName), ["Martin"])
    }

    func testLocalRepositoryRefusesAnInvalidNIRBeforeStoring() {
        let record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont",
                                   nir: "180017512345661")
        XCTAssertThrowsError(try repository.save(record)) {
            XCTAssertEqual($0 as? PatientValidationError, .invalidNIRKey)
        }
    }

    func testCacheDropsRecordsTheServerNoLongerReturns() throws {
        let kept = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont")
        let removed = PatientRecord(companyID: companyID, firstName: "Claire", lastName: "Martin")
        try repository.replaceAll([kept, removed], companyID: companyID)
        XCTAssertEqual(try repository.patients(companyID: companyID).records.count, 2)

        // Un patient supprimé ailleurs ne doit pas réapparaître hors ligne :
        // l'utilisateur agirait sur un dossier qui n'existe plus.
        try repository.replaceAll([kept], companyID: companyID)
        XCTAssertEqual(try repository.patients(companyID: companyID).records.map(\.lastName), ["Dupont"])
    }

    func testCacheUpdatesInPlaceRatherThanDuplicating() throws {
        var record = PatientRecord(companyID: companyID, firstName: "Jean", lastName: "Dupont", city: "Paris")
        try repository.replaceAll([record], companyID: companyID)
        record.city = "Lyon"
        try repository.replaceAll([record], companyID: companyID)

        let list = try repository.patients(companyID: companyID)
        XCTAssertEqual(list.records.count, 1)
        XCTAssertEqual(list.records.first?.city, "Lyon")
    }

    func testCacheLeavesOtherCompaniesAlone() throws {
        let other = UUID()
        _ = try repository.save(PatientRecord(companyID: other, firstName: "Claire", lastName: "Martin"))
        try repository.replaceAll([], companyID: companyID)

        XCTAssertEqual(try repository.patients(companyID: other).records.count, 1,
                       "Le rafraîchissement d’une société a effacé les fiches d’une autre.")
    }
}
