import Foundation

/// Coordonnées publiques du projet Supabase.
///
/// Les valeurs viennent d'un xcconfig non versionné, exposé dans `Info.plist`.
/// La clé `anon` est publique par conception — elle n'ouvre que ce que la RLS
/// autorise — mais la passation demande que les valeurs réelles restent hors du
/// dépôt. La clé `service_role` n'a rien à faire côté iOS et n'est jamais lue.
struct SupabaseConfiguration: Equatable {
    let url: URL
    let anonKey: String

    enum LoadError: LocalizedError, Equatable {
        case missingValue(String)
        case invalidURL(String)

        var errorDescription: String? {
            switch self {
            case let .missingValue(key):
                "Configuration Supabase incomplète : \(key) n’est pas renseigné. "
                + "Copiez TSF/Config/Development.xcconfig.example vers Development.xcconfig."
            case let .invalidURL(value):
                "L’URL Supabase « \(value) » est invalide. "
                + "Dans un xcconfig, écrire https:/$()/hôte — « // » y ouvre un commentaire."
            }
        }
    }

    /// `true` si la build doit parler à Supabase. `NO` fait retomber
    /// l'application sur SwiftData, exactement comme avant l'intégration réseau.
    static func isRemoteEnabled(in bundle: Bundle = .main) -> Bool {
        let raw = string(forKey: "TSF_USE_SUPABASE", in: bundle)?.uppercased()
        return raw == "YES" || raw == "1" || raw == "TRUE"
    }

    static func fromBundle(_ bundle: Bundle = .main) throws -> SupabaseConfiguration {
        guard let rawURL = string(forKey: "SUPABASE_URL", in: bundle) else {
            throw LoadError.missingValue("SUPABASE_URL")
        }
        guard let anonKey = string(forKey: "SUPABASE_ANON_KEY", in: bundle) else {
            throw LoadError.missingValue("SUPABASE_ANON_KEY")
        }
        guard let url = URL(string: rawURL), url.scheme != nil, url.host != nil else {
            throw LoadError.invalidURL(rawURL)
        }
        return SupabaseConfiguration(url: url, anonKey: anonKey)
    }

    /// Une variable xcconfig absente se substitue en chaîne vide plutôt que de
    /// disparaître : le vide doit donc être traité comme une absence.
    private static func string(forKey key: String, in bundle: Bundle) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmed
        return trimmed.isEmpty ? nil : trimmed
    }
}
