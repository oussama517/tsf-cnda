import Foundation
import Security
import SwiftData

enum DatabaseFactory {
    static let schema = Schema([
        UserAccount.self, Company.self, Patient.self, TransportJob.self,
        Invoice.self, TransmissionBatch.self, NoemieReturn.self
    ])

    static func make(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration("TSFDatabase", schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    static func make(storeURL: URL) throws -> ModelContainer {
        let configuration = ModelConfiguration("TSFDatabase", schema: schema, url: storeURL)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

enum AuthenticationError: LocalizedError, Equatable {
    case invalidCredentials
    case duplicateEmail
    case duplicateSiret
    case accountNotFound
    case storageFailure
    /// Le serveur est injoignable. Distinct de `storageFailure`, qui parle de la
    /// base locale : dire « impossible d'enregistrer les données locales » alors
    /// que le réseau est coupé enverrait l'utilisateur sur une fausse piste.
    case networkUnavailable
    /// Le serveur a refusé une valeur que la validation locale avait laissée
    /// passer. Le champ concerné est porté séparément par `RemoteFailure`.
    case serverRejectedValue
    /// Le compte existe mais l'adresse n'est pas confirmée : aucune session
    /// n'est ouverte, l'inscription ne peut donc pas être terminée.
    case emailConfirmationRequired
    /// Compte d'authentification sans profil métier : l'inscription s'est
    /// interrompue entre la création du compte et celle de la société.
    case registrationIncomplete
    /// Le serveur a répondu « privilège insuffisant » : la requête est partie
    /// sans jeton valide, typiquement une session expirée ou perdue.
    case sessionExpired
    /// GoTrue a répondu 429 : trop de demandes, ou trop d'e-mails envoyés à
    /// cette adresse. Rien n'est faux dans le formulaire ; il faut attendre.
    case tooManyAttempts

    var errorDescription: String? {
        switch self {
        case .invalidCredentials: "Identifiant ou mot de passe incorrect."
        case .duplicateEmail: "Un compte utilise déjà cette adresse e-mail."
        case .duplicateSiret: "Une structure utilise déjà ce numéro SIRET."
        case .accountNotFound: "Aucun compte local ne correspond à cette adresse."
        case .storageFailure: "Impossible d’enregistrer les données locales. Réessayez."
        case .networkUnavailable: "Le serveur TSF est injoignable. Vérifiez votre connexion et réessayez."
        case .serverRejectedValue: "Le serveur a refusé une des informations saisies. Vérifiez le formulaire."
        case .emailConfirmationRequired: "Confirmez votre adresse e-mail depuis le message reçu, puis reprenez l’inscription."
        case .registrationIncomplete: "Votre inscription n’a pas été finalisée. Reprenez la création de votre structure."
        case .sessionExpired: "Votre session n’est plus valide. Reconnectez-vous."
        case .tooManyAttempts: "Trop de demandes en peu de temps. Patientez quelques minutes puis réessayez."
        }
    }
}

protocol CredentialStore {
    func setPassword(_ password: String, for key: String) throws
    func verifyPassword(_ password: String, for key: String) -> Bool
    func removePassword(for key: String)
    func removeAllPasswords()
}

final class KeychainCredentialStore: CredentialStore {
    private let service = "fr.tsf.prototype.credentials"

    func setPassword(_ password: String, for key: String) throws {
        guard let data = password.data(using: .utf8) else { throw AuthenticationError.storageFailure }
        removePassword(for: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
            throw AuthenticationError.storageFailure
        }
    }

    func verifyPassword(_ password: String, for key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let stored = String(data: data, encoding: .utf8) else { return false }
        return stored == password
    }

    func removePassword(for key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    func removeAllPasswords() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        SecItemDelete(query as CFDictionary)
    }
}

final class MemoryCredentialStore: CredentialStore {
    private var passwords: [String: String] = [:]
    func setPassword(_ password: String, for key: String) throws { passwords[key] = password }
    func verifyPassword(_ password: String, for key: String) -> Bool { passwords[key] == password }
    func removePassword(for key: String) { passwords[key] = nil }
    func removeAllPasswords() { passwords.removeAll() }
}

/// Ce qu'une demande de réinitialisation a réellement déclenché.
///
/// Le prototype local peut enchaîner tout de suite sur la saisie d'un nouveau
/// mot de passe, puisqu'il détient les identifiants. Supabase n'expose aucune
/// réinitialisation sans jeton de récupération : il envoie un lien et ne révèle
/// jamais si l'adresse est connue. Les deux comportements doivent coexister, et
/// l'appelant ne doit pas pouvoir les confondre.
enum PasswordResetOutcome: Equatable {
    case canResetImmediately(accountID: UUID)
    case instructionsSent
    case unknownAccount
}

/// Les méthodes sont `async` pour accueillir une implémentation réseau.
///
/// Swift autorise une fonction synchrone à satisfaire une exigence `async` :
/// `SwiftDataAuthenticationRepository` conserve donc ses signatures d'origine et
/// se conforme sans modification, ce qui laisse intacts les tests qui l'appellent
/// directement.
@MainActor
protocol AuthenticationRepository {
    func authenticate(identifier: String, password: String) async throws -> AccountSnapshot
    func register(_ draft: RegistrationDraft) async throws -> AccountSnapshot
    func account(for id: UUID) async -> AccountSnapshot?
    func requestPasswordReset(email: String) async throws -> PasswordResetOutcome
    func resetPassword(accountID: UUID, newPassword: String) async throws
    /// Session déjà ouverte à reprendre au lancement. Toujours `nil` en local.
    func restoreSession() async -> AccountSnapshot?
    /// Ferme la session. Ne supprime jamais de données métier côté serveur.
    func signOut() async
}

/// Lecture des données métier, vue par l'application.
///
/// `SwiftDataBusinessRepository` était tenu comme type concret par `AppStore` :
/// ce protocole est ce qui rend l'implémentation distante substituable.
@MainActor
protocol BusinessRepository {
    func dashboard(companyID: UUID) async throws -> DashboardSummary
    func rows(for section: AppSection, companyID: UUID, accountID: UUID) async throws -> [SectionRow]
}

@MainActor
final class SwiftDataAuthenticationRepository: AuthenticationRepository {
    private let context: ModelContext
    private let credentials: CredentialStore

    init(context: ModelContext, credentials: CredentialStore) {
        self.context = context
        self.credentials = credentials
    }

    func authenticate(identifier: String, password: String) throws -> AccountSnapshot {
        let lookup = identifier.trimmed.lowercased()
        let accounts = try context.fetch(FetchDescriptor<UserAccount>())
        guard let account = accounts.first(where: {
            $0.normalizedEmail == lookup || $0.username?.lowercased() == lookup
        }), credentials.verifyPassword(password, for: account.credentialKey) else {
            throw AuthenticationError.invalidCredentials
        }
        return snapshot(account)
    }

    func register(_ draft: RegistrationDraft) throws -> AccountSnapshot {
        let email = draft.email.trimmed.lowercased()
        let siret = Validator.digits(in: draft.siret)
        let accounts = try context.fetch(FetchDescriptor<UserAccount>())
        guard !accounts.contains(where: { $0.normalizedEmail == email }) else {
            throw AuthenticationError.duplicateEmail
        }
        let companies = try context.fetch(FetchDescriptor<Company>())
        guard !companies.contains(where: { $0.siret == siret }) else {
            throw AuthenticationError.duplicateSiret
        }

        let company = Company(
            siret: siret,
            name: draft.companyName.trimmed,
            address: draft.address.trimmed,
            postalCode: draft.postalCode.trimmed,
            city: draft.city.trimmed,
            activities: draft.activities.map(\.rawValue)
        )
        let account = UserAccount(
            normalizedEmail: email,
            firstName: draft.firstName.trimmed,
            lastName: draft.lastName.trimmed,
            phone: draft.phone.trimmed,
            companyID: company.id
        )

        do {
            try credentials.setPassword(draft.password, for: account.credentialKey)
            context.insert(company)
            context.insert(account)
            try context.save()
            return snapshot(account)
        } catch let error as AuthenticationError {
            context.rollback()
            credentials.removePassword(for: account.credentialKey)
            throw error
        } catch {
            context.rollback()
            credentials.removePassword(for: account.credentialKey)
            throw AuthenticationError.storageFailure
        }
    }

    func account(for id: UUID) -> AccountSnapshot? {
        (try? context.fetch(FetchDescriptor<UserAccount>()))?
            .first(where: { $0.id == id })
            .map(snapshot)
    }

    func accountID(forEmail email: String) -> UUID? {
        let normalized = email.trimmed.lowercased()
        return (try? context.fetch(FetchDescriptor<UserAccount>()))?
            .first(where: { $0.normalizedEmail == normalized })?.id
    }

    func requestPasswordReset(email: String) -> PasswordResetOutcome {
        guard let id = accountID(forEmail: email) else { return .unknownAccount }
        return .canResetImmediately(accountID: id)
    }

    /// Le mode local n'a pas de session distante à reprendre : `AppStore`
    /// restaure la sienne depuis `UserDefaults`.
    func restoreSession() -> AccountSnapshot? { nil }

    func signOut() {}

    func resetPassword(accountID: UUID, newPassword: String) throws {
        guard let account = try context.fetch(FetchDescriptor<UserAccount>()).first(where: { $0.id == accountID }) else {
            throw AuthenticationError.accountNotFound
        }
        try credentials.setPassword(newPassword, for: account.credentialKey)
    }

    private func snapshot(_ account: UserAccount) -> AccountSnapshot {
        AccountSnapshot(id: account.id, companyID: account.companyID, email: account.normalizedEmail,
                        firstName: account.firstName, lastName: account.lastName)
    }
}

@MainActor
protocol DemoSeedService {
    func seedIfNeeded() throws
    func resetAndSeed() throws
}

@MainActor
final class SwiftDataDemoSeedService: DemoSeedService {
    static let demoEmail = "demo@tsf.fr"
    static let demoUsername = "demo"
    static let demoPassword = "TSFdemo2026!"

    private let context: ModelContext
    private let credentials: CredentialStore

    init(context: ModelContext, credentials: CredentialStore) {
        self.context = context
        self.credentials = credentials
    }

    func seedIfNeeded() throws {
        guard try context.fetchCount(FetchDescriptor<UserAccount>()) == 0 else { return }
        try insertSeed()
    }

    func resetAndSeed() throws {
        credentials.removeAllPasswords()
        try context.delete(model: NoemieReturn.self)
        try context.delete(model: TransmissionBatch.self)
        try context.delete(model: Invoice.self)
        try context.delete(model: TransportJob.self)
        try context.delete(model: Patient.self)
        try context.delete(model: UserAccount.self)
        try context.delete(model: Company.self)
        try context.save()
        try insertSeed()
    }

    private func insertSeed() throws {
        let companyID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let accountID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
        let credentialKey = "tsf-demo-account"
        let company = Company(
            id: companyID, siret: "12345678900012", name: "TSF Mobilité Santé",
            address: "12 rue de la Santé", postalCode: "75014", city: "Paris",
            activities: ["Taxi", "Ambulance", "VSL"]
        )
        let account = UserAccount(
            id: accountID, normalizedEmail: Self.demoEmail, username: Self.demoUsername,
            firstName: "Camille", lastName: "Martin", phone: "06 12 34 56 78",
            credentialKey: credentialKey, companyID: companyID
        )
        try credentials.setPassword(Self.demoPassword, for: credentialKey)
        context.insert(company)
        context.insert(account)

        [
            Patient(companyID: companyID, firstName: "Claire", lastName: "Martin", phone: "06 11 22 33 44", city: "Paris 15e", recordStatus: "Dossier complet"),
            Patient(companyID: companyID, firstName: "Jean", lastName: "Dupont", phone: "06 22 33 44 55", city: "Boulogne-Billancourt", recordStatus: "À vérifier"),
            Patient(companyID: companyID, firstName: "Sofia", lastName: "Bernard", phone: "06 33 44 55 66", city: "Issy-les-Moulineaux", recordStatus: "Dossier complet")
        ].forEach(context.insert)

        let day = Calendar.current.startOfDay(for: .now)
        let names = ["Claire Martin", "Jean Dupont", "Sofia Bernard", "Alain Robert", "Nina Petit", "Marc Leroy", "Julie Moreau", "Paul Simon"]
        let destinations = ["Hôpital Saint-Joseph", "Clinique du Parc", "Centre médical Pasteur", "Hôpital Cochin"]
        for index in 0..<8 {
            let job = TransportJob(
                companyID: companyID,
                patientName: names[index],
                destination: destinations[index % destinations.count],
                scheduledAt: Calendar.current.date(byAdding: .minute, value: 450 + index * 75, to: day) ?? day,
                status: index >= 5 ? "À venir" : "Terminé",
                prescriptionNumber: "P-\(1048 + index)",
                prescriptionStatus: ["Valide", "À compléter", "Expire bientôt"][index % 3],
                sharedGroup: index == 5 || index == 6 ? "Groupe A" : nil
            )
            context.insert(job)
        }

        for index in 0..<5 {
            context.insert(Invoice(companyID: companyID, number: "F-2026-\(90 + index)",
                                   title: "Transport sanitaire", amount: 74.20 + Double(index) * 12.6,
                                   status: "À facturer"))
        }
        context.insert(Invoice(companyID: companyID, number: "F-2026-086", title: "Transport sanitaire",
                               amount: 96.80, status: "Rejetée"))
        context.insert(Invoice(companyID: companyID, number: "FL-018", title: "Assistance administrative",
                               amount: 65, status: "Brouillon", isFree: true))
        context.insert(Invoice(companyID: companyID, number: "FL-017", title: "Prestation complémentaire",
                               amount: 82, status: "Envoyée", isFree: true))

        context.insert(TransmissionBatch(companyID: companyID, number: "Lot 2026-044", invoiceCount: 12, amount: 1248.60, status: "Accepté"))
        context.insert(TransmissionBatch(companyID: companyID, number: "Lot 2026-045", invoiceCount: 8, amount: 786.30, status: "En traitement"))
        context.insert(NoemieReturn(companyID: companyID, number: "Retour N-2481", reference: "Lot 2026-044", status: "Accepté"))
        context.insert(NoemieReturn(companyID: companyID, number: "Retour N-2480", reference: "Facture F-2026-086", status: "Rejet à traiter"))

        do {
            try context.save()
        } catch {
            context.rollback()
            credentials.removePassword(for: credentialKey)
            throw AuthenticationError.storageFailure
        }
    }
}

@MainActor
final class SwiftDataBusinessRepository: BusinessRepository {
    private let context: ModelContext
    init(context: ModelContext) { self.context = context }

    func dashboard(companyID: UUID) -> DashboardSummary {
        let jobs = ((try? context.fetch(FetchDescriptor<TransportJob>())) ?? []).filter { $0.companyID == companyID }
        let invoices = ((try? context.fetch(FetchDescriptor<Invoice>())) ?? []).filter { $0.companyID == companyID }
        return DashboardSummary(
            transportsToday: jobs.filter { Calendar.current.isDateInToday($0.scheduledAt) }.count,
            upcoming: jobs.filter { $0.status == "À venir" }.count,
            toInvoice: invoices.filter { $0.status == "À facturer" }.count,
            rejectedInvoices: invoices.filter { $0.status == "Rejetée" }.count
        )
    }

    func rows(for section: AppSection, companyID: UUID, accountID: UUID) -> [SectionRow] {
        switch section {
        case .patients:
            return patients(companyID).map { SectionRow(id: $0.id.uuidString, title: "\($0.firstName) \($0.lastName)", detail: "\($0.city) · \($0.phone)", status: $0.recordStatus) }
        case .transports, .agenda:
            return jobs(companyID).map { SectionRow(id: $0.id.uuidString, title: section == .agenda ? "Transport de \($0.patientName)" : $0.destination, detail: "\(Self.time.string(from: $0.scheduledAt)) · \($0.patientName)", status: $0.status) }
        case .prescriptions:
            return jobs(companyID).compactMap { job in
                guard let number = job.prescriptionNumber else { return nil }
                return SectionRow(id: job.id.uuidString, title: "Prescription #\(number)", detail: job.patientName, status: job.prescriptionStatus ?? "À vérifier")
            }
        case .invoices, .freeInvoices:
            let free = section == .freeInvoices
            return invoices(companyID).filter { $0.isFree == free }.map { SectionRow(id: $0.id.uuidString, title: free ? "Facture libre \($0.number)" : "Facture \($0.number)", detail: free ? $0.title : Self.currency.string(from: NSNumber(value: $0.amount)) ?? "\($0.amount) €", status: $0.status) }
        case .transmissions:
            return transmissions(companyID).map { SectionRow(id: $0.id.uuidString, title: $0.number, detail: "\($0.invoiceCount) factures · \(Self.currency.string(from: NSNumber(value: $0.amount)) ?? "")", status: $0.status) }
        case .noemieReturns:
            return noemie(companyID).map { SectionRow(id: $0.id.uuidString, title: $0.number, detail: $0.reference, status: $0.status) }
        case .financialTracking:
            let values = invoices(companyID)
            let pending = values.filter { $0.status == "À facturer" }
            let amount = pending.reduce(0) { $0 + $1.amount }
            return [SectionRow(id: "pending", title: "À encaisser", detail: "\(pending.count) factures", status: Self.currency.string(from: NSNumber(value: amount)) ?? "0 €"),
                    SectionRow(id: "rejected", title: "Rejets", detail: "\(values.filter { $0.status == "Rejetée" }.count) facture", status: "À traiter")]
        case .reports:
            return [SectionRow(id: "monthly", title: "État mensuel", detail: "\(invoices(companyID).count) factures enregistrées", status: "Disponible"),
                    SectionRow(id: "journal", title: "Journal des transports", detail: "\(jobs(companyID).count) transports", status: "Disponible")]
        case .sharedTransports:
            let grouped = Dictionary(grouping: jobs(companyID).filter { $0.sharedGroup != nil }, by: { $0.sharedGroup! })
            return grouped.map { SectionRow(id: $0.key, title: $0.value.first?.destination ?? $0.key, detail: "\($0.value.count) patients", status: "Confirmé") }
        case .structure:
            guard let company = ((try? context.fetch(FetchDescriptor<Company>())) ?? []).first(where: { $0.id == companyID }) else { return [] }
            return [SectionRow(id: company.id.uuidString, title: company.name, detail: "SIRET \(company.siret)", status: "Active"),
                    SectionRow(id: "activities", title: "Activités", detail: company.activities.joined(separator: ", "), status: "À jour")]
        case .administration:
            guard let account = ((try? context.fetch(FetchDescriptor<UserAccount>())) ?? []).first(where: { $0.id == accountID }) else { return [] }
            return [SectionRow(id: account.id.uuidString, title: "\(account.firstName) \(account.lastName)", detail: account.normalizedEmail, status: "Mon profil"),
                    SectionRow(id: "notifications", title: "Notifications", detail: "Rappels et alertes", status: "Activées")]
        }
    }

    private func patients(_ companyID: UUID) -> [Patient] { ((try? context.fetch(FetchDescriptor<Patient>())) ?? []).filter { $0.companyID == companyID } }
    private func jobs(_ companyID: UUID) -> [TransportJob] { ((try? context.fetch(FetchDescriptor<TransportJob>())) ?? []).filter { $0.companyID == companyID }.sorted { $0.scheduledAt < $1.scheduledAt } }
    private func invoices(_ companyID: UUID) -> [Invoice] { ((try? context.fetch(FetchDescriptor<Invoice>())) ?? []).filter { $0.companyID == companyID } }
    private func transmissions(_ companyID: UUID) -> [TransmissionBatch] { ((try? context.fetch(FetchDescriptor<TransmissionBatch>())) ?? []).filter { $0.companyID == companyID } }
    private func noemie(_ companyID: UUID) -> [NoemieReturn] { ((try? context.fetch(FetchDescriptor<NoemieReturn>())) ?? []).filter { $0.companyID == companyID } }

    private static let time: DateFormatter = { let value = DateFormatter(); value.locale = Locale(identifier: "fr_FR"); value.dateFormat = "HH:mm"; return value }()
    private static let currency: NumberFormatter = { let value = NumberFormatter(); value.locale = Locale(identifier: "fr_FR"); value.numberStyle = .currency; value.currencyCode = "EUR"; return value }()
}
