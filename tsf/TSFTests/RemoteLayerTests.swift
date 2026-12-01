import XCTest
@testable import TSF

/// Tests de la couche distante exécutables hors ligne.
///
/// Ils couvrent ce qui se casse silencieusement : la traduction des erreurs
/// serveur, le décodage des réponses, et l'absence de secret dans les objets
/// transmis. Le comportement réseau lui-même se vérifie contre la stack
/// Supabase locale, pas ici.
@MainActor
final class RemoteLayerTests: XCTestCase {

    // MARK: - Traduction des erreurs

    func testServerHintsMapToTheRightFieldAndError() {
        let cases: [(hint: String, error: AuthenticationError, field: FieldKey?)] = [
            ("duplicate_siret",     .duplicateSiret,      .siret),
            ("invalid_siret",       .serverRejectedValue, .siret),
            ("invalid_postal_code", .serverRejectedValue, .postalCode),
            ("missing_activities",  .serverRejectedValue, .activities),
            ("validation_error",    .serverRejectedValue, .companyName),
            ("not_authenticated",   .invalidCredentials,  nil)
        ]

        for expectation in cases {
            let failure = RemoteErrorMapper.failure(hint: expectation.hint)
            XCTAssertEqual(failure.error, expectation.error,
                           "Le hint « \(expectation.hint) » est mal traduit.")
            XCTAssertEqual(failure.field, expectation.field,
                           "Le hint « \(expectation.hint) » désigne le mauvais champ.")
        }
    }

    func testDuplicateEmailIsRecognisedFromGoTrue() {
        for message in ["User already registered", "email_exists", "user_already_exists"] {
            let failure = RemoteErrorMapper.failure(code: nil, message: message)
            XCTAssertEqual(failure.error, .duplicateEmail, "« \(message) » doit signaler un doublon.")
            XCTAssertEqual(failure.field, .email)
        }
    }

    func testInvalidCredentialsAreRecognisedFromGoTrue() {
        let failure = RemoteErrorMapper.failure(code: "invalid_credentials",
                                                message: "Invalid login credentials")
        XCTAssertEqual(failure.error, .invalidCredentials)
        XCTAssertNil(failure.field)
    }

    /// Un compte dont l'e-mail n'est pas confirmé ne doit pas passer pour un
    /// mot de passe refusé : c'est ce qui permet de reprendre l'inscription.
    func testUnconfirmedEmailIsRecognisedFromGoTrue() {
        let failure = RemoteErrorMapper.failure(code: "email_not_confirmed",
                                                message: "Email not confirmed")
        XCTAssertEqual(failure.error, .emailConfirmationRequired)
        XCTAssertNil(failure.field)
    }

    /// Une adresse mal formée et un mot de passe sous la politique du projet
    /// sont des refus de saisie : ils désignent leur champ, au lieu de passer
    /// pour une panne de la base locale.
    func testRejectedFieldsAreRecognisedFromGoTrue() {
        let adresse = RemoteErrorMapper.failure(code: "validation_failed",
                                                message: "Unable to validate email address: invalid format")
        XCTAssertEqual(adresse.error, .serverRejectedValue)
        XCTAssertEqual(adresse.field, .email)

        let motDePasse = RemoteErrorMapper.failure(code: "weak_password",
                                                   message: "Password should be at least 8 characters")
        XCTAssertEqual(motDePasse.error, .serverRejectedValue)
        XCTAssertEqual(motDePasse.field, .password)
    }

    /// Un 429 de GoTrue ne doit pas s'afficher comme une panne de stockage
    /// local : le formulaire est juste, il faut seulement attendre.
    func testRateLimitIsRecognisedFromGoTrue() {
        for (code, message) in [("over_email_send_rate_limit", "email rate limit exceeded"),
                                ("over_request_rate_limit", "Request rate limit reached")] {
            let failure = RemoteErrorMapper.failure(code: code, message: message)
            XCTAssertEqual(failure.error, .tooManyAttempts, "« \(code) » doit signaler un refus temporaire.")
            XCTAssertNil(failure.field)
        }
    }

    /// Une erreur non identifiée ne doit jamais se déguiser en erreur métier :
    /// annoncer un doublon de SIRET pour une panne serveur ferait corriger un
    /// formulaire correct.
    func testUnknownErrorsFallBackToAGenericFailure() {
        let failure = RemoteErrorMapper.failure(hint: "quelque_chose_dinconnu",
                                                message: "boom")
        XCTAssertEqual(failure.error, .storageFailure)
        XCTAssertNil(failure.field)
    }

    func testOfflineErrorsAreDetectedAsSuch() {
        XCTAssertTrue(RemoteErrorMapper.isOffline(URLError(.notConnectedToInternet)))
        XCTAssertTrue(RemoteErrorMapper.isOffline(URLError(.timedOut)))
        XCTAssertFalse(RemoteErrorMapper.isOffline(URLError(.badURL)))
        XCTAssertFalse(RemoteErrorMapper.isOffline(AuthenticationError.duplicateSiret))
    }

    // MARK: - Décodage des réponses

    func testDashboardSummaryDecodesFromServerPayload() throws {
        // Charge utile réelle de la RPC dashboard_summary().
        let json = Data("""
        [{"transports_today":8,"upcoming":3,"to_invoice":5,"rejected_invoices":1}]
        """.utf8)

        let rows = try JSONDecoder().decode([DashboardSummaryDTO].self, from: json)
        let summary = try XCTUnwrap(rows.first).summary

        XCTAssertEqual(summary, DashboardSummary(transportsToday: 8, upcoming: 3,
                                                 toInvoice: 5, rejectedInvoices: 1))
    }

    func testProfileDecodesFromServerPayload() throws {
        let json = Data("""
        [{"id":"20000000-0000-0000-0000-000000000001",
          "company_id":"10000000-0000-0000-0000-000000000001",
          "username":"demo","first_name":"Camille","last_name":"Martin",
          "phone":"06 12 34 56 78","role":"admin",
          "created_at":"2026-08-28T12:00:00Z","updated_at":"2026-08-28T12:00:00Z"}]
        """.utf8)

        let profile = try XCTUnwrap(JSONDecoder().decode([ProfileDTO].self, from: json).first)

        XCTAssertEqual(profile.username, "demo")
        XCTAssertEqual(profile.firstName, "Camille")
        XCTAssertEqual(profile.role, "admin")
        XCTAssertEqual(profile.companyID, UUID(uuidString: "10000000-0000-0000-0000-000000000001"))
    }

    // MARK: - Paramètres d'inscription

    func testRegistrationParametersNeverCarryPasswordOrCompany() throws {
        var draft = RegistrationDraft()
        draft.firstName = "Nora"
        draft.lastName = "Petit"
        draft.email = "nouveau@tsf.fr"
        draft.phone = "06 44 55 66 77"
        draft.password = "Nouveau2026!"
        draft.passwordConfirmation = "Nouveau2026!"
        draft.companyName = "Taxi Santé Nora"
        draft.siret = "987 654 321 00019"
        draft.postalCode = "75 013"
        draft.address = "8 avenue de France"
        draft.city = "Paris"
        draft.activities = [.taxi, .vsl]

        let encoded = String(
            decoding: try JSONEncoder().encode(CompleteRegistrationParams(draft: draft)),
            as: UTF8.self
        )

        // Le mot de passe est l'affaire de GoTrue, jamais celle de cette RPC.
        XCTAssertFalse(encoded.contains("Nouveau2026!"))
        // Et le client ne désigne jamais de société : le serveur la crée.
        XCTAssertFalse(encoded.contains("company_id"))
    }

    func testRegistrationParametersNormaliseWhatTheServerExpects() {
        var draft = RegistrationDraft()
        draft.siret = "987 654 321 00019"
        draft.postalCode = "75 013"
        draft.companyName = "  Taxi Santé Nora  "
        draft.activities = [.vsl, .taxi]

        let params = CompleteRegistrationParams(draft: draft)

        XCTAssertEqual(params.siret, "98765432100019", "Le SIRET doit perdre ses séparateurs.")
        XCTAssertEqual(params.postalCode, "75013")
        XCTAssertEqual(params.companyName, "Taxi Santé Nora")
        // Les enums serveur sont en minuscules ASCII, pas des libellés d'écran.
        XCTAssertEqual(params.activities, ["taxi", "vsl"])
    }

    // MARK: - Configuration

    func testConfigurationReadsValuesFromTheBundle() throws {
        let bundle = StubBundle(values: [
            "SUPABASE_URL": "http://127.0.0.1:54321",
            "SUPABASE_ANON_KEY": "clé-publique-de-test",
            "TSF_USE_SUPABASE": "YES"
        ])

        let configuration = try SupabaseConfiguration.fromBundle(bundle)

        XCTAssertEqual(configuration.url.absoluteString, "http://127.0.0.1:54321")
        XCTAssertEqual(configuration.anonKey, "clé-publique-de-test")
        XCTAssertTrue(SupabaseConfiguration.isRemoteEnabled(in: bundle))
    }

    /// Une variable xcconfig non renseignée se substitue en chaîne vide plutôt
    /// que de disparaître : sans ce traitement, on partirait joindre le serveur
    /// avec une clé vide et une erreur incompréhensible.
    func testEmptyConfigurationValuesAreTreatedAsMissing() {
        let bundle = StubBundle(values: [
            "SUPABASE_URL": "http://127.0.0.1:54321",
            "SUPABASE_ANON_KEY": "   "
        ])

        XCTAssertThrowsError(try SupabaseConfiguration.fromBundle(bundle)) { error in
            XCTAssertEqual(error as? SupabaseConfiguration.LoadError,
                           .missingValue("SUPABASE_ANON_KEY"))
        }
    }

    /// Le piège du « // » en xcconfig : une URL tronquée à « https: » doit être
    /// rejetée avec un message qui explique la cause.
    func testTruncatedURLIsRejected() {
        let bundle = StubBundle(values: [
            "SUPABASE_URL": "https:",
            "SUPABASE_ANON_KEY": "clé"
        ])

        XCTAssertThrowsError(try SupabaseConfiguration.fromBundle(bundle)) { error in
            XCTAssertEqual(error as? SupabaseConfiguration.LoadError, .invalidURL("https:"))
        }
    }

    func testRemoteModeIsOffUnlessExplicitlyEnabled() {
        XCTAssertFalse(SupabaseConfiguration.isRemoteEnabled(in: StubBundle(values: [:])))
        XCTAssertFalse(SupabaseConfiguration.isRemoteEnabled(
            in: StubBundle(values: ["TSF_USE_SUPABASE": "NO"])))
        XCTAssertTrue(SupabaseConfiguration.isRemoteEnabled(
            in: StubBundle(values: ["TSF_USE_SUPABASE": "yes"])))
    }

    /// Une configuration illisible ne doit pas empêcher l'application de
    /// démarrer : elle bascule en local et signale le problème.
    func testUnusableConfigurationFallsBackToLocalMode() throws {
        let container = try DatabaseFactory.make(inMemory: true)
        let bundle = StubBundle(values: ["TSF_USE_SUPABASE": "YES"])

        let resolved = AppDependencies.resolved(
            modelContainer: container,
            credentialStore: MemoryCredentialStore(),
            bundle: bundle
        )

        XCTAssertTrue(resolved.dependencies.authentication is SwiftDataAuthenticationRepository)
        XCTAssertNotNil(resolved.warning, "L’utilisateur doit être averti de la configuration manquante.")
    }

    func testLocalModeIsSelectedWhenRemoteIsDisabled() throws {
        let container = try DatabaseFactory.make(inMemory: true)

        let resolved = AppDependencies.resolved(
            modelContainer: container,
            credentialStore: MemoryCredentialStore(),
            bundle: StubBundle(values: ["TSF_USE_SUPABASE": "NO"])
        )

        XCTAssertTrue(resolved.dependencies.business is SwiftDataBusinessRepository)
        XCTAssertNil(resolved.warning)
    }
}

/// Bundle de test : `Info.plist` n'est pas modifiable à l'exécution.
private final class StubBundle: Bundle, @unchecked Sendable {
    private let values: [String: String]

    init(values: [String: String]) {
        self.values = values
        super.init()
    }

    override func object(forInfoDictionaryKey key: String) -> Any? {
        values[key]
    }
}
