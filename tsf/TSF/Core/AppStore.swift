import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class AppStore {
    var isShowingSplash = true
    var route: AppRoute = .welcome { didSet { persistSession() } }
    var registrationStep: RegistrationStep = .personal { didSet { persistSession() } }
    var registrationDraft = RegistrationDraft() { didSet { persistRegistrationDraft() } }
    var loginDraft = LoginDraft() { didSet { persistLoginDraft() } }
    var forgotEmail = "" { didSet { persistSession() } }
    var activeAccountID: UUID? { didSet { persistSession() } }
    var currentAccount: AccountSnapshot?
    var dashboardSummary = DashboardSummary()
    var sectionRows: [SectionRow] = []
    var loginAction: AsyncActionState = .idle
    var registrationAction: AsyncActionState = .idle
    var forgotAction: AsyncActionState = .idle
    var databaseResetAction: AsyncActionState = .idle
    var passwordResetStep: PasswordResetStep = .request
    var passwordResetDraft = PasswordResetDraft()
    var isMenuOpen = false
    var selectedSection: AppSection? {
        didSet {
            persistSession()
            // Le chargement des lignes peut désormais passer par le réseau : il
            // ne peut plus être fait dans un didSet, qui est synchrone.
            Task { await refreshSectionRows() }
        }
    }
    var selectedSubsection: AppSubsection? { didSet { persistSession() } }
    var selectedDestination: AppDestination {
        if let selectedSubsection { return .subsection(selectedSubsection) }
        if let selectedSection { return .section(selectedSection) }
        return .dashboard
    }
    var restoredSensitiveFields = false
    var databaseErrorMessage: String?

    /// Exposé, contrairement aux autres dépôts : c'est `PrototypeWorkflowStore`
    /// qui pilote la rubrique Patients, et il doit recevoir le dépôt sans que
    /// la vue ait à connaître Supabase.
    let patients: PatientRepository
    /// Exposé pour la même raison que `patients` : la rubrique
    /// Télétransmission est pilotée par une vue, qui ne doit voir qu'un
    /// protocole.
    let billing: BillingRepository
    let documents: B2DocumentRepository
    let drafts: B2DraftRepository
    let signatures: SignatureAssetRepository
    let references: ReferenceRepository

    private let defaults: UserDefaults
    private let authentication: AuthenticationRepository
    private let business: BusinessRepository
    private let seedService: DemoSeedService
    private var resetAccountID: UUID?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let sessionKey = "tsf.prototype.session"
    private let registrationKey = "tsf.prototype.registration"
    private let loginKey = "tsf.prototype.login"

    /// Construction explicite des dépendances : c'est par ici que passe la
    /// bascule local / distant.
    init(defaults: UserDefaults = .standard, dependencies: AppDependencies) {
        self.defaults = defaults
        self.authentication = dependencies.authentication
        self.business = dependencies.business
        self.seedService = dependencies.seed
        self.patients = dependencies.patients
        self.billing = dependencies.billing
        self.documents = dependencies.documents
        self.drafts = dependencies.drafts
        self.signatures = dependencies.signatures
        self.references = dependencies.references

        do {
            try seedService.seedIfNeeded()
        } catch {
            databaseErrorMessage = "La base locale n’a pas pu être préparée."
        }
        restoreProgress()
        discardInconsistentSession()
    }

    /// Construction locale, conservée telle quelle.
    ///
    /// C'est la porte d'entrée des tests et du mode hors ligne ; la changer
    /// obligerait à réécrire des tests que la passation demande de préserver.
    convenience init(defaults: UserDefaults = .standard,
                     modelContainer: ModelContainer,
                     credentialStore: CredentialStore = KeychainCredentialStore()) {
        self.init(
            defaults: defaults,
            dependencies: .local(modelContainer: modelContainer, credentialStore: credentialStore)
        )
    }

    /// Reprise de session au lancement, déclenchée par la vue racine.
    ///
    /// Séparée de `init` parce qu'interroger Supabase est asynchrone. `init`
    /// se limite donc à ce qui est décidable immédiatement, et cette méthode
    /// termine le travail.
    func start() async {
        if let account = await authentication.restoreSession() {
            activeAccountID = account.id
            currentAccount = account
            await refreshAuthenticatedData()
            route = .authenticated
            return
        }
        guard route == .authenticated, let id = activeAccountID else { return }
        guard let account = await authentication.account(for: id) else {
            activeAccountID = nil
            currentAccount = nil
            route = .login
            return
        }
        currentAccount = account
        await refreshAuthenticatedData()
    }

    func finishSplash() {
        if route == .splash { route = .welcome }
        isShowingSplash = false
    }

    func startRegistration() {
        route = .registration
        registrationAction = .idle
    }

    func completeRegistration() async -> FieldKey? {
        guard !registrationAction.isLoading else { return nil }
        registrationAction = .loading
        try? await Task.sleep(for: .milliseconds(550))
        do {
            _ = try await authentication.register(registrationDraft)
            let email = registrationDraft.email.trimmed.lowercased()
            loginDraft = LoginDraft(identifier: email)
            registrationDraft = RegistrationDraft()
            registrationStep = .personal
            defaults.removeObject(forKey: registrationKey)
            registrationAction = .success("Votre compte local est prêt. Connectez-vous pour continuer.")
            route = .login
            return nil
        } catch let failure as RemoteFailure {
            // Le serveur a désigné le champ fautif : on y ramène l'utilisateur.
            registrationAction = .failure(failure.error.localizedDescription)
            if let field = failure.field {
                registrationStep = stepContaining(field) ?? registrationStep
                return field
            }
            return nil
        } catch AuthenticationError.duplicateEmail {
            registrationAction = .failure(AuthenticationError.duplicateEmail.localizedDescription)
            registrationStep = .personal
            return .email
        } catch AuthenticationError.duplicateSiret {
            registrationAction = .failure(AuthenticationError.duplicateSiret.localizedDescription)
            registrationStep = .company
            return .siret
        } catch let error as AuthenticationError {
            registrationAction = .failure(error.localizedDescription)
            return .companyName
        } catch {
            registrationAction = .failure(AuthenticationError.storageFailure.localizedDescription)
            return .companyName
        }
    }

    func abandonRegistration() {
        registrationDraft = RegistrationDraft()
        registrationStep = .personal
        registrationAction = .idle
        defaults.removeObject(forKey: registrationKey)
        route = .welcome
    }

    func authenticate() async -> Bool {
        guard !loginAction.isLoading else { return false }
        loginAction = .loading
        try? await Task.sleep(for: .milliseconds(650))
        do {
            let account = try await authentication.authenticate(identifier: loginDraft.identifier, password: loginDraft.password)
            activeAccountID = account.id
            currentAccount = account
            loginDraft.password = ""
            loginAction = .success("Connexion réussie.")
            selectedSubsection = nil
            selectedSection = nil
            await refreshAuthenticatedData()
            route = .authenticated
            return true
        } catch {
            loginAction = .failure(Self.loginFailureMessage(for: error))
            return false
        }
    }

    func requestPasswordReset() async -> Bool {
        guard !forgotAction.isLoading else { return false }
        forgotAction = .loading
        try? await Task.sleep(for: .milliseconds(550))
        let message = "Si un compte est associé à cette adresse, vous recevrez les instructions nécessaires."
        do {
            switch try await authentication.requestPasswordReset(email: forgotEmail) {
            case let .canResetImmediately(accountID):
                resetAccountID = accountID
                passwordResetStep = .createNew
                forgotAction = .success(message)
                return true
            case .instructionsSent:
                // Supabase n'indique jamais si l'adresse existe, et n'autorise
                // aucun changement de mot de passe sans jeton de récupération.
                resetAccountID = nil
                passwordResetStep = .linkSent
                forgotAction = .success(message)
                return true
            case .unknownAccount:
                resetAccountID = nil
                passwordResetStep = .unknownAccount
                forgotAction = .success(message)
                return false
            }
        } catch {
            resetAccountID = nil
            forgotAction = .failure(AuthenticationError.networkUnavailable.localizedDescription)
            return false
        }
    }

    func completePasswordReset() async -> Bool {
        guard let accountID = resetAccountID, !forgotAction.isLoading else { return false }
        forgotAction = .loading
        try? await Task.sleep(for: .milliseconds(500))
        do {
            try await authentication.resetPassword(accountID: accountID, newPassword: passwordResetDraft.password)
            loginDraft = LoginDraft(identifier: forgotEmail.trimmed.lowercased())
            passwordResetDraft = PasswordResetDraft()
            passwordResetStep = .request
            resetAccountID = nil
            forgotAction = .idle
            registrationAction = .success("Mot de passe modifié. Vous pouvez maintenant vous connecter.")
            route = .login
            return true
        } catch {
            forgotAction = .failure(AuthenticationError.storageFailure.localizedDescription)
            return false
        }
    }

    func openForgotPassword() {
        forgotEmail = loginDraft.identifier.contains("@") ? loginDraft.identifier : ""
        forgotAction = .idle
        passwordResetStep = .request
        passwordResetDraft = PasswordResetDraft()
        resetAccountID = nil
        route = .forgotPassword
    }

    func returnToLogin() {
        if !forgotEmail.trimmed.isEmpty { loginDraft.identifier = forgotEmail.trimmed.lowercased() }
        passwordResetStep = .request
        passwordResetDraft = PasswordResetDraft()
        resetAccountID = nil
        route = .login
    }

    func restartPasswordReset() {
        forgotAction = .idle
        passwordResetStep = .request
        passwordResetDraft = PasswordResetDraft()
        resetAccountID = nil
    }

    func showDashboard() {
        selectedSubsection = nil
        selectedSection = nil
        isMenuOpen = false
        Task { await refreshAuthenticatedData() }
    }

    func select(_ section: AppSection) {
        selectedSubsection = nil
        selectedSection = section
        isMenuOpen = false
    }

    func select(_ subsection: AppSubsection) {
        selectedSection = subsection.parent
        selectedSubsection = subsection
        isMenuOpen = false
    }

    func toggleMenu() { isMenuOpen.toggle() }

    func logout() {
        // La session distante est fermée en arrière-plan : l'écran ne doit pas
        // attendre le réseau pour se vider. `signOut` ne supprime jamais de
        // données métier côté serveur.
        let repository = authentication
        Task { await repository.signOut() }

        activeAccountID = nil
        currentAccount = nil
        loginDraft.password = ""
        loginAction = .idle
        selectedSubsection = nil
        selectedSection = nil
        sectionRows = []
        dashboardSummary = DashboardSummary()
        isMenuOpen = false
        route = .login
    }

    func resetDemoDatabase() async -> Bool {
        guard !databaseResetAction.isLoading else { return false }
        databaseResetAction = .loading
        try? await Task.sleep(for: .milliseconds(450))
        do {
            try seedService.resetAndSeed()
            activeAccountID = nil
            currentAccount = nil
            selectedSubsection = nil
            selectedSection = nil
            sectionRows = []
            dashboardSummary = DashboardSummary()
            loginDraft = LoginDraft(identifier: SwiftDataDemoSeedService.demoEmail)
            databaseResetAction = .success("Les données de démonstration ont été recréées.")
            route = .login
            return true
        } catch {
            databaseResetAction = .failure("Impossible de réinitialiser les données locales.")
            return false
        }
    }

    func persistProgress() {
        persistSession()
        persistRegistrationDraft()
        persistLoginDraft()
    }

    func refreshAuthenticatedData() async {
        guard let accountID = activeAccountID,
              let account = await authentication.account(for: accountID) else { return }
        currentAccount = account
        do {
            dashboardSummary = try await business.dashboard(companyID: account.companyID)
            databaseErrorMessage = nil
        } catch {
            // On conserve les derniers chiffres connus plutôt que d'afficher
            // des zéros, qui se liraient comme une activité nulle.
            databaseErrorMessage = "Les indicateurs n’ont pas pu être actualisés."
        }
        await refreshSectionRows()
    }

    private func refreshSectionRows() async {
        guard let section = selectedSection, let account = currentAccount else {
            sectionRows = []
            return
        }
        do {
            sectionRows = try await business.rows(for: section,
                                                  companyID: account.companyID,
                                                  accountID: account.id)
        } catch {
            sectionRows = []
            databaseErrorMessage = "La rubrique \(section.title) n’a pas pu être chargée."
        }
    }

    /// Écarte une session restaurée qui ne tient pas debout.
    ///
    /// Volontairement synchrone et sans accès au dépôt : c'est le seul verdict
    /// que `init` peut rendre immédiatement. Vérifier que le compte existe
    /// encore demande un aller-retour, et relève de `start()`.
    private func discardInconsistentSession() {
        guard route == .authenticated, activeAccountID == nil else { return }
        route = .login
    }

    /// Message à afficher après un échec de connexion.
    ///
    /// Une panne réseau ou une inscription inachevée ont leur propre message :
    /// les présenter comme un mot de passe refusé enverrait l'utilisateur
    /// chercher une erreur qu'il n'a pas commise. Tout le reste reste
    /// délibérément indifférencié, pour ne pas révéler quels comptes existent.
    private static func loginFailureMessage(for error: Error) -> String {
        let authenticationError = (error as? AuthenticationError)
            ?? (error as? RemoteFailure)?.error
        switch authenticationError {
        case .networkUnavailable, .registrationIncomplete, .emailConfirmationRequired, .sessionExpired,
             .tooManyAttempts:
            return authenticationError!.localizedDescription
        default:
            return AuthenticationError.invalidCredentials.localizedDescription
        }
    }

    /// Étape du formulaire d'inscription contenant un champ donné.
    private func stepContaining(_ field: FieldKey) -> RegistrationStep? {
        switch field {
        case .firstName, .lastName, .email, .phone: .personal
        case .password, .passwordConfirmation: .security
        case .companyName, .siret, .address, .postalCode, .city, .activities: .company
        case .identifier, .forgotEmail: nil
        // Champs de la fiche patient : ils n'appartiennent à aucune étape de
        // l'inscription, et l'exhaustivité du switch garantit qu'un champ
        // ajouté plus tard ne sera pas oublié ici.
        case .nir, .birthDate: nil
        }
    }

    private func restoreProgress() {
        if let data = defaults.data(forKey: sessionKey), let session = try? decoder.decode(AppSessionState.self, from: data) {
            route = session.route == .splash ? .welcome : session.route
            registrationStep = session.registrationStep
            forgotEmail = session.forgotEmail
            activeAccountID = session.activeAccountID
            selectedSection = session.selectedSection
            selectedSubsection = session.selectedSubsection
        }
        if let data = defaults.data(forKey: registrationKey), let draft = try? decoder.decode(RegistrationDraft.self, from: data) {
            registrationDraft = draft
            restoredSensitiveFields = route == .registration && draft.hasEdits
        }
        if let data = defaults.data(forKey: loginKey), let draft = try? decoder.decode(LoginDraft.self, from: data) {
            loginDraft = draft
        }
        if route == .forgotPassword && forgotEmail.isEmpty { forgotEmail = loginDraft.identifier }
    }

    private func persistSession() {
        let session = AppSessionState(route: route == .splash ? .welcome : route,
                                      registrationStep: registrationStep,
                                      selectedSection: selectedSection,
                                      selectedSubsection: selectedSubsection,
                                      forgotEmail: forgotEmail,
                                      activeAccountID: activeAccountID)
        if let data = try? encoder.encode(session) { defaults.set(data, forKey: sessionKey) }
    }

    private func persistRegistrationDraft() {
        if registrationDraft.hasEdits, let data = try? encoder.encode(registrationDraft) {
            defaults.set(data, forKey: registrationKey)
        } else {
            defaults.removeObject(forKey: registrationKey)
        }
    }

    private func persistLoginDraft() {
        if let data = try? encoder.encode(loginDraft) { defaults.set(data, forKey: loginKey) }
    }
}
