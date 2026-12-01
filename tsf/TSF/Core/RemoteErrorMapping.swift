import Foundation

/// Erreur serveur traduite en termes que l'application comprend déjà.
///
/// Elle porte le champ fautif en plus du message, ce qu'une `AuthenticationError`
/// seule ne peut pas faire : c'est ce qui permet de renvoyer l'utilisateur à la
/// bonne étape du formulaire d'inscription.
struct RemoteFailure: LocalizedError, Equatable {
    let error: AuthenticationError
    /// Champ du formulaire à mettre en évidence, quand le serveur permet de
    /// l'identifier.
    let field: FieldKey?

    var errorDescription: String? { error.localizedDescription }
}

/// Traduit les erreurs Supabase vers `AuthenticationError` et `FieldKey`.
///
/// Le serveur signale la cause précise dans le `hint` PostgREST — un contrat
/// stable, posé par les migrations de la phase 1 — et non dans un message
/// d'erreur susceptible de changer de formulation ou de langue. L'application
/// n'a donc jamais à analyser du texte libre, sauf pour GoTrue, dont les codes
/// ont varié selon les versions : les deux sont examinés.
enum RemoteErrorMapper {
    static func failure(hint: String? = nil,
                        code: String? = nil,
                        message: String? = nil) -> RemoteFailure {
        if let mapped = fromHint(hint) { return mapped }
        // 42501 = insufficient_privilege. La requête est partie sans jeton
        // exploitable : PostgREST l'a exécutée en tant qu'`anon`. C'est une
        // session perdue, pas une panne de stockage.
        if code == "42501" { return RemoteFailure(error: .sessionExpired, field: nil) }
        if let mapped = fromAuthCode(code, message: message) { return mapped }
        return RemoteFailure(error: .storageFailure, field: nil)
    }

    /// `hint` posé par les fonctions SQL de `20260828120400_registration_and_engines`.
    private static func fromHint(_ hint: String?) -> RemoteFailure? {
        switch hint {
        case "duplicate_siret":
            RemoteFailure(error: .duplicateSiret, field: .siret)
        case "invalid_siret":
            RemoteFailure(error: .serverRejectedValue, field: .siret)
        case "invalid_postal_code":
            RemoteFailure(error: .serverRejectedValue, field: .postalCode)
        case "missing_activities":
            RemoteFailure(error: .serverRejectedValue, field: .activities)
        case "validation_error":
            RemoteFailure(error: .serverRejectedValue, field: .companyName)
        case "duplicate_username":
            RemoteFailure(error: .serverRejectedValue, field: nil)
        case "not_authenticated":
            RemoteFailure(error: .invalidCredentials, field: nil)
        default:
            nil
        }
    }

    private static func fromAuthCode(_ code: String?, message: String?) -> RemoteFailure? {
        let haystack = [code, message].compactMap { $0 }.joined(separator: " ").lowercased()
        guard !haystack.isEmpty else { return nil }

        if haystack.contains("already registered")
            || haystack.contains("already exists")
            || haystack.contains("email_exists")
            || haystack.contains("user_already_exists") {
            return RemoteFailure(error: .duplicateEmail, field: .email)
        }
        if haystack.contains("invalid_credentials")
            || haystack.contains("invalid login credentials") {
            return RemoteFailure(error: .invalidCredentials, field: nil)
        }
        if haystack.contains("email_not_confirmed")
            || haystack.contains("email not confirmed") {
            return RemoteFailure(error: .emailConfirmationRequired, field: nil)
        }
        if haystack.contains("rate_limit")
            || haystack.contains("rate limit") {
            return RemoteFailure(error: .tooManyAttempts, field: nil)
        }
        // GoTrue refuse la requête elle-même : adresse mal formée, mot de passe
        // sous la politique du projet. Sans ces deux cas, le refus tombait dans
        // la panne de stockage — « Impossible d'enregistrer les données
        // locales » — qui envoie chercher un problème local inexistant.
        if haystack.contains("weak_password")
            || haystack.contains("password should be") {
            return RemoteFailure(error: .serverRejectedValue, field: .password)
        }
        if haystack.contains("validation_failed")
            || haystack.contains("email_address_invalid")
            || haystack.contains("validate email address") {
            return RemoteFailure(error: .serverRejectedValue, field: .email)
        }
        return nil
    }

    /// Une panne réseau n'est pas une erreur métier : elle ne doit jamais
    /// s'afficher comme un identifiant refusé ou un doublon.
    static func isOffline(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .timedOut, .dataNotAllowed, .internationalRoamingOff,
             .secureConnectionFailed:
            return true
        default:
            return false
        }
    }
}
