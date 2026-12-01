import Foundation
import Supabase

/// Données métier servies par Supabase.
///
/// À ce stade, seul le tableau de bord est distant : c'est lui qui prouve que la
/// chaîne complète fonctionne. Les 13 rubriques passent encore par
/// `fallback`, et leur bascule est l'étape suivante — un découpage volontaire,
/// pour que chaque étape reste compilable et vérifiable.
@MainActor
final class SupabaseBusinessRepository: BusinessRepository {
    private let client: SupabaseClient
    private let fallback: BusinessRepository

    init(client: SupabaseClient, fallback: BusinessRepository) {
        self.client = client
        self.fallback = fallback
    }

    /// Les compteurs viennent de la RPC `dashboard_summary()`, qui applique le
    /// fuseau de la société et n'expose que la société connectée.
    ///
    /// `companyID` n'est pas transmis : le serveur le déduit de `auth.uid()`.
    /// Il ne sert ici qu'au repli local.
    func dashboard(companyID: UUID) async throws -> DashboardSummary {
        let rows: [DashboardSummaryDTO] = try await client
            .rpc("dashboard_summary")
            .execute()
            .value

        guard let summary = rows.first else {
            // Aucune ligne : la session ne correspond à aucun profil.
            return DashboardSummary()
        }
        return summary.summary
    }

    func rows(for section: AppSection, companyID: UUID, accountID: UUID) async throws -> [SectionRow] {
        try await fallback.rows(for: section, companyID: companyID, accountID: accountID)
    }
}
