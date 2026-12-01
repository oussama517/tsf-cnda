import XCTest
import SwiftData
@testable import TSF

@MainActor
final class TSFTests: XCTestCase {
    func testRegistrationDraftNeverEncodesPasswords() throws {
        var draft = RegistrationDraft()
        draft.firstName = "Camille"
        draft.password = "Secret123"
        draft.passwordConfirmation = "Secret123"

        let data = try JSONEncoder().encode(draft)
        let encoded = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(encoded.contains("Secret123"))

        let restored = try JSONDecoder().decode(RegistrationDraft.self, from: data)
        XCTAssertEqual(restored.firstName, "Camille")
        XCTAssertTrue(restored.password.isEmpty)
        XCTAssertTrue(restored.passwordConfirmation.isEmpty)
    }

    func testLoginDraftNeverEncodesPassword() throws {
        let draft = LoginDraft(identifier: "camille@tsf.fr", password: "Secret123")
        let data = try JSONEncoder().encode(draft)
        let restored = try JSONDecoder().decode(LoginDraft.self, from: data)

        XCTAssertEqual(restored.identifier, "camille@tsf.fr")
        XCTAssertTrue(restored.password.isEmpty)
    }

    func testValidationRules() {
        XCTAssertTrue(Validator.isValidEmail("contact@tsf.fr"))
        XCTAssertFalse(Validator.isValidEmail("contact"))
        XCTAssertTrue(Validator.isValidPassword("Transport1"))
        XCTAssertFalse(Validator.isValidPassword("transport"))
    }

    func testMenuOrderIsStable() {
        XCTAssertEqual(AppSection.allCases.map(\.title), [
            "Patients", "Transports", "Agenda", "Prescriptions", "Factures",
            "Factures libres", "Télétransmissions", "Retours NOEMIE",
            "Suivi financier", "États", "Transports partagés", "Structure",
            "Administration / Options"
        ])
    }

    func testAkosSubmenuOrderAndParentsAreStable() {
        XCTAssertEqual(AppSubsection.structureItems.map(\.title), [
            "Caisses", "Mutuelles", "Prescripteurs", "Véhicules", "Chauffeurs",
            "Sites", "Articles", "Clients divers", "Contacts", "Codes postaux"
        ])
        XCTAssertEqual(AppSubsection.administrationItems.map(\.title), [
            "Tarifs", "TVA", "Modes de règlement", "Options"
        ])
        XCTAssertTrue(AppSubsection.structureItems.allSatisfy { $0.parent == .structure })
        XCTAssertTrue(AppSubsection.administrationItems.allSatisfy { $0.parent == .administration })
    }

    func testSessionSubsectionDecodingIsBackwardCompatible() throws {
        let legacy = Data(#"{"route":"authenticated","registrationStep":0,"selectedSection":"structure","forgotEmail":""}"#.utf8)
        let restored = try JSONDecoder().decode(AppSessionState.self, from: legacy)
        XCTAssertEqual(restored.selectedSection, .structure)
        XCTAssertNil(restored.selectedSubsection)

        let state = AppSessionState(
            route: .authenticated,
            selectedSection: .administration,
            selectedSubsection: .paymentMethods
        )
        let roundTrip = try JSONDecoder().decode(AppSessionState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(roundTrip.selectedSubsection, .paymentMethods)
    }

    func testReferenceCatalogPropagatesSelectionsIntoWorkflowDrafts() {
        let workflow = PrototypeWorkflowStore()
        let catalog = workflow.referenceCatalog

        workflow.selectFund(catalog.funds[1].id)
        workflow.selectMutual(catalog.mutuals[0].id)
        workflow.selectPrescriber(catalog.prescribers[0].id)
        workflow.selectDriver(catalog.drivers[1].id)
        workflow.selectVehicle(catalog.vehicles[1].id)

        XCTAssertEqual(workflow.prescriptionDraft.fundID, catalog.funds[1].id)
        XCTAssertEqual(workflow.prescriptionDraft.fund, catalog.funds[1].title)
        XCTAssertEqual(workflow.prescriptionDraft.mutualID, catalog.mutuals[0].id)
        XCTAssertEqual(workflow.prescriptionDraft.prescriberID, catalog.prescribers[0].id)
        XCTAssertEqual(workflow.transportDraft.driver, catalog.drivers[1].displayName)
        XCTAssertEqual(workflow.transportDraft.vehicleRegistration, catalog.vehicles[1].registration)
        XCTAssertEqual(workflow.transportDraft.adsNumber, catalog.vehicles[1].adsNumber)
    }

    func testMockFreeInvoiceAndReportCatalogActions() {
        let catalog = PrototypeReferenceCatalog()
        let invoiceCount = catalog.freeInvoices.count
        let line = PrototypeFreeInvoiceLine(id: UUID(), label: "Prestation fictive", quantity: 2, unitPriceCents: 1250, vatRate: 20)

        catalog.addFreeInvoice(kind: "Devis", account: "Client fictif", paymentMethod: "Virement", lines: [line])
        catalog.registerReport(kind: "Journal des factures", start: .now, end: .now)

        XCTAssertEqual(catalog.freeInvoices.count, invoiceCount + 1)
        XCTAssertEqual(catalog.freeInvoices.first?.totalCents, 2500)
        XCTAssertEqual(catalog.reportRequests.count, 1)
    }

    func testDemoSeedIsIdempotentAndSupportsBothIdentifiers() throws {
        let persistence = try makePersistence()

        try persistence.seed.seedIfNeeded()
        try persistence.seed.seedIfNeeded()

        XCTAssertEqual(try persistence.context.fetchCount(FetchDescriptor<UserAccount>()), 1)
        let byUsername = try persistence.authentication.authenticate(
            identifier: "demo",
            password: SwiftDataDemoSeedService.demoPassword
        )
        let byEmail = try persistence.authentication.authenticate(
            identifier: "DEMO@TSF.FR",
            password: SwiftDataDemoSeedService.demoPassword
        )
        XCTAssertEqual(byUsername, byEmail)
        XCTAssertEqual(byEmail.email, SwiftDataDemoSeedService.demoEmail)
    }

    func testInvalidPasswordAndUnknownAccountAreRejected() throws {
        let persistence = try seededPersistence()

        XCTAssertThrowsError(try persistence.authentication.authenticate(identifier: "demo", password: "incorrect")) {
            XCTAssertEqual($0 as? AuthenticationError, .invalidCredentials)
        }
        XCTAssertThrowsError(try persistence.authentication.authenticate(identifier: "inconnu@tsf.fr", password: "Secret123")) {
            XCTAssertEqual($0 as? AuthenticationError, .invalidCredentials)
        }
    }

    func testRegistrationCreatesPersistentAccountAndIsolatesCompanyData() throws {
        let persistence = try seededPersistence()
        let draft = registrationDraft()

        let account = try persistence.authentication.register(draft)
        let authenticated = try persistence.authentication.authenticate(
            identifier: "nouveau@tsf.fr",
            password: "Nouveau2026!"
        )

        XCTAssertEqual(account, authenticated)
        XCTAssertEqual(try persistence.context.fetchCount(FetchDescriptor<UserAccount>()), 2)
        XCTAssertEqual(persistence.business.dashboard(companyID: account.companyID), DashboardSummary())
        XCTAssertTrue(persistence.business.rows(for: .patients, companyID: account.companyID, accountID: account.id).isEmpty)
    }

    func testRegistrationRejectsDuplicateEmailAndSiret() throws {
        let persistence = try seededPersistence()
        var emailDuplicate = registrationDraft()
        emailDuplicate.email = "DEMO@TSF.FR"

        XCTAssertThrowsError(try persistence.authentication.register(emailDuplicate)) {
            XCTAssertEqual($0 as? AuthenticationError, .duplicateEmail)
        }

        var siretDuplicate = registrationDraft()
        siretDuplicate.siret = "123 456 789 00012"
        XCTAssertThrowsError(try persistence.authentication.register(siretDuplicate)) {
            XCTAssertEqual($0 as? AuthenticationError, .duplicateSiret)
        }
        XCTAssertEqual(try persistence.context.fetchCount(FetchDescriptor<UserAccount>()), 1)
    }

    func testPasswordResetReplacesOldCredential() throws {
        let persistence = try seededPersistence()
        let account = try persistence.authentication.authenticate(
            identifier: "demo",
            password: SwiftDataDemoSeedService.demoPassword
        )

        try persistence.authentication.resetPassword(accountID: account.id, newPassword: "Modifie2026!")

        XCTAssertThrowsError(try persistence.authentication.authenticate(
            identifier: "demo",
            password: SwiftDataDemoSeedService.demoPassword
        ))
        XCTAssertNoThrow(try persistence.authentication.authenticate(identifier: "demo", password: "Modifie2026!"))
    }

    func testDemoDashboardAndAllSectionsComeFromSwiftData() throws {
        let persistence = try seededPersistence()
        let account = try persistence.authentication.authenticate(
            identifier: "demo",
            password: SwiftDataDemoSeedService.demoPassword
        )

        XCTAssertEqual(
            persistence.business.dashboard(companyID: account.companyID),
            DashboardSummary(transportsToday: 8, upcoming: 3, toInvoice: 5, rejectedInvoices: 1)
        )
        for section in AppSection.allCases {
            XCTAssertFalse(
                persistence.business.rows(for: section, companyID: account.companyID, accountID: account.id).isEmpty,
                "La rubrique \(section.title) doit contenir des données de démonstration."
            )
        }
    }

    func testResetRemovesCustomAccountsAndRecreatesDemo() throws {
        let persistence = try seededPersistence()
        _ = try persistence.authentication.register(registrationDraft())

        try persistence.seed.resetAndSeed()

        XCTAssertEqual(try persistence.context.fetchCount(FetchDescriptor<UserAccount>()), 1)
        XCTAssertNoThrow(try persistence.authentication.authenticate(
            identifier: "demo",
            password: SwiftDataDemoSeedService.demoPassword
        ))
        XCTAssertThrowsError(try persistence.authentication.authenticate(
            identifier: "nouveau@tsf.fr",
            password: "Nouveau2026!"
        ))
    }

    func testAppStoreLoginPreventsDoubleSubmissionAndLoadsDashboard() async throws {
        let persistence = try makePersistence()
        let suite = "TSFTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(
            defaults: defaults,
            modelContainer: persistence.container,
            credentialStore: persistence.credentials
        )
        store.loginDraft = LoginDraft(identifier: "demo", password: SwiftDataDemoSeedService.demoPassword)
        let persistedValues = defaults.persistentDomain(forName: suite)?.values.compactMap { $0 as? Data } ?? []
        XCTAssertFalse(persistedValues.contains { String(decoding: $0, as: UTF8.self).contains(SwiftDataDemoSeedService.demoPassword) })

        async let first = store.authenticate()
        async let second = store.authenticate()
        let results = await [first, second]

        XCTAssertEqual(results.filter { $0 }.count, 1)
        XCTAssertEqual(store.route, .authenticated)
        XCTAssertNotNil(store.activeAccountID)
        XCTAssertEqual(store.dashboardSummary.transportsToday, 8)
        XCTAssertEqual(store.dashboardSummary.upcoming, 3)
        XCTAssertEqual(store.dashboardSummary.toInvoice, 5)
        XCTAssertEqual(store.dashboardSummary.rejectedInvoices, 1)
        XCTAssertTrue(store.loginDraft.password.isEmpty)
    }

    func testLegacyAuthenticatedSessionWithoutAccountReturnsToLogin() throws {
        let persistence = try makePersistence()
        let suite = "TSFTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = AppSessionState(route: .authenticated, activeAccountID: nil)
        defaults.set(try JSONEncoder().encode(legacy), forKey: "tsf.prototype.session")

        let store = AppStore(
            defaults: defaults,
            modelContainer: persistence.container,
            credentialStore: persistence.credentials
        )

        XCTAssertEqual(store.route, .login)
        XCTAssertNil(store.activeAccountID)
    }

    func testRegisteredAccountSurvivesContainerReopen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TSFTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("TSFDatabase.store")
        let credentials = MemoryCredentialStore()

        let originalAccount: AccountSnapshot = try {
            let container = try DatabaseFactory.make(storeURL: storeURL)
            let context = ModelContext(container)
            let repository = SwiftDataAuthenticationRepository(context: context, credentials: credentials)
            return try repository.register(registrationDraft())
        }()

        let reopenedContainer = try DatabaseFactory.make(storeURL: storeURL)
        let reopenedRepository = SwiftDataAuthenticationRepository(
            context: ModelContext(reopenedContainer),
            credentials: credentials
        )
        let reopenedAccount = try reopenedRepository.authenticate(
            identifier: "nouveau@tsf.fr",
            password: "Nouveau2026!"
        )

        XCTAssertEqual(reopenedAccount, originalAccount)
    }

    private typealias Persistence = (
        container: ModelContainer,
        context: ModelContext,
        credentials: MemoryCredentialStore,
        seed: SwiftDataDemoSeedService,
        authentication: SwiftDataAuthenticationRepository,
        business: SwiftDataBusinessRepository
    )

    private func makePersistence() throws -> Persistence {
        let container = try DatabaseFactory.make(inMemory: true)
        let context = ModelContext(container)
        let credentials = MemoryCredentialStore()
        return (
            container,
            context,
            credentials,
            SwiftDataDemoSeedService(context: context, credentials: credentials),
            SwiftDataAuthenticationRepository(context: context, credentials: credentials),
            SwiftDataBusinessRepository(context: context)
        )
    }

    private func seededPersistence() throws -> Persistence {
        let persistence = try makePersistence()
        try persistence.seed.seedIfNeeded()
        return persistence
    }

    private func registrationDraft() -> RegistrationDraft {
        var draft = RegistrationDraft()
        draft.firstName = "Nora"
        draft.lastName = "Petit"
        draft.email = "nouveau@tsf.fr"
        draft.phone = "06 44 55 66 77"
        draft.password = "Nouveau2026!"
        draft.passwordConfirmation = "Nouveau2026!"
        draft.companyName = "Taxi Santé Nora"
        draft.siret = "98765432100019"
        draft.address = "8 avenue de France"
        draft.postalCode = "75013"
        draft.city = "Paris"
        draft.activities = [.taxi, .vsl]
        return draft
    }
}
