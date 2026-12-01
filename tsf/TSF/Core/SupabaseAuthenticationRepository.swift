import Foundation
import Supabase

/// Authentification adossée à Supabase.
///
/// Le mot de passe ne fait que transiter vers GoTrue, qui le hache : il n'est
/// jamais stocké, ni journalisé, ni recopié dans SwiftData. Les jetons de
/// session sont gérés par le SDK et ne sont pas non plus persistés par
/// l'application.
///
/// Aucune méthode n'accepte ni ne transmet de `company_id` : la société de
/// l'utilisateur est déduite côté serveur de `auth.uid()`.
@MainActor
final class SupabaseAuthenticationRepository: AuthenticationRepository {
    private let client: SupabaseClient

    init(configuration: SupabaseConfiguration) {
        client = SupabaseClient(supabaseURL: configuration.url, supabaseKey: configuration.anonKey)
    }

    /// Point d'injection pour les tests et pour partager un client existant.
    init(client: SupabaseClient) {
        self.client = client
    }

    // MARK: - Connexion

    func authenticate(identifier: String, password: String) async throws -> AccountSnapshot {
        do {
            let email = try await resolveEmail(from: identifier)
            let session = try await client.auth.signIn(email: email, password: password)
            return try await snapshot(for: session.user)
        } catch {
            throw translate(error)
        }
    }

    /// Le prototype accepte « demo » comme « demo@tsf.fr ». Supabase Auth
    /// n'authentifie que par e-mail : la RPC fait le pont, avant toute session.
    private func resolveEmail(from identifier: String) async throws -> String {
        let trimmed = identifier.trimmed
        guard !trimmed.contains("@") else { return trimmed.lowercased() }

        let email: String? = try await client
            .rpc("email_for_username", params: UsernameLookupParams(username: trimmed.lowercased()))
            .execute()
            .value

        guard let email, !email.isEmpty else {
            // Pseudo inconnu : on renvoie la même erreur qu'un mot de passe
            // erroné, pour ne pas révéler quels pseudos existent.
            throw AuthenticationError.invalidCredentials
        }
        return email
    }

    // MARK: - Inscription

    func register(_ draft: RegistrationDraft) async throws -> AccountSnapshot {
        let user: User
        do {
            user = try await registrationSessionUser(email: draft.email.trimmed.lowercased(),
                                                     password: draft.password)
        } catch {
            throw translate(error)
        }

        do {
            // Société, profil administrateur et activités sont créés en une
            // transaction serveur. Un échec métier n'y laisse rien à moitié
            // fait, et l'appel est rejouable.
            _ = try await client
                .rpc("complete_registration", params: CompleteRegistrationParams(draft: draft))
                .execute()
        } catch {
            throw translate(error)
        }

        return try await snapshot(for: user)
    }

    /// Session sous laquelle `complete_registration` s'exécute.
    ///
    /// Quand le projet exige la confirmation de l'e-mail, `signUp` ne rend pas
    /// de session : sans elle, la RPC échouerait en « not_authenticated ».
    /// L'application demande alors de confirmer puis de reprendre
    /// l'inscription. À la reprise, rappeler `signUp` ne rendrait toujours pas
    /// de session — GoTrue masque les comptes existants — et renverrait l'e-mail
    /// de confirmation, jusqu'au refus 429. On tente donc d'abord la connexion
    /// avec le mot de passe choisi : elle réussit sur un compte confirmé, et la
    /// RPC, rejouable, termine l'inscription. Seul un refus d'identifiants
    /// laisse place à un compte neuf.
    private func registrationSessionUser(email: String, password: String) async throws -> User {
        do {
            return try await client.auth.signIn(email: email, password: password).user
        } catch {
            switch reason(for: error) {
            case .invalidCredentials?:
                break
            case .emailConfirmationRequired?:
                // Le compte attend toujours sa confirmation, et le premier lien
                // expire en une heure. On en renvoie un : sans cela, la reprise
                // ne proposerait aucun moyen d'en obtenir un nouveau. Un refus
                // de renvoi — trop de demandes — ne change pas le message : il
                // faut de toute façon confirmer l'adresse.
                try? await client.auth.resend(email: email, type: .signup)
                throw error
            default:
                throw error
            }
        }

        switch try await client.auth.signUp(email: email, password: password) {
        case let .session(session):
            return session.user
        case .user:
            throw AuthenticationError.emailConfirmationRequired
        }
    }

    private func reason(for error: Error) -> AuthenticationError? {
        let translated = translate(error)
        return (translated as? RemoteFailure)?.error ?? (translated as? AuthenticationError)
    }

    // MARK: - Session

    func account(for id: UUID) async -> AccountSnapshot? {
        guard let session = try? await client.auth.session, session.user.id == id else { return nil }
        return try? await snapshot(for: session.user)
    }

    func restoreSession() async -> AccountSnapshot? {
        guard let session = try? await client.auth.session else { return nil }
        return try? await snapshot(for: session.user)
    }

    /// Ferme la session localement et côté serveur. Les données métier de la
    /// société restent intactes.
    func signOut() async {
        try? await client.auth.signOut()
    }

    // MARK: - Mot de passe

    func requestPasswordReset(email: String) async throws -> PasswordResetOutcome {
        do {
            try await client.auth.resetPasswordForEmail(email.trimmed.lowercased())
            // Supabase ne dit jamais si l'adresse est connue, et c'est voulu :
            // répondre autrement révélerait quels comptes existent.
            return .instructionsSent
        } catch {
            throw translate(error)
        }
    }

    /// Ne peut aboutir qu'avec une session ouverte, typiquement celle issue du
    /// lien de récupération. En mode distant, l'application n'y arrive pas par
    /// le formulaire : `requestPasswordReset` renvoie `.instructionsSent`.
    func resetPassword(accountID: UUID, newPassword: String) async throws {
        do {
            _ = try await client.auth.update(user: UserAttributes(password: newPassword))
        } catch {
            throw translate(error)
        }
    }

    // MARK: - Profil

    /// L'e-mail vient de la session, pas de `profiles` : la table métier n'en
    /// contient pas, il appartient à `auth.users`.
    private func snapshot(for user: User) async throws -> AccountSnapshot {
        let profiles: [ProfileDTO] = try await client
            .from("profiles")
            .select()
            .eq("id", value: user.id.uuidString.lowercased())
            .limit(1)
            .execute()
            .value

        guard let profile = profiles.first else {
            // Compte Auth sans profil : inscription interrompue entre signUp et
            // complete_registration. La RPC étant idempotente, la reprendre
            // termine l'inscription.
            throw AuthenticationError.registrationIncomplete
        }

        return AccountSnapshot(
            id: profile.id,
            companyID: profile.companyID,
            email: user.email ?? "",
            firstName: profile.firstName,
            lastName: profile.lastName
        )
    }

    // MARK: - Erreurs

    /// Ramène toute erreur du SDK à un vocabulaire que l'application connaît.
    private func translate(_ error: Error) -> Error {
        if error is AuthenticationError { return error }
        if RemoteErrorMapper.isOffline(error) { return AuthenticationError.networkUnavailable }

        if let postgrest = error as? PostgrestError {
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message
            )
        }
        if let auth = error as? AuthError {
            return RemoteErrorMapper.failure(
                code: auth.errorCode.rawValue, message: auth.message
            )
        }
        return error
    }
}
