import SwiftUI
import SwiftData

@main
struct TSFApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let modelContainer: ModelContainer
    @State private var store: AppStore

    init() {
        do {
            let container = try DatabaseFactory.make()
            modelContainer = container
            // Local ou distant selon la configuration de la build. Une
            // configuration illisible fait retomber sur le mode local plutôt
            // que d'empêcher le lancement.
            let resolved = AppDependencies.resolved(modelContainer: container)
            let store = AppStore(dependencies: resolved.dependencies)
            if let warning = resolved.warning {
                store.databaseErrorMessage = warning
            }
            _store = State(initialValue: store)
        } catch {
            fatalError("Impossible d’initialiser la base TSF: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .modelContainer(modelContainer)
                .tint(TSFTheme.forest)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive || phase == .background {
                store.persistProgress()
            }
        }
    }
}

private struct RootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.isShowingSplash {
                SplashView()
                    .transition(.opacity)
            } else {
                NavigationStack {
                    destination
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: store.isShowingSplash)
        // Reprise de la session distante : elle demande un aller-retour réseau
        // et ne peut donc pas se faire dans l'initialiseur du store.
        .task { await store.start() }
    }

    @ViewBuilder
    private var destination: some View {
        switch store.route {
        case .splash:
            SplashView()
        case .welcome:
            WelcomeView()
        case .registration:
            RegistrationView()
        case .login:
            LoginView()
        case .forgotPassword:
            ForgotPasswordView()
        case .authenticated:
            AuthenticatedShellView()
        }
    }
}
