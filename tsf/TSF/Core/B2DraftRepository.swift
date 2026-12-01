import Foundation
import Supabase

/// La facture telle que le serveur la rend après matérialisation du brouillon.
struct B2DraftInvoiceDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let number: String
    let status: String
    let amountCents: Int
    let tripCount: Int
    let validatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, number, status
        case amountCents = "amount_cents"
        case tripCount = "trip_count"
        case validatedAt = "validated_at"
    }

    var isFrozen: Bool { validatedAt != nil }
}

enum B2DraftError: LocalizedError, Equatable {
    case unavailable
    case beneficiaryRequired
    case beneficiaryNotFound
    case invoiceFrozen
    case transportNotFound

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Le serveur TSF est injoignable. La facture ne peut pas être préparée hors ligne : les montants viennent du barème conventionnel."
        case .beneficiaryRequired:
            "La facture doit désigner un bénéficiaire."
        case .beneficiaryNotFound:
            "Ce bénéficiaire n’existe pas dans votre société."
        case .invoiceFrozen:
            "Cette facture est validée : elle ne se modifie plus. Produisez une révision ou un avoir."
        case .transportNotFound:
            "Un des transports de la facture est introuvable."
        }
    }
}

/// Matérialisation du brouillon de facture 606b sur le serveur.
///
/// C'est le chaînon qui manquait entre la saisie et le document. Sans lui, le
/// moteur de rendu n'avait aucun instantané à remplir et l'aperçu affichait le
/// fond officiel vierge.
///
/// La frontière posée par `ACROFORM_FIELD_MAP.md` tient : les valeurs saisies
/// montent au SERVEUR, qui décide de la complétude et des montants, et c'est ce
/// qu'il rend qui remplit le formulaire. Le moteur ne lit jamais l'interface.
@MainActor
protocol B2DraftRepository {
    @discardableResult
    func materialise(_ payload: B2DraftPayload) async throws -> B2DraftInvoiceDTO
}

@MainActor
final class SupabaseB2DraftRepository: B2DraftRepository {
    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    @discardableResult
    func materialise(_ payload: B2DraftPayload) async throws -> B2DraftInvoiceDTO {
        do {
            // `upsert_b2_invoice_draft` renvoie un type composite : PostgREST
            // livre donc un OBJET, pas un tableau. Décoder un tableau ici
            // échouerait sur `typeMismatch`, comme cela s'est déjà produit sur
            // les quatre RPC de facturation.
            let response = try await client
                .rpc("upsert_b2_invoice_draft", params: ["p_payload": payload])
                .execute()
            return try Self.decoder.decode(B2DraftInvoiceDTO.self, from: response.data)
        } catch { throw translate(error) }
    }

    private nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = fractional.date(from: raw) { return date }
            if let date = plain.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "Date non ISO 8601 : \(raw)")
        }
        return decoder
    }()

    private nonisolated static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Les `hint` posés par la migration, traduits en termes métier.
    ///
    /// Un code SQL brut n'aide personne : l'utilisateur doit savoir quelle
    /// fiche ouvrir, pas quel `errcode` PostgreSQL a été levé.
    private func translate(_ error: Error) -> Error {
        if error is B2DraftError { return error }
        if RemoteErrorMapper.isOffline(error) { return B2DraftError.unavailable }
        if let postgrest = error as? PostgrestError {
            switch postgrest.hint {
            case "beneficiary_required":  return B2DraftError.beneficiaryRequired
            case "beneficiary_not_found": return B2DraftError.beneficiaryNotFound
            case "invoice_frozen":        return B2DraftError.invoiceFrozen
            case "transport_not_found":   return B2DraftError.transportNotFound
            case "not_authenticated":     return B2DraftError.unavailable
            default: break
            }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message
            )
        }
        return error
    }
}

/// Hors ligne, le brouillon refuse plutôt que d'approximer.
///
/// Le barème conventionnel et les contrôles de complétude vivent sur le
/// serveur. Fabriquer une facture locale reviendrait à décider seul de montants
/// qui finiraient sur un document réglementaire.
@MainActor
final class UnavailableB2DraftRepository: B2DraftRepository {
    @discardableResult
    func materialise(_ payload: B2DraftPayload) async throws -> B2DraftInvoiceDTO {
        throw B2DraftError.unavailable
    }
}
