import XCTest
import Supabase
import CryptoKit
import PDFKit
import SwiftData
@testable import TSF

/// Tests d'intégration contre une stack Supabase locale réelle.
///
/// Ils sont **ignorés** si l'environnement n'est pas fourni, afin que
/// `xcodebuild test` reste exécutable sans Docker. Pour les lancer :
///
/// ```
/// TEST_RUNNER_SUPABASE_URL=http://127.0.0.1:54321 \
/// TEST_RUNNER_SUPABASE_ANON_KEY="$(supabase status -o json | jq -r .ANON_KEY)" \
/// TEST_RUNNER_TSF_DEMO_PASSWORD='...' \
/// xcodebuild ... test
/// ```
///
/// Ce que les tests hors ligne ne peuvent pas prouver et qui se joue ici : que
/// GoTrue accepte le compte du seed, que la RPC de login court fonctionne sans
/// session, que la RLS filtre bien ce que voit l'application, et que les erreurs
/// serveur arrivent avec le `hint` attendu.
@MainActor
final class SupabaseIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var repository: SupabaseAuthenticationRepository!
    private var demoPassword: String!

    private static let demoCompanyID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private static let demoAccountID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!

    override func setUp() async throws {
        try await super.setUp()

        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }

        demoPassword = password
        // Stockage en mémoire, et non le Trousseau : ce bundle de tests n'a pas
        // d'application hôte, le Trousseau y est donc inaccessible. Le SDK ne
        // pourrait pas relire la session et repartirait en `anon`, ce qui ferait
        // échouer chaque requête en 42501 pour une raison sans rapport avec ce
        // que l'on cherche à prouver.
        client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())
            )
        )
        repository = SupabaseAuthenticationRepository(client: client)
        // Aucune session ne doit fuiter d'un test à l'autre.
        await repository.signOut()
    }

    override func tearDown() async throws {
        await repository?.signOut()
        try await super.tearDown()
    }

    // MARK: - Connexion

    func testLoginWithShortIdentifierResolvesThroughTheServer() async throws {
        let account = try await repository.authenticate(identifier: "demo", password: demoPassword)

        XCTAssertEqual(account.id, Self.demoAccountID)
        XCTAssertEqual(account.companyID, Self.demoCompanyID)
        XCTAssertEqual(account.email, "demo@tsf.fr")
        XCTAssertEqual(account.firstName, "Camille")
    }

    func testLoginWithEmailYieldsTheSameAccount() async throws {
        let byEmail = try await repository.authenticate(identifier: "DEMO@TSF.FR",
                                                        password: demoPassword)
        await repository.signOut()
        let byUsername = try await repository.authenticate(identifier: "demo",
                                                           password: demoPassword)

        XCTAssertEqual(byEmail, byUsername)
    }

    func testWrongPasswordIsRejectedAsInvalidCredentials() async throws {
        do {
            _ = try await repository.authenticate(identifier: "demo", password: "mauvais")
            XCTFail("Un mot de passe erroné a été accepté.")
        } catch let failure as RemoteFailure {
            XCTAssertEqual(failure.error, .invalidCredentials)
        }
    }

    /// Un pseudo inconnu doit être indistinguable d'un mot de passe erroné,
    /// sans quoi on saurait quels pseudos existent.
    func testUnknownUsernameIsIndistinguishableFromAWrongPassword() async throws {
        do {
            _ = try await repository.authenticate(identifier: "inconnu", password: demoPassword)
            XCTFail("Un pseudo inconnu a été accepté.")
        } catch let error as AuthenticationError {
            XCTAssertEqual(error, .invalidCredentials)
        }
    }

    // MARK: - Session

    func testSessionIsRestoredThenClearedBySignOut() async throws {
        _ = try await repository.authenticate(identifier: "demo", password: demoPassword)

        let restored = await repository.restoreSession()
        XCTAssertEqual(restored?.id, Self.demoAccountID)

        await repository.signOut()
        let afterSignOut = await repository.restoreSession()
        XCTAssertNil(afterSignOut, "La session doit être fermée après déconnexion.")
    }

    /// La déconnexion ferme la session : elle ne supprime rien côté serveur.
    func testSignOutLeavesServerDataIntact() async throws {
        _ = try await repository.authenticate(identifier: "demo", password: demoPassword)
        await repository.signOut()
        _ = try await repository.authenticate(identifier: "demo", password: demoPassword)

        let business = SupabaseBusinessRepository(client: client, fallback: UnusedBusinessRepository())
        let summary = try await business.dashboard(companyID: Self.demoCompanyID)

        XCTAssertEqual(summary, DashboardSummary(transportsToday: 8, upcoming: 3,
                                                 toInvoice: 5, rejectedInvoices: 1))
    }

    // MARK: - Tableau de bord

    func testDashboardComesFromTheServer() async throws {
        _ = try await repository.authenticate(identifier: "demo", password: demoPassword)

        let business = SupabaseBusinessRepository(client: client, fallback: UnusedBusinessRepository())
        let summary = try await business.dashboard(companyID: Self.demoCompanyID)

        XCTAssertEqual(summary, DashboardSummary(transportsToday: 8, upcoming: 3,
                                                 toInvoice: 5, rejectedInvoices: 1))
    }

    /// Sans session, la RPC est refusée au niveau du privilège : `anon` n'a pas
    /// le droit de l'exécuter, et l'échec survient donc avant tout accès aux
    /// données. Une version antérieure comptait sur un échec interne à la
    /// fonction, ce qui laissait la porte ouverte.
    func testDashboardIsDeniedWithoutSession() async throws {
        await repository.signOut()

        let business = SupabaseBusinessRepository(client: client, fallback: UnusedBusinessRepository())
        do {
            _ = try await business.dashboard(companyID: Self.demoCompanyID)
            XCTFail("Le tableau de bord a répondu sans session.")
        } catch let error as PostgrestError {
            XCTAssertEqual(error.code, "42501", "Le refus doit venir du privilège d’exécution.")
            // Et l'application sait le présenter correctement à l'utilisateur.
            XCTAssertEqual(
                RemoteErrorMapper.failure(hint: error.hint, code: error.code, message: error.message).error,
                .sessionExpired
            )
        }
    }

    // MARK: - Inscription

    func testRegistrationCreatesCompanyThenRejectsDuplicateSiret() async throws {
        let suffix = String(Int.random(in: 10_000 ... 99_999))
        var draft = RegistrationDraft()
        draft.firstName = "Nora"
        draft.lastName = "Petit"
        draft.email = "nora-\(suffix)@example.test"
        draft.phone = "06 44 55 66 77"
        draft.password = "Nouveau2026!"
        draft.passwordConfirmation = draft.password
        draft.companyName = "Taxi Santé \(suffix)"
        draft.siret = "9876543210\(suffix.prefix(4))"
        draft.address = "8 avenue de France"
        draft.postalCode = "75013"
        draft.city = "Paris"
        draft.activities = [.taxi, .vsl]

        let account = try await repository.register(draft)
        XCTAssertEqual(account.email, draft.email)
        XCTAssertNotEqual(account.companyID, Self.demoCompanyID,
                          "L’inscription doit créer une société distincte.")

        // La nouvelle société ne voit rien de la société de démonstration.
        let business = SupabaseBusinessRepository(client: client, fallback: UnusedBusinessRepository())
        let summary = try await business.dashboard(companyID: account.companyID)
        XCTAssertEqual(summary, DashboardSummary(),
                       "Une société neuve ne doit voir aucune donnée d’une autre société.")

        // Un autre utilisateur, le même SIRET : refus explicite sur le champ.
        await repository.signOut()
        var duplicate = draft
        duplicate.email = "autre-\(suffix)@example.test"
        duplicate.companyName = "Concurrent \(suffix)"

        do {
            _ = try await repository.register(duplicate)
            XCTFail("Un SIRET déjà enregistré a été accepté.")
        } catch let failure as RemoteFailure {
            XCTAssertEqual(failure.error, .duplicateSiret)
            XCTAssertEqual(failure.field, .siret,
                           "L’erreur doit désigner le champ SIRET du formulaire.")
        }
    }

    func testDuplicateEmailIsRejected() async throws {
        var draft = RegistrationDraft()
        draft.firstName = "Camille"
        draft.lastName = "Martin"
        draft.email = "demo@tsf.fr"
        draft.password = "Nouveau2026!"
        draft.passwordConfirmation = draft.password
        draft.companyName = "Doublon"
        draft.siret = "11111111100011"
        draft.address = "1 rue X"
        draft.postalCode = "75001"
        draft.city = "Paris"
        draft.activities = [.taxi]

        do {
            _ = try await repository.register(draft)
            XCTFail("Une adresse e-mail déjà utilisée a été acceptée.")
        } catch let failure as RemoteFailure {
            XCTAssertEqual(failure.error, .duplicateEmail)
            XCTAssertEqual(failure.field, .email)
        }
    }

    // MARK: - Mot de passe oublié

    /// Supabase envoie un lien et ne révèle jamais si l'adresse existe : les
    /// deux cas doivent donner le même résultat.
    func testPasswordResetAlwaysReportsInstructionsSent() async throws {
        let known = try await repository.requestPasswordReset(email: "demo@tsf.fr")
        let unknown = try await repository.requestPasswordReset(email: "personne@example.test")

        XCTAssertEqual(known, .instructionsSent)
        XCTAssertEqual(unknown, .instructionsSent)
    }
}

// MARK: - Rubrique Patients

/// Ce que les tests hors ligne ne peuvent pas prouver : que la RLS borne
/// réellement la liste à la société connectée, que le trigger serveur refuse un
/// NIR à clé fausse avec le `hint` attendu, et que la contrainte `on delete
/// restrict` protège un patient déjà transporté.
@MainActor
final class SupabasePatientIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var auth: SupabaseAuthenticationRepository!
    private var patients: SupabasePatientRepository!
    private var container: ModelContainer!
    private var created: [UUID] = []

    private static let demoCompanyID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    /// Jean Dupont : complété par le bloc B2 de `seed.sql`, et porteur de deux
    /// transports — c'est lui qui éprouve le refus de suppression.
    private static let seededPatientID = UUID(uuidString: "30000000-0000-0000-0000-000000000002")!

    override func setUp() async throws {
        try await super.setUp()

        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }

        client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())
            )
        )
        container = try DatabaseFactory.make(inMemory: true)
        auth = SupabaseAuthenticationRepository(client: client)
        patients = SupabasePatientRepository(
            client: client,
            cache: SwiftDataPatientRepository(context: ModelContext(container))
        )
        await auth.signOut()
        _ = try await auth.authenticate(identifier: "demo", password: password)
    }

    override func tearDown() async throws {
        // Les fiches créées ici vivent sur une base partagée : les laisser
        // fausserait les compteurs du jeu de démonstration.
        for id in created {
            try? await patients?.delete(id: id, companyID: Self.demoCompanyID)
        }
        created = []
        await auth?.signOut()
        try await super.tearDown()
    }

    private func makeRecord(lastName: String, nir: String? = nil) -> PatientRecord {
        let record = PatientRecord(
            companyID: Self.demoCompanyID,
            firstName: "Test",
            lastName: lastName,
            nir: nir,
            birthDate: PostgresDay.formatter.date(from: "1962-05-14"),
            phone: "01 02 03 04 05",
            city: "Paris",
            paymentCenter: "CPAM de Paris",
            status: .aVerifier
        )
        created.append(record.id)
        return record
    }

    func testListComesFromTheServerAndFillsTheCache() async throws {
        let list = try await patients.patients(companyID: Self.demoCompanyID)

        XCTAssertEqual(list.source, .server)
        XCTAssertFalse(list.records.isEmpty, "Le seed doit fournir des patients.")
        XCTAssertTrue(list.records.contains { $0.id == Self.seededPatientID })

        // Toutes les fiches appartiennent à la société connectée : c'est la RLS
        // qui le garantit, aucun filtre n'est envoyé par le client.
        XCTAssertTrue(list.records.allSatisfy { $0.companyID == Self.demoCompanyID })

        let cache = SwiftDataPatientRepository(context: ModelContext(container))
        let cached = try cache.patients(companyID: Self.demoCompanyID)
        XCTAssertEqual(cached.source, .cache)
        XCTAssertEqual(Set(cached.records.map(\.id)), Set(list.records.map(\.id)),
                       "Le cache local n’a pas été aligné sur la réponse du serveur.")
    }

    func testSeededPatientCarriesItsB2Fields() async throws {
        let list = try await patients.patients(companyID: Self.demoCompanyID)
        let jean = try XCTUnwrap(list.records.first { $0.id == Self.seededPatientID })

        XCTAssertEqual(jean.lastName, "Dupont")
        XCTAssertNotNil(jean.birthDate, "La date de naissance du 606b n’est pas remontée.")
        XCTAssertNotNil(jean.nir, "Le NIR du 606b n’est pas remonté.")
        XCTAssertEqual(jean.paymentCenter, "CPAM de Paris")
        XCTAssertEqual(jean.status, .complet)
    }

    func testCreateReadUpdateAndDelete() async throws {
        let record = makeRecord(lastName: "Intégration", nir: "1800175123456")
        let saved = try await patients.save(record)
        XCTAssertEqual(saved.id, record.id)
        XCTAssertEqual(saved.nir, "1800175123456")

        let afterCreate = try await patients.patients(companyID: Self.demoCompanyID)
        var reloaded = try XCTUnwrap(afterCreate.records.first { $0.id == record.id })
        XCTAssertEqual(reloaded.city, "Paris")

        reloaded.city = "Lyon"
        reloaded.status = .complet
        _ = try await patients.save(reloaded)

        let afterUpdate = try await patients.patients(companyID: Self.demoCompanyID)
        let updated = try XCTUnwrap(afterUpdate.records.first { $0.id == record.id })
        XCTAssertEqual(updated.city, "Lyon")
        XCTAssertEqual(updated.status, .complet)

        try await patients.delete(id: record.id, companyID: Self.demoCompanyID)
        let after = try await patients.patients(companyID: Self.demoCompanyID)
        XCTAssertFalse(after.records.contains { $0.id == record.id })
    }

    func testServerRefusesAnInvalidControlKey() async throws {
        // La validation locale attraperait déjà cette clé : on court-circuite
        // donc l'objet et l'on écrit directement, pour prouver que le serveur
        // refuserait aussi un client modifié ou une autre interface.
        let record = makeRecord(lastName: "CléFausse")
        do {
            _ = try await client
                .from("patients")
                .insert(PatientDTO(PatientRecord(
                    id: record.id, companyID: Self.demoCompanyID,
                    firstName: "Test", lastName: "CléFausse",
                    nir: "180017512345661"
                )))
                .execute()
            XCTFail("Le serveur a accepté un NIR à clé fausse.")
        } catch let error as PostgrestError {
            XCTAssertEqual(error.hint, "invalid_nir_key")
        }
    }

    func testInvalidNIRFromTheServerIsTranslatedForTheForm() async throws {
        // Même contrôle, mais vu depuis le dépôt : l'erreur doit revenir dans le
        // vocabulaire du formulaire, avec le champ à mettre en évidence.
        let record = makeRecord(lastName: "Traduction", nir: "180017512345661")
        do {
            _ = try await patients.save(record)
            XCTFail("Un NIR à clé fausse a été enregistré.")
        } catch let failure as PatientValidationError {
            XCTAssertEqual(failure, .invalidNIRKey)
            XCTAssertEqual(failure.field, .nir)
        }
    }

    func testDeletingAPatientWithTransportsIsRefused() async throws {
        // `on delete restrict` est délibéré : supprimer la fiche rendrait ses
        // factures inexplicables. L'erreur doit être lisible, pas un code brut.
        do {
            try await patients.delete(id: Self.seededPatientID, companyID: Self.demoCompanyID)
            XCTFail("Un patient porteur de transports a été supprimé.")
        } catch let failure as PatientRepositoryError {
            XCTAssertEqual(failure, .referencedByTransports)
        }

        let still = try await patients.patients(companyID: Self.demoCompanyID)
        XCTAssertTrue(still.records.contains { $0.id == Self.seededPatientID })
    }

    func testCompanyIdentifierSentByTheClientIsNeverTrusted() async throws {
        // La RLS compare `company_id` à celui du jeton : une valeur inventée est
        // refusée, elle n'est jamais acceptée sur parole.
        let intruder = PatientRecord(
            companyID: UUID(uuidString: "11000000-0000-0000-0000-000000000002")!,
            firstName: "Test", lastName: "Intrus"
        )
        do {
            _ = try await patients.save(intruder)
            XCTFail("Une fiche a été écrite chez une autre société.")
        } catch {
            XCTAssertFalse(error is PatientValidationError,
                           "Le refus doit venir du serveur, pas de la validation locale.")
        }
    }
}

// MARK: - Chaîne complète jusqu'au fichier B2

/// La chaîne que le pré-examen CNDA exige : créer une facture, la valider, la
/// mettre en lot, produire le fichier B2, le marquer envoyé et exploiter le
/// retour reçu.
///
/// Ce que les tests hors ligne ne peuvent pas prouver et qui se joue ici : que
/// le barème conventionnel résout réellement les montants, que le fichier
/// produit respecte la largeur de 128 caractères, et que son empreinte ne
/// change pas d'une génération à l'autre.
@MainActor
final class SupabaseBillingIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var auth: SupabaseAuthenticationRepository!
    private var billing: SupabaseBillingRepository!

    /// Facture de démonstration, lue et jamais consommée.
    private static let readyInvoiceID = UUID(uuidString: "70000000-0000-0000-0000-000000000090")!
    /// Facture RÉSERVÉE à la chaîne complète. Valider fige irréversiblement :
    /// consommer la facture de démonstration empêcherait ensuite les tests SQL
    /// d'éprouver le refus de valider une facture incomplète.
    private static let integrationInvoiceID = UUID(uuidString: "7a000000-0000-0000-0000-000000000001")!
    private var createdBatchID: UUID?

    override func setUp() async throws {
        try await super.setUp()

        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }

        client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())
            )
        )
        auth = SupabaseAuthenticationRepository(client: client)
        billing = SupabaseBillingRepository(client: client)
        await auth.signOut()
        _ = try await auth.authenticate(identifier: "demo", password: password)

        // La facture d'intégration est remise en état facturable.
        //
        // `validate_invoice` est idempotente : une facture déjà figée est
        // rendue telle quelle, SANS transition de statut. Après une première
        // exécution, la facture est donc figée mais reposée en brouillon, et
        // la mise en lot la refuse. Préparer ici plutôt que dans le test garde
        // la chaîne rejouable sans qu'aucune étape n'ait à connaître le passé
        // de la base.
        _ = try? await client.rpc("transition_invoice", params: [
            "p_invoice_id": Self.integrationInvoiceID.uuidString.lowercased(),
            "p_new_status": "a_facturer"
        ]).execute()
    }

    override func tearDown() async throws {
        // La stack est partagée : un lot laissé derrière soi empêcherait les
        // exécutions suivantes de remettre la facture en lot. Le figement de la
        // facture, lui, est irréversible par conception — c'est ce que le
        // formulaire exige, et le seed la reconstruit à chaque `db reset`.
        if let batch = createdBatchID, let client {
            _ = try? await client.from("transmission_batches")
                .delete().eq("id", value: batch.uuidString.lowercased()).execute()
        }
        // Le retour au brouillon est INCONDITIONNEL dès lors que le setUp a
        // eu lieu : il a rendu la facture facturable, et la laisser ainsi
        // ferait compter six factures à facturer au tableau de bord au lieu de
        // cinq. Le figement, lui, reste irréversible — c'est ce que le
        // formulaire exige, et le seed le reconstruit à chaque `db reset`.
        //
        // `client` est testé plutôt que déballé : quand la stack n'est pas
        // configurée, le setUp lève `XCTSkip` AVANT de l'affecter, et XCTest
        // appelle tout de même ce tearDown. Le déballer implicitement y faisait
        // planter le processus de test entier, emportant les suites hors ligne
        // qui n'ont rien à voir avec Supabase.
        if let client {
            _ = try? await client.rpc("transition_invoice", params: [
                "p_invoice_id": Self.integrationInvoiceID.uuidString.lowercased(),
                "p_new_status": "brouillon"
            ]).execute()
        }
        createdBatchID = nil
        await auth?.signOut()
        try await super.tearDown()
    }

    func testPricingComesFromTheServerAndBalances() async throws {
        let lines = try await billing.pricing(invoiceID: Self.readyInvoiceID)

        XCTAssertFalse(lines.isEmpty, "Le barème n’a produit aucune ligne.")
        // Chaque ligne, puis le total : c'est l'identité imprimée sur le 606b.
        for line in lines {
            XCTAssertTrue(line.isBalanced, "La ligne \(line.code) ne se recoupe pas.")
        }
        let base = lines.reduce(0) { $0 + $1.baseCents }
        let amo = lines.reduce(0) { $0 + $1.organismeCents }
        let assure = lines.reduce(0) { $0 + $1.insuredCents }
        XCTAssertEqual(base, amo + assure)

        // Le total exact dépend du CALENDRIER, et le taire rendrait ce test
        // faux un jour sur sept : la convention taxi majore les dimanches
        // comme les jours fériés, et le jeu de démonstration est réancré sur
        // le jour courant. Le forfait sert de témoin — 26,00 € hors
        // majoration — plutôt qu'une logique de calendrier recopiée ici, qui
        // divergerait du moteur à la première correction.
        let forfait = try XCTUnwrap(lines.first { $0.code == "fx" })
        if forfait.baseCents == 2600 {
            XCTAssertEqual(base, 8668, "Le jeu de démonstration doit totaliser 86,68 €.")
        } else {
            XCTAssertGreaterThan(base, 8668,
                "Un jour majoré doit coûter plus cher, pas moins.")
        }

        // Les cinq compartiments du formulaire sont exercés.
        XCTAssertEqual(Set(lines.map(\.code)), ["fx", "kxn", "sx1", "pea", "tmr"])
    }

    func testReadinessReportsNothingBlockingOnTheDemoInvoice() async throws {
        let issues = try await billing.issues(invoiceID: Self.readyInvoiceID)
        let blocking = issues.filter(\.isBlocking)
        XCTAssertTrue(blocking.isEmpty,
                      "Manques bloquants inattendus : \(blocking.map(\.code))")
    }

    func testLayoutGapsAreDeclaredRatherThanHidden() async throws {
        // Les 176 positions viennent désormais de la norme de juin 2007 et de
        // l'Annexe 29. Ce qui reste à confirmer, ce sont des CONSTANTES de
        // norme — le code et la version portés par l'en-tête de fichier. Le
        // logiciel doit continuer à le dire : une valeur devinée en silence
        // produirait un fichier plausible et faux.
        let gaps = try await billing.layoutGaps()
        XCTAssertFalse(gaps.isEmpty, "Le plan B2 se prétend complet.")
        // La position du code acte, elle, est confirmée : elle était fausse et
        // ne doit plus figurer parmi les incertitudes.
        XCTAssertFalse(gaps.contains { $0.recordType == "4" && $0.fieldKey == "code_acte" },
                       "Le code acte est confirmé en 74-78 : il ne devrait plus être signalé.")
        XCTAssertTrue(gaps.contains { $0.recordType == "000" && $0.fieldKey == "version_norme" },
                      "La version de norme reste une lecture : elle doit être signalée.")
    }

    func testFullChainFromInvoiceToB2File() async throws {
        // 1. Valider. Idempotent : rejouer ne refige pas.
        let validated = try await billing.validate(invoiceID: Self.integrationInvoiceID)
        XCTAssertTrue(validated, "La facture d’intégration n’a pas été figée.")

        // 2. Mettre en lot.
        let batch = try await billing.createBatch(invoiceIDs: [Self.integrationInvoiceID])
        createdBatchID = batch.id
        XCTAssertTrue(batch.number.hasPrefix("LOT-"))

        // 3. Produire le fichier B2.
        let file = try await billing.buildFile(batchID: batch.id)
        XCTAssertTrue(file.hasValidRecordWidth,
                      "Un enregistrement ne fait pas 128 caractères.")
        XCTAssertTrue(file.isTest, "Le fichier doit être marqué de test.")
        XCTAssertEqual(file.totalCents, 8668)
        XCTAssertTrue(file.filename.hasSuffix(".b2"))

        // Le fichier commence par son en-tête et finit par sa fin de fichier.
        let records = file.content.split(separator: "\n")
        XCTAssertTrue(records.first?.hasPrefix("000") == true)
        XCTAssertTrue(records.last?.hasPrefix("999") == true)

        // 4. Idempotence : un lot n'a qu'un fichier, sinon l'empreinte
        //    conservée cesserait d'être celle transmise.
        let again = try await billing.buildFile(batchID: batch.id)
        XCTAssertEqual(again.id, file.id)
        XCTAssertEqual(again.sha256, file.sha256)

        // 5. Marquer envoyé, puis exploiter le retour.
        let sent = try await billing.markSent(batchID: batch.id)
        XCTAssertEqual(sent.status, "envoye")

        // Le retour s'enregistre par son FICHIER, pas par un numéro : c'est le
        // contenu reçu qui fait preuve au dossier de conformité.
        //
        // Son en-tête recopie celui du fichier transmis — c'est par
        // l'identification de fichier du type 000 qu'un vrai retour se rattache
        // à son lot, et l'import doit emprunter le même chemin.
        let entete = String(records.first ?? "")
        let retour = try await billing.importReturnFile(
            filename: "NOEMIE-531-\(Int(Date().timeIntervalSince1970)).txt",
            content: entete + "\nRSP NOEMIE 531 — intégration",
            kind: nil, reference: ""
        )
        XCTAssertEqual(retour.batchID, batch.id,
                       "Le retour doit se rattacher au lot par l'en-tête du fichier.")
        XCTAssertEqual(retour.reference, "531",
                       "La référence lue dans le nom doit être conservée.")
        XCTAssertFalse(retour.parsed,
                       "Aucun parseur n'existe tant qu'ETS-DT-003 manque : seul le brut est conservé.")

        // Le retour ne touche pas au fichier transmis.
        let stored = try await billing.file(batchID: batch.id)
        XCTAssertEqual(stored?.sha256, file.sha256)
    }
}

/// Stockage de session en mémoire, le temps d'un test.
private final class InMemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws {
        lock.withLock { values[key] = value }
    }

    func retrieve(key: String) throws -> Data? {
        lock.withLock { values[key] }
    }

    func remove(key: String) throws {
        _ = lock.withLock { values.removeValue(forKey: key) }
    }
}

/// Repli qui ne doit jamais être sollicité : s'il l'est, le test ment.
@MainActor
private final class UnusedBusinessRepository: BusinessRepository {
    func dashboard(companyID: UUID) throws -> DashboardSummary {
        XCTFail("Le tableau de bord doit venir du serveur, pas du repli local.")
        return DashboardSummary()
    }

    func rows(for section: AppSection, companyID: UUID, accountID: UUID) throws -> [SectionRow] {
        XCTFail("Les rubriques ne sont pas censées être sollicitées ici.")
        return []
    }
}

/// Le document 606b produit contre la stack réelle.
///
/// C'est la dernière marche du parcours que le CNDA demande : la facture ne
/// devient transmissible qu'une fois le PDF aplati produit, déposé dans un
/// bucket privé et enregistré avec son empreinte.
@MainActor
final class SupabaseB2DocumentIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var auth: SupabaseAuthenticationRepository!
    private var documents: SupabaseB2DocumentRepository!

    /// La facture RÉSERVÉE aux tests d'intégration, jamais la facture de
    /// démonstration.
    ///
    /// Produire un document exige de valider, et valider est IRRÉVERSIBLE par
    /// conception. Consommer `F-…-090` la figeait définitivement et faisait
    /// échouer les tests SQL 10 et 11, qui l'attendent modifiable — pour une
    /// raison sans aucun rapport avec ce qu'ils éprouvent.
    private static let readyInvoiceID = UUID(uuidString: "7a000000-0000-0000-0000-000000000001")!

    override func setUp() async throws {
        try await super.setUp()
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }

        client = SupabaseClient(
            supabaseURL: url, supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())))
        auth = SupabaseAuthenticationRepository(client: client)
        await auth.signOut()
        _ = try await auth.authenticate(identifier: "demo", password: password)

        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent().deletingLastPathComponent()
        let template = try Data(contentsOf: root
            .appendingPathComponent("TSF/Resources/Forms/606b-09-2025-acroform.pdf"))
        documents = SupabaseB2DocumentRepository(
            client: client, renderer: try B2FormRenderer(templateData: template))
    }

    override func tearDown() async throws {
        await auth?.signOut()
        try await super.tearDown()
    }

    func testSnapshotDecodesTheServerContract() async throws {
        let snapshot = try await documents.snapshot(invoiceID: Self.readyInvoiceID)

        XCTAssertEqual(snapshot.formVersion, "606b-09/2025")
        XCTAssertEqual(snapshot.invoice.number, "F-IT-2026-001",
                       "La facture réservée aux tests d’intégration a changé de numéro.")
        XCTAssertEqual(snapshot.transports.count, 2)
        // L'identité imprimée sur le formulaire tient, ligne à ligne et au total.
        XCTAssertTrue(snapshot.totals.isBalanced)
        XCTAssertTrue(snapshot.lines.allSatisfy(\.isBalanced))
        // Deux trajets tiennent sur la page principale : aucune annexe.
        XCTAssertEqual(snapshot.annexSheetCount, 0)
        XCTAssertEqual(snapshot.documentPageCount, 1)
        // La prescription et son prescripteur arrivent sans ressaisie.
        XCTAssertNotNil(snapshot.prescription?.prescriber?.rpps)
    }

    func testTheWholeChainEndsWithAFlatDocumentInPrivateStorage() async throws {
        // La facture doit être figée : le serveur refuse un document sur un
        // brouillon, et c'est ce qui rend l'instantané opposable.
        _ = try? await client.rpc("validate_invoice", params: [
            "p_invoice_id": Self.readyInvoiceID.uuidString.lowercased()
        ]).execute()

        let document = try await documents.produce(invoiceID: Self.readyInvoiceID)

        // « principal » et non « facture » : l'énumération serveur
        // `invoice_document_kind` ne connaît que `principal` et `annexe`.
        XCTAssertEqual(document.kind, SupabaseB2DocumentRepository.principalKind)
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertEqual(document.sha256.count, 64)
        XCTAssertGreaterThan(document.byteSize, 0)
        // Le chemin est préfixé par la société : c'est cette frontière que les
        // policies du bucket font respecter.
        XCTAssertTrue(document.storagePath.hasPrefix("10000000-0000-0000-0000-000000000001/invoices/"),
                      "Chemin inattendu : \(document.storagePath)")
        XCTAssertTrue(document.storagePath.hasSuffix(".pdf"))

        // Le fichier déposé est relisible et porte exactement l'empreinte
        // enregistrée : sans cela, le document conservé ne prouverait pas ce
        // qui a été transmis.
        let stored = try await client.storage
            .from(SupabaseB2DocumentRepository.bucket)
            .download(path: document.storagePath)
        XCTAssertEqual(stored.count, document.byteSize)
        let digest = SHA256.hash(data: stored).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, document.sha256)

        // Le document rendu est aplati : plus aucun champ modifiable.
        let pdf = try XCTUnwrap(PDFDocument(data: stored))
        XCTAssertEqual(pdf.pageCount, 1)
        let widgets = try XCTUnwrap(pdf.page(at: 0)).annotations.filter { $0.fieldName != nil }
        XCTAssertTrue(widgets.isEmpty, "Le document déposé porte encore \(widgets.count) champ(s).")
    }

    func testSignedURLIsShortLivedAndPointsAtTheDocument() async throws {
        _ = try? await client.rpc("validate_invoice", params: [
            "p_invoice_id": Self.readyInvoiceID.uuidString.lowercased()
        ]).execute()
        let document = try await documents.produce(invoiceID: Self.readyInvoiceID)

        // La facture porte le NIR : l'URL doit expirer, et vite.
        let url = try await documents.signedURL(for: document, expiresIn: 120)
        XCTAssertTrue(url.absoluteString.contains(document.storagePath),
                      "L’URL signée ne désigne pas le document.")
        XCTAssertTrue(url.absoluteString.contains("token="),
                      "L’URL n’est pas signée : elle serait publique.")
    }

    func testDocumentsAreListedForTheInvoice() async throws {
        _ = try? await client.rpc("validate_invoice", params: [
            "p_invoice_id": Self.readyInvoiceID.uuidString.lowercased()
        ]).execute()
        _ = try await documents.produce(invoiceID: Self.readyInvoiceID)

        let listed = try await documents.documents(invoiceID: Self.readyInvoiceID)
        XCTAssertFalse(listed.isEmpty)
        XCTAssertTrue(listed.allSatisfy { $0.invoiceID == Self.readyInvoiceID })
    }
}

/// Le parcours de saisie, de bout en bout, jusqu'au texte imprimé.
///
/// C'est le test qui répond au défaut constaté : « à la fin, la facture n'est
/// pas remplie ». Il part des types du parcours, passe par l'adaptateur, écrit
/// sur le serveur, relit l'instantané, rend le PDF et vérifie que les valeurs
/// saisies figurent RÉELLEMENT dans le document.
@MainActor
final class SupabaseB2ChainIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var auth: SupabaseAuthenticationRepository!
    private var drafts: SupabaseB2DraftRepository!
    private var documents: SupabaseB2DocumentRepository!
    private var renderer: B2FormRenderer!

    /// Le bénéficiaire du jeu de démonstration, déjà créé côté serveur : la
    /// rubrique Patients est seule habilitée à créer une identité.
    private static let beneficiaryID = UUID(uuidString: "30000000-0000-0000-0000-000000000002")!

    override func setUp() async throws {
        try await super.setUp()
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }

        client = SupabaseClient(
            supabaseURL: url, supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())))
        auth = SupabaseAuthenticationRepository(client: client)
        await auth.signOut()
        _ = try await auth.authenticate(identifier: "demo", password: password)

        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent().deletingLastPathComponent()
        let template = try Data(contentsOf: root
            .appendingPathComponent("TSF/Resources/Forms/606b-09-2025-acroform.pdf"))
        renderer = try B2FormRenderer(templateData: template)
        drafts = SupabaseB2DraftRepository(client: client)
        documents = SupabaseB2DocumentRepository(client: client, renderer: renderer)
    }

    /// Ce que ce test a créé sur la pile partagée, à rendre après usage.
    private var createdInvoiceID: UUID?

    override func tearDown() async throws {
        // La pile locale est PARTAGÉE avec les tests SQL et le jeu de
        // démonstration. Laisser derrière soi une facture et deux transports
        // ferait dériver les compteurs du tableau de bord et casserait des
        // assertions qui n'ont rien à voir avec ce test.
        if let invoice = createdInvoiceID, let client {
            // Une facture VALIDÉE est immuable et indestructible, par
            // conception. L'annuler la sort des compteurs sans effacer la trace
            // réglementaire — ce que la conformité exige de conserver.
            _ = try? await client.rpc("transition_invoice", params: [
                "p_invoice_id": invoice.uuidString.lowercased(),
                "p_new_status": "annulee"
            ]).execute()
            let links: [TransportLink] = (try? await client
                .from("invoice_transports")
                .select("transport_job_id")
                .eq("invoice_id", value: invoice.uuidString.lowercased())
                .execute()
                .value) ?? []
            let transportIDs = links.map(\.transportJobID)

            _ = try? await client.from("invoices")
                .delete().eq("id", value: invoice.uuidString.lowercased()).execute()
            // L'ORDRE compte. `prescriptions.transport_job_id` porte une clé
            // étrangère composite `on delete set null` qui annulerait aussi
            // `company_id`, colonne NOT NULL : supprimer le transport avant sa
            // prescription échoue. La prescription part donc d'abord.
            for transport in transportIDs {
                _ = try? await client.from("prescriptions")
                    .delete().eq("transport_job_id", value: transport.uuidString.lowercased())
                    .execute()
            }
            for transport in transportIDs {
                _ = try? await client.from("transport_jobs")
                    .delete().eq("id", value: transport.uuidString.lowercased()).execute()
            }
        }
        createdInvoiceID = nil
        await auth?.signOut()
        try await super.tearDown()
    }

    private struct TransportLink: Decodable {
        let transportJobID: UUID
        enum CodingKeys: String, CodingKey { case transportJobID = "transport_job_id" }
    }

    /// Un trajet tel que le parcours le construit.
    private func makeTrip(direction: String, offsetHours: Int, tpmr: Bool,
                          daysAgo: Int = 0) -> PrototypeTransport {
        // Un JOUR ORDINAIRE : la convention taxi majore les dimanches comme
        // les fériés, et le total de référence en dépendrait.
        //
        // `daysAgo` sert aux tests dont la facture ne peut pas être effacée —
        // une facture validée est immuable par conception. Leurs trajets sont
        // datés dans le passé pour ne pas gonfler le compteur « aujourd'hui »
        // du tableau de bord, que d'autres tests mesurent.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        var day = calendar.date(byAdding: .day, value: -daysAgo,
                                to: calendar.startOfDay(for: Date()))!
        while calendar.component(.weekday, from: day) == 1 {
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        let departure = calendar.date(byAdding: .hour, value: offsetHours, to: day)!

        var trip = PrototypeTransport(
            id: UUID(), patientID: Self.beneficiaryID, prescriptionID: UUID(),
            label: direction, direction: direction,
            departureDate: departure,
            arrivalDate: departure.addingTimeInterval(35 * 60),
            driver: "MARTIN Claire", vehicle: "Berline",
            departureTitle: "Domicile", departureAddress: "3 rue des Peupliers",
            departurePostalCity: "75014 Paris",
            arrivalTitle: "Hôpital", arrivalAddress: "Centre hospitalier",
            arrivalPostalCity: "75014 Paris",
            forfait: "FX1", distance: 12.4, passengerCount: 1,
            toll: direction == "Aller" ? 8 : 0, isTPMR: tpmr,
            isSolo: false, refusesShared: false, isSigned: true, amount: 0)
        trip.departureINSEE = "75056"
        trip.arrivalINSEE = "75056"
        trip.arrivalFINESS = "750000123"
        trip.vehicleRegistration = "QQ-111-QQ"
        trip.adsNumber = "7500999"
        trip.kilometerRate = 1.20
        trip.localSupplementCode = direction == "Aller" ? "01" : "Aucun"
        trip.attestationConfirmed = true
        trip.unableToSign = true
        trip.patientAttestationPlace = "Paris"
        return trip
    }

    func testTheEnteredValuesReachThePrintedInvoice() async throws {
        let trips = [makeTrip(direction: "Aller", offsetHours: 9, tpmr: false),
                     makeTrip(direction: "Retour", offsetHours: 14, tpmr: true)]

        var invoice = PrototypeInvoice(
            id: UUID(), number: "F-LOCAL-001", patientID: Self.beneficiaryID,
            prescriptionID: UUID(), transportIDs: trips.map(\.id),
            date: Date(), total: 0, balance: 0, status: "Brouillon",
            rejected: false, pecIntegrated: false)
        invoice.coverageRate = 65
        invoice.forfaitCode = "FX1"
        invoice.advanceMode = .total

        var details = PrototypeB2PatientDetails()
        details.beneficiaryNIR = "299999900000071"
        details.paymentCenterName = "CPAM de Paris"

        let prescription = PrototypePrescription(
            id: UUID(), patientID: Self.beneficiaryID, label: "P-CHAIN-001",
            date: Date(), prescriber: "Dr NGUYEN", doctor: "Dr NGUYEN",
            fund: "CPAM 75", plannedTransports: 2, completedTransports: 2,
            validityEnd: nil, mutual: "Mutuelle fictive", mutualMemberNumber: "M-1",
            insuranceNature: "Maladie", proofNature: "Carte Vitale",
            exemptionCode: "4", fundShare: 65, mutualShare: 35, oldConvention: false)

        // 1. Le parcours devient un payload — fonction pure, sans réseau.
        let payload = PrototypeB2DraftAdapter.payload(
            invoiceID: nil, beneficiaryID: Self.beneficiaryID,
            invoice: invoice, details: details, prescription: prescription,
            transports: trips, company: PrototypeB2CompanyProfile())

        // 2. Le serveur matérialise la facture et la chiffre.
        let server = try await drafts.materialise(payload)
        createdInvoiceID = server.id
        XCTAssertTrue(server.number.hasPrefix("F-"), "Numéro serveur inattendu : \(server.number)")
        XCTAssertEqual(server.tripCount, 2)
        XCTAssertGreaterThan(server.amountCents, 0,
                             "Le barème n’a produit aucun montant.")

        // 3. L'instantané porte ce qui a été saisi.
        let snapshot = try await documents.snapshot(invoiceID: server.id)
        XCTAssertEqual(snapshot.transports.count, 2)
        XCTAssertTrue(snapshot.totals.isBalanced)
        XCTAssertTrue(snapshot.lines.allSatisfy(\.isBalanced))
        XCTAssertEqual(snapshot.prescription?.prescriber?.rpps, "10009999999")

        // 4. Le document rendu porte RÉELLEMENT ces valeurs.
        let output = try renderer.render(snapshot)
        let printed = try XCTUnwrap(PDFDocument(data: output.pdf))
            .string ?? ""

        XCTAssertTrue(printed.contains(server.number),
                      "Le numéro de facture ne figure pas sur le document.")
        XCTAssertTrue(printed.contains("DUPONT"),
                      "Le nom du bénéficiaire ne figure pas sur le document.")
        XCTAssertTrue(printed.contains("MARTIN"),
                      "Le conducteur saisi ne figure pas sur le document.")
        XCTAssertTrue(printed.contains("QQ-111-QQ"),
                      "L’immatriculation saisie ne figure pas sur le document.")
        // Le total imprimé est celui du serveur, au centime.
        let total = B2Format.euros(snapshot.totals.baseCents)
            .replacingOccurrences(of: " €", with: "")
        XCTAssertTrue(printed.contains(total),
                      "Le total \(total) ne figure pas sur le document.")

        // 5. Rejouer le parcours ne crée pas une seconde facture.
        var replayed = payload
        replayed.invoiceID = server.id
        let again = try await drafts.materialise(replayed)
        XCTAssertEqual(again.id, server.id)
        XCTAssertEqual(again.tripCount, 2, "Les trajets ont été rattachés deux fois.")
    }

    func testSignaturesMakeTheInvoiceValidableAndProduceTheFrozenDocument() async throws {
        // Quarante jours en arrière : cette facture sera VALIDÉE, donc
        // immuable et indestructible. Ses trajets ne doivent pas peser sur les
        // compteurs du jour, et le lot reste dans la fenêtre de 90 jours que
        // le serveur Frontal impose.
        let trips = [makeTrip(direction: "Aller", offsetHours: 9, tpmr: false, daysAgo: 40),
                     makeTrip(direction: "Retour", offsetHours: 14, tpmr: true, daysAgo: 40)]

        var invoice = PrototypeInvoice(
            id: UUID(), number: "F-LOCAL-002", patientID: Self.beneficiaryID,
            prescriptionID: UUID(), transportIDs: trips.map(\.id),
            date: Date(), total: 0, balance: 0, status: "Brouillon",
            rejected: false, pecIntegrated: false)
        invoice.coverageRate = 65
        invoice.forfaitCode = "FX1"

        var details = PrototypeB2PatientDetails()
        details.beneficiaryNIR = "299999900000071"

        let prescription = PrototypePrescription(
            id: UUID(), patientID: Self.beneficiaryID, label: "P-CHAIN-002",
            date: Date(), prescriber: "Dr NGUYEN", doctor: "Dr NGUYEN",
            fund: "CPAM 75", plannedTransports: 2, completedTransports: 2,
            validityEnd: nil, mutual: "", mutualMemberNumber: "",
            insuranceNature: "Maladie", proofNature: "Carte Vitale",
            exemptionCode: "4", fundShare: 65, mutualShare: 35, oldConvention: false)

        let server = try await drafts.materialise(PrototypeB2DraftAdapter.payload(
            invoiceID: nil, beneficiaryID: Self.beneficiaryID,
            invoice: invoice, details: details, prescription: prescription,
            transports: trips, company: PrototypeB2CompanyProfile()))
        createdInvoiceID = server.id

        // Avant signature, il reste EXACTEMENT deux manques, tous deux des
        // signatures : le reste de la facture est complet dès la saisie.
        let signatures = SupabaseSignatureAssetRepository(client: client)
        let billing = SupabaseBillingRepository(client: client)
        let before = try await billing.issues(invoiceID: server.id)
            .filter(\.isBlocking).map(\.code).sorted()
        XCTAssertEqual(before, ["invoice.carrier_signature_missing",
                                "invoice.insured_signature_missing"],
                       "Manques inattendus avant signature : \(before)")

        // Le patient n'a pas pu signer : l'attestation l'enregistre, ce que le
        // formulaire admet explicitement.
        let transportIDs: [TransportLink] = try await client
            .from("invoice_transports")
            .select("transport_job_id")
            .eq("invoice_id", value: server.id.uuidString.lowercased())
            .execute().value
        for link in transportIDs {
            try await signatures.attest(
                transportID: link.transportJobID, place: "Paris", on: Date(),
                assetID: nil, signatureImpossible: true, sharedTransportRefused: false)
        }

        // La signature du transporteur, elle, est un TRACÉ manuel : elle n'a
        // pas d'équivalent « impossible de signer ».
        let asset = try await signatures.register(
            kind: .carrierSignature,
            strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 30), CGPoint(x: 90, y: 5)]])
        XCTAssertEqual(asset.kind, SignatureAssetKind.carrierSignature.rawValue)
        XCTAssertTrue(asset.storagePath.contains("/signatures/"),
                      "Chemin inattendu : \(asset.storagePath)")
        // Le nom du fichier EST l'empreinte de son contenu.
        XCTAssertTrue(asset.storagePath.contains(asset.sha256))

        try await signatures.signAsCarrier(
            invoiceID: server.id, assetID: asset.id, place: "Paris")

        // L'assuré : impossibilité de signer, portée par la facture.
        _ = try await client.from("invoices")
            .update(["signature_impossible": true])
            .eq("id", value: server.id.uuidString.lowercased())
            .execute()

        let after = try await billing.issues(invoiceID: server.id).filter(\.isBlocking)
        XCTAssertTrue(after.isEmpty, "Manques restants : \(after.map(\.code))")

        // La facture se fige, puis le document opposable est produit.
        // L'appel est sorti de l'assertion : XCTAssert prend une autoclosure
        // qui ne supporte pas `await`.
        let validated = try await billing.validate(invoiceID: server.id)
        XCTAssertTrue(validated, "La facture n’a pas été figée.")
        let document = try await documents.produce(invoiceID: server.id)
        XCTAssertEqual(document.kind, SupabaseB2DocumentRepository.principalKind)
        XCTAssertGreaterThan(document.byteSize, 0)

        // Une facture figée refuse d'être réécrite par le brouillon.
        var reworked = PrototypeB2DraftAdapter.payload(
            invoiceID: server.id, beneficiaryID: Self.beneficiaryID,
            invoice: invoice, details: details, prescription: prescription,
            transports: trips, company: PrototypeB2CompanyProfile())
        reworked.invoiceID = server.id
        do {
            _ = try await drafts.materialise(reworked)
            XCTFail("Une facture validée a pu être réécrite.")
        } catch {
            XCTAssertEqual(error as? B2DraftError, .invoiceFrozen)
        }
    }
}

/// Les référentiels de caisses et de mutuelles contre la pile réelle.
///
/// Ce que les tests hors ligne ne peuvent pas prouver et qui se joue ici : que
/// la RLS cadre bien l'écriture sur la société de la session, que les contrôles
/// de forme des codes d'acheminement remontent en messages corrigeables, et que
/// le jeu de démonstration est acheminé par le référentiel.
@MainActor
final class SupabaseReferenceIntegrationTests: XCTestCase {
    private var client: SupabaseClient!
    private var auth: SupabaseAuthenticationRepository!
    private var references: SupabaseReferenceRepository!
    private var created: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["SUPABASE_URL"],
              let url = URL(string: rawURL),
              let anonKey = environment["SUPABASE_ANON_KEY"],
              let password = environment["TSF_DEMO_PASSWORD"],
              !anonKey.isEmpty, !password.isEmpty else {
            throw XCTSkip("Stack Supabase non configurée : test d’intégration ignoré.")
        }
        client = SupabaseClient(
            supabaseURL: url, supabaseKey: anonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: InMemoryAuthStorage())))
        auth = SupabaseAuthenticationRepository(client: client)
        await auth.signOut()
        _ = try await auth.authenticate(identifier: "demo", password: password)
        references = SupabaseReferenceRepository(client: client)
    }

    override func tearDown() async throws {
        // La pile est partagée : une caisse laissée derrière ferait échouer le
        // test SQL qui compte le référentiel du jeu de démonstration.
        for id in created { try? await references?.deleteHealthFund(id: id) }
        created = []
        await auth?.signOut()
        try await super.tearDown()
    }

    func testTheDemoInvoiceIsRoutedByTheReferential() async throws {
        let funds = try await references.healthFunds()
        let fund = try XCTUnwrap(funds.first { $0.name == "CPAM de Paris" },
                                 "La caisse du jeu de démonstration est absente.")
        // Les codes du mémento CNDA, portés par un référentiel partageable
        // plutôt que recopiés sur chaque fiche patient.
        XCTAssertEqual(fund.grandRegime, "01")
        XCTAssertEqual(fund.caisse, "348")
        XCTAssertEqual(fund.centre, "9881")
        XCTAssertTrue(fund.canRoute)
        XCTAssertEqual(fund.routingLabel, "01-348-9881")

        let mutuals = try await references.mutuals()
        let mutual = try XCTUnwrap(mutuals.first)
        // Les deux zones du type 2 qui restaient blanches.
        XCTAssertEqual(mutual.contractType, "07")
        XCTAssertEqual(mutual.ocNumber, "OC0000001")
    }

    func testAFundIsCreatedOnTheSessionCompanyAndReadBack() async throws {
        let draft = HealthFundDTO(
            id: UUID(), name: "CPAM fictive d’essai",
            grandRegime: "01", caisse: "999", centre: "0001",
            department: "99", supportsTeletransmission: false, isActive: true)
        let saved = try await references.save(draft)
        created.append(saved.id)

        XCTAssertEqual(saved.name, "CPAM fictive d’essai")
        XCTAssertEqual(saved.caisse, "999")
        // Une caisse hors télétransmission doit rester identifiable : préparer
        // un lot pour elle n'aurait nulle part où aller.
        XCTAssertFalse(saved.supportsTeletransmission)

        let listed = try await references.healthFunds()
        XCTAssertTrue(listed.contains { $0.id == saved.id })
    }

    func testMalformedRoutingCodesAreRefusedWithACorrectableMessage() async throws {
        // Un code de longueur fausse ne se verrait sinon qu'au rejet du fichier
        // entier par le serveur Frontal, sans message exploitable.
        let bad = HealthFundDTO(
            id: UUID(), name: "Caisse mal codée",
            grandRegime: "1", caisse: "348", centre: "9881",
            department: "75", supportsTeletransmission: true, isActive: true)
        await XCTAssertThrowsErrorAsync(try await self.references.save(bad)) { error in
            XCTAssertEqual(error as? ReferenceError, .invalidRoutingCode)
        }
    }

    func testABlankNameIsRefused() async throws {
        let bad = HealthFundDTO(
            id: UUID(), name: "   ", grandRegime: "", caisse: "", centre: "",
            department: "", supportsTeletransmission: true, isActive: true)
        await XCTAssertThrowsErrorAsync(try await self.references.save(bad)) { error in
            XCTAssertEqual(error as? ReferenceError, .nameRequired)
        }
    }

    func testTheSameOrganisationCannotBeRegisteredTwice() async throws {
        // C'est cette unicité qui rendra le regroupement des lots par caisse
        // sans ambiguïté.
        let duplicate = HealthFundDTO(
            id: UUID(), name: "Doublon de la CPAM de Paris",
            grandRegime: "01", caisse: "348", centre: "9881",
            department: "75", supportsTeletransmission: true, isActive: true)
        await XCTAssertThrowsErrorAsync(try await self.references.save(duplicate)) { error in
            XCTAssertEqual(error as? ReferenceError, .duplicateFund)
        }
    }

    func testAFundUsedByAPrescriptionCannotBeDeleted() async throws {
        let funds = try await references.healthFunds()
        let inUse = try XCTUnwrap(funds.first { $0.name == "CPAM de Paris" })
        // La clé étrangère est en RESTRICT : une facture validée doit rester
        // explicable, et son acheminement avec elle.
        await XCTAssertThrowsErrorAsync(try await self.references.deleteHealthFund(id: inUse.id)) { error in
            XCTAssertEqual(error as? ReferenceError, .stillReferenced)
        }
    }
}
