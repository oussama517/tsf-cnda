import Foundation

/// Objets d'échange avec Supabase, volontairement distincts des modèles
/// SwiftData : le schéma serveur et le cache local évoluent séparément.
///
/// Aucun de ces types ne porte de mot de passe ni de jeton. C'est une règle de
/// la passation, et `TSFTests` la vérifie.

/// Profil métier. Il ne contient pas l'e-mail : celui-ci appartient à
/// `auth.users`, géré par GoTrue, et arrive par la session.
struct ProfileDTO: Codable, Equatable {
    let id: UUID
    let companyID: UUID
    let username: String?
    let firstName: String
    let lastName: String
    let phone: String
    let role: String

    enum CodingKeys: String, CodingKey {
        case id, username, phone, role
        case companyID = "company_id"
        case firstName = "first_name"
        case lastName = "last_name"
    }
}

struct CompanyDTO: Codable, Equatable {
    let id: UUID
    let name: String
    let siret: String
    let address: String
    let postalCode: String
    let city: String
    let timezone: String

    enum CodingKeys: String, CodingKey {
        case id, name, siret, address, city, timezone
        case postalCode = "postal_code"
    }
}

/// Retour de la RPC `dashboard_summary()`.
struct DashboardSummaryDTO: Codable, Equatable {
    let transportsToday: Int
    let upcoming: Int
    let toInvoice: Int
    let rejectedInvoices: Int

    enum CodingKeys: String, CodingKey {
        case upcoming
        case transportsToday = "transports_today"
        case toInvoice = "to_invoice"
        case rejectedInvoices = "rejected_invoices"
    }

    var summary: DashboardSummary {
        DashboardSummary(transportsToday: transportsToday,
                         upcoming: upcoming,
                         toInvoice: toInvoice,
                         rejectedInvoices: rejectedInvoices)
    }
}

/// Paramètres de la RPC `complete_registration`.
///
/// Le `company_id` est absent, et c'est délibéré : le serveur le crée et le lie
/// à `auth.uid()`. Le client n'a aucun moyen de désigner une société.
struct CompleteRegistrationParams: Encodable, Equatable {
    let companyName: String
    let siret: String
    let address: String
    let postalCode: String
    let city: String
    let firstName: String
    let lastName: String
    let phone: String
    let username: String?
    let activities: [String]

    enum CodingKeys: String, CodingKey {
        case companyName = "p_company_name"
        case siret = "p_siret"
        case address = "p_address"
        case postalCode = "p_postal_code"
        case city = "p_city"
        case firstName = "p_first_name"
        case lastName = "p_last_name"
        case phone = "p_phone"
        case username = "p_username"
        case activities = "p_activities"
    }

    init(draft: RegistrationDraft) {
        companyName = draft.companyName.trimmed
        siret = Validator.digits(in: draft.siret)
        address = draft.address.trimmed
        postalCode = Validator.digits(in: draft.postalCode)
        city = draft.city.trimmed
        firstName = draft.firstName.trimmed
        lastName = draft.lastName.trimmed
        phone = draft.phone.trimmed
        username = nil
        // Les enums serveur sont en minuscules ASCII ; l'application manipule
        // des libellés d'affichage.
        activities = draft.activities.map { $0.rawValue.lowercased() }.sorted()
    }
}

struct UsernameLookupParams: Encodable, Equatable {
    let username: String

    enum CodingKeys: String, CodingKey {
        case username = "p_username"
    }
}
