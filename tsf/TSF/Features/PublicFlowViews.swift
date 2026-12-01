import SwiftUI

struct SplashView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        ZStack {
            PageBackground()

            VStack(spacing: 20) {
                TSFLogoView(size: 112)
                    .scaleEffect(reduceMotion ? 1 : (appeared ? 1 : 0.92))
                    .opacity(appeared ? 1 : 0)

                Text("Mobilité santé")
                    .font(.system(.title3, design: .rounded, weight: .medium))
                    .foregroundStyle(TSFTheme.secondaryInk)
                    .opacity(appeared ? 1 : 0)
            }
        }
        .task {
            withAnimation(.easeOut(duration: reduceMotion ? 0.25 : 0.7)) {
                appeared = true
            }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 700 : 1450))
            store.finishSplash()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("TSF, ouverture de l’application")
    }
}

struct WelcomeView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ZStack {
            PageBackground()

            ScrollView {
                VStack(spacing: 34) {
                    Spacer(minLength: 70)

                    VStack(spacing: 24) {
                        TSFLogoView(size: 106)
                        VStack(spacing: 9) {
                            Text("TSF")
                                .font(.system(size: 42, weight: .black, design: .rounded))
                                .foregroundStyle(TSFTheme.ink)
                            Text("La mobilité santé, simplement.")
                                .font(.title3)
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                    }

                    VStack(spacing: 13) {
                        PrimaryButton(title: "Créer un compte") {
                            store.startRegistration()
                        }

                        SecondaryButton(title: "Se connecter") {
                            store.route = .login
                        }
                    }
                    .tsfCard()

                    Label("Données de démonstration uniquement", systemImage: "lock.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)

                    Spacer(minLength: 30)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationBarBackButtonHidden()
    }
}

