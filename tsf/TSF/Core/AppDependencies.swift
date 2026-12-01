import Foundation
import SwiftData
import Supabase

/// Les services dont `AppStore` dépend, regroupés pour être choisis en un point.
///
/// C'est ce qui permet de basculer entre le mode local et le mode distant sans
/// que rien d'autre ne change. Le mode local reste la solution injectable par
/// défaut des tests et le cache hors ligne, comme l'exige la passation : il n'est
/// pas un vestige, mais une implémentation de plein droit.
@MainActor
struct AppDependencies {
    let authentication: AuthenticationRepository
    let business: BusinessRepository
    let seed: DemoSeedService
    /// Rubrique Patients, première des treize à passer par un dépôt plutôt que
    /// par la mémoire de `PrototypeWorkflowStore`.
    let patients: PatientRepository
    /// Facturation B2 : tarification, validation, lots et fichier de
    /// télétransmission. Sans serveur, elle refuse plutôt que d'approximer.
    let billing: BillingRepository
    /// Document 606b : instantané figé, remplissage des 278 champs AcroForm,
    /// aplatissement et dépôt privé.
    let documents: B2DocumentRepository
    /// Matérialisation du brouillon : la saisie du parcours devient une facture
    /// serveur, seule capable d'alimenter l'instantané que le moteur remplit.
    let drafts: B2DraftRepository
    /// Tracés de signature : attestation du patient et signature manuelle du
    /// transporteur, trois actifs distincts qui ne se remplacent jamais.
    let signatures: SignatureAssetRepository
    /// Référentiels de caisses et de mutuelles : ce sont eux qui acheminent le
    /// type 2 du flux B2, là où un libellé libre ne le pouvait pas.
    let references: ReferenceRepository

    /// Tout en local : SwiftData et le Trousseau. Comportement d'origine du
    /// prototype, à l'identique.
    static func local(modelContainer: ModelContainer,
                      credentialStore: CredentialStore = KeychainCredentialStore()) -> AppDependencies {
        let context = ModelContext(modelContainer)
        return AppDependencies(
            authentication: SwiftDataAuthenticationRepository(context: context, credentials: credentialStore),
            business: SwiftDataBusinessRepository(context: context),
            seed: SwiftDataDemoSeedService(context: context, credentials: credentialStore),
            patients: SwiftDataPatientRepository(context: context),
            billing: UnavailableBillingRepository(),
            documents: UnavailableB2DocumentRepository(),
            drafts: UnavailableB2DraftRepository(),
            signatures: UnavailableSignatureAssetRepository(),
            references: UnavailableReferenceRepository()
        )
    }

    /// Authentification, tableau de bord et patients servis par Supabase.
    ///
    /// Les douze rubriques restantes sont encore lues depuis SwiftData ou depuis
    /// la mémoire du prototype : leur bascule se fait rubrique par rubrique,
    /// pour que chaque étape reste compilable et vérifiable. Le seed de
    /// démonstration devient un no-op, les données de référence étant créées
    /// côté serveur par `seed.sql`.
    static func supabase(configuration: SupabaseConfiguration,
                         modelContainer: ModelContainer) -> AppDependencies {
        // Un seul client pour toute l'application : c'est lui qui détient la
        // session, et deux clients se retrouveraient désynchronisés.
        let client = SupabaseClient(
            supabaseURL: configuration.url,
            supabaseKey: configuration.anonKey
        )
        let context = ModelContext(modelContainer)
        let localBusiness = SwiftDataBusinessRepository(context: context)
        // Le dépôt local n'est pas remplacé, il devient le cache du dépôt
        // distant : c'est lui qui répond quand le réseau manque.
        let patientCache = SwiftDataPatientRepository(context: context)
        return AppDependencies(
            authentication: SupabaseAuthenticationRepository(client: client),
            business: SupabaseBusinessRepository(client: client, fallback: localBusiness),
            seed: NoOpDemoSeedService(),
            patients: SupabasePatientRepository(client: client, cache: patientCache),
            billing: SupabaseBillingRepository(client: client),
            // Le modèle AcroForm est contrôlé par empreinte au démarrage. S'il
            // manque ou a été substitué, la rubrique documentaire refuse
            // proprement au lieu de produire une facture d'apparence correcte
            // et de contenu déplacé.
            documents: (try? B2FormRenderer()).map {
                SupabaseB2DocumentRepository(client: client, renderer: $0)
            } ?? UnavailableB2DocumentRepository(),
            drafts: SupabaseB2DraftRepository(client: client),
            signatures: SupabaseSignatureAssetRepository(client: client),
            references: SupabaseReferenceRepository(client: client)
        )
    }

    /// Mode distant si la build le demande et que la configuration est lisible.
    ///
    /// Une configuration absente ou invalide fait retomber sur le mode local
    /// plutôt que d'empêcher le lancement : une erreur de configuration ne doit
    /// pas rendre l'application inutilisable, elle doit être visible et
    /// contournable.
    static func resolved(modelContainer: ModelContainer,
                         credentialStore: CredentialStore = KeychainCredentialStore(),
                         bundle: Bundle = .main) -> (dependencies: AppDependencies, warning: String?) {
        guard SupabaseConfiguration.isRemoteEnabled(in: bundle) else {
            return (local(modelContainer: modelContainer, credentialStore: credentialStore), nil)
        }
        do {
            let configuration = try SupabaseConfiguration.fromBundle(bundle)
            return (supabase(configuration: configuration, modelContainer: modelContainer), nil)
        } catch {
            return (
                local(modelContainer: modelContainer, credentialStore: credentialStore),
                error.localizedDescription
            )
        }
    }
}

/// En mode distant, les données de démonstration appartiennent au serveur.
@MainActor
final class NoOpDemoSeedService: DemoSeedService {
    func seedIfNeeded() throws {}
    func resetAndSeed() throws {}
}
