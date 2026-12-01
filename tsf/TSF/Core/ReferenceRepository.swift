import Foundation
import Supabase

/// Une caisse d'assurance maladie obligatoire.
///
/// Elle porte l'acheminement du type 2 — grand régime, caisse, centre — que le
/// fichier B2 réclame, et l'éligibilité de l'organisme à la télétransmission.
struct HealthFundDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var grandRegime: String
    var caisse: String
    var centre: String
    var department: String
    var supportsTeletransmission: Bool
    var isActive: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, caisse, centre, department
        case grandRegime = "grand_regime"
        case supportsTeletransmission = "supports_teletransmission"
        case isActive = "is_active"
    }

    /// Le triplet d'acheminement est-il exploitable par le flux B2 ?
    ///
    /// Une caisse sans régime ni caisse ne peut pas router une facture : le
    /// dire ici évite de préparer un lot qui sera rejeté en bloc.
    var canRoute: Bool { !grandRegime.isEmpty && !caisse.isEmpty }

    /// Ce qui s'affiche dans une liste : « CPAM de Paris · 01-348-9881 ».
    var routingLabel: String {
        canRoute ? [grandRegime, caisse, centre].filter { !$0.isEmpty }.joined(separator: "-")
                 : "acheminement incomplet"
    }
}

/// Un organisme complémentaire.
struct MutualDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var contractType: String
    var ocNumber: String
    var isActive: Bool

    enum CodingKeys: String, CodingKey {
        case id, name
        case contractType = "contract_type"
        case ocNumber = "oc_number"
        case isActive = "is_active"
    }
}

enum ReferenceError: LocalizedError, Equatable {
    case unavailable
    case invalidRoutingCode
    case duplicateFund
    case nameRequired
    case stillReferenced

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Le serveur TSF est injoignable : les référentiels ne se consultent pas hors ligne."
        case .invalidRoutingCode:
            "Les codes d’acheminement attendent 2 chiffres pour le régime, 3 pour la caisse et 4 pour le centre."
        case .duplicateFund:
            "Cette caisse est déjà enregistrée avec les mêmes codes."
        case .nameRequired:
            "Le nom est obligatoire."
        case .stillReferenced:
            "Des prescriptions utilisent encore cette fiche : elle ne peut pas être supprimée."
        }
    }
}

/// Les référentiels de caisses et de mutuelles.
///
/// Ils ne sont pas de la décoration : la caisse décide de l'acheminement du
/// type 2 et, à terme, du découpage des lots par organisme débiteur. Un libellé
/// libre ne permettait ni l'un ni l'autre — « CPAM 75 » et « C.P.A.M. de
/// Paris » désignent le même organisme et ne se comparent pas.
@MainActor
protocol ReferenceRepository {
    func healthFunds() async throws -> [HealthFundDTO]
    @discardableResult func save(_ fund: HealthFundDTO) async throws -> HealthFundDTO
    func deleteHealthFund(id: UUID) async throws

    func mutuals() async throws -> [MutualDTO]
    @discardableResult func save(_ mutual: MutualDTO) async throws -> MutualDTO
    func deleteMutual(id: UUID) async throws
}

@MainActor
final class SupabaseReferenceRepository: ReferenceRepository {
    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    private static let fundColumns =
        "id,name,grand_regime,caisse,centre,department,supports_teletransmission,is_active"
    private static let mutualColumns = "id,name,contract_type,oc_number,is_active"

    // MARK: - Caisses

    func healthFunds() async throws -> [HealthFundDTO] {
        do {
            return try await client.from("health_funds")
                .select(Self.fundColumns)
                .order("name")
                .execute().value
        } catch { throw translate(error) }
    }

    @discardableResult
    func save(_ fund: HealthFundDTO) async throws -> HealthFundDTO {
        // Le `company_id` n'est JAMAIS envoyé : la RLS le dérive de la session.
        // L'accepter du client rouvrirait la porte que la passation interdit.
        var payload: [String: AnyJSON] = [
            "name": .string(fund.name.trimmed),
            "grand_regime": .string(fund.grandRegime),
            "caisse": .string(fund.caisse),
            "centre": .string(fund.centre),
            "department": .string(fund.department),
            "supports_teletransmission": .bool(fund.supportsTeletransmission),
            "is_active": .bool(fund.isActive)
        ]
        payload["id"] = .string(fund.id.uuidString.lowercased())
        do {
            return try await client.from("health_funds")
                .upsert(payload, onConflict: "id")
                .select(Self.fundColumns)
                .single()
                .execute().value
        } catch { throw translate(error) }
    }

    func deleteHealthFund(id: UUID) async throws {
        do {
            _ = try await client.from("health_funds")
                .delete().eq("id", value: id.uuidString.lowercased()).execute()
        } catch { throw translate(error) }
    }

    // MARK: - Mutuelles

    func mutuals() async throws -> [MutualDTO] {
        do {
            return try await client.from("mutuals")
                .select(Self.mutualColumns)
                .order("name")
                .execute().value
        } catch { throw translate(error) }
    }

    @discardableResult
    func save(_ mutual: MutualDTO) async throws -> MutualDTO {
        let payload: [String: AnyJSON] = [
            "id": .string(mutual.id.uuidString.lowercased()),
            "name": .string(mutual.name.trimmed),
            "contract_type": .string(mutual.contractType),
            "oc_number": .string(mutual.ocNumber.uppercased()),
            "is_active": .bool(mutual.isActive)
        ]
        do {
            return try await client.from("mutuals")
                .upsert(payload, onConflict: "id")
                .select(Self.mutualColumns)
                .single()
                .execute().value
        } catch { throw translate(error) }
    }

    func deleteMutual(id: UUID) async throws {
        do {
            _ = try await client.from("mutuals")
                .delete().eq("id", value: id.uuidString.lowercased()).execute()
        } catch { throw translate(error) }
    }

    // MARK: - Traduction

    /// Les contraintes du schéma, rendues en termes que l'utilisateur peut
    /// corriger. Un `23514` brut ne dit pas quel champ reprendre.
    private func translate(_ error: Error) -> Error {
        if error is ReferenceError { return error }
        if RemoteErrorMapper.isOffline(error) { return ReferenceError.unavailable }
        if let postgrest = error as? PostgrestError {
            let text = postgrest.message
            switch postgrest.code {
            case "23514":
                return text.contains("name_not_blank")
                    ? ReferenceError.nameRequired
                    : ReferenceError.invalidRoutingCode
            case "23505": return ReferenceError.duplicateFund
            case "23503": return ReferenceError.stillReferenced
            default: break
            }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message)
        }
        return error
    }
}

/// Hors ligne, les référentiels refusent au lieu de rendre une liste vide.
///
/// Une liste vide se lit comme « aucune caisse enregistrée » et pousserait à en
/// recréer une, alors que la vraie cause est l'absence de réseau.
@MainActor
final class UnavailableReferenceRepository: ReferenceRepository {
    func healthFunds() async throws -> [HealthFundDTO] { throw ReferenceError.unavailable }
    @discardableResult
    func save(_ fund: HealthFundDTO) async throws -> HealthFundDTO { throw ReferenceError.unavailable }
    func deleteHealthFund(id: UUID) async throws { throw ReferenceError.unavailable }

    func mutuals() async throws -> [MutualDTO] { throw ReferenceError.unavailable }
    @discardableResult
    func save(_ mutual: MutualDTO) async throws -> MutualDTO { throw ReferenceError.unavailable }
    func deleteMutual(id: UUID) async throws { throw ReferenceError.unavailable }
}
