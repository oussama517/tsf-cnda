import SwiftUI

private enum LoginField: Hashable { case identifier, password }

struct LoginView: View {
    @Environment(AppStore.self) private var store
    @FocusState private var focusedField: LoginField?
    @State private var identifierError: String?
    @State private var passwordError: String?
    @State private var biometricMessage: String?

    var body: some View {
        @Bindable var store = store
        ZStack {
            PageBackground()
            ScrollView {
                VStack(spacing: 24) {
                    TSFLogoView(size: 64, showsWordmark: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ScreenIntro(eyebrow: "Espace professionnel", title: "Bon retour",
                                subtitle: "Connectez-vous avec un compte enregistré sur cet iPhone.")

                    VStack(spacing: 18) {
                        if case let .success(message) = store.registrationAction {
                            FeedbackBanner(message: message, kind: .success)
                        }
                        if case let .success(message) = store.databaseResetAction {
                            FeedbackBanner(message: message, kind: .success)
                        } else if case let .failure(message) = store.databaseResetAction {
                            FeedbackBanner(message: message, kind: .error)
                        }
                        if let message = store.databaseErrorMessage {
                            FeedbackBanner(message: message, kind: .error)
                        }

                        FormField("Identifiant ou e-mail", error: identifierError) {
                            TextField("demo ou vous@exemple.fr", text: $store.loginDraft.identifier)
                                .textContentType(.username)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($focusedField, equals: .identifier)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .password }
                        }

                        PasswordFormField(title: "Mot de passe", placeholder: "Votre mot de passe",
                                          text: $store.loginDraft.password, error: passwordError,
                                          field: LoginField.password, focus: $focusedField,
                                          submitLabel: .go, onSubmit: submit)

                        if case let .failure(message) = store.loginAction {
                            FeedbackBanner(message: message, kind: .error)
                        }

                        PrimaryButton(title: "Connexion", state: store.loginAction,
                                      disabled: store.loginDraft.identifier.trimmed.isEmpty || store.loginDraft.password.isEmpty) {
                            submit()
                        }

                        Button("Mot de passe oublié ?") { store.openForgotPassword() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TSFTheme.forest)
                            .frame(minHeight: 44)

                        Divider()

                        SecondaryButton(title: "Créer un compte") {
                            store.startRegistration()
                        }

                        Button {
                            biometricMessage = "La fenêtre Face ID est prête. Elle sera activée après une première connexion réussie et la validation de la session par le backend."
                        } label: {
                            Label("Connexion avec Face ID", systemImage: "faceid")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(TSFTheme.forest)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 48)
                                .background(TSFTheme.mint, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)

                        Button("Réinitialiser Face ID") {
                            biometricMessage = "Les préférences biométriques seront effacées localement lorsque le service d’authentification final sera branché."
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TSFTheme.secondaryInk)
                        .frame(minHeight: 44)
                    }
                    .tsfCard()

                    VStack(spacing: 10) {
                        Label("Compte local de démonstration", systemImage: "externaldrive.fill.badge.checkmark")
                            .font(.subheadline.weight(.semibold))
                        Text("demo@tsf.fr  ·  TSFdemo2026!")
                            .font(.system(.footnote, design: .monospaced, weight: .medium))
                            .textSelection(.enabled)
                        Button("Utiliser le compte démo") {
                            store.loginDraft = LoginDraft(identifier: "demo", password: "TSFdemo2026!")
                            identifierError = nil
                            passwordError = nil
                        }
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(TSFTheme.forest)
                        .frame(minHeight: 36)
                    }
                    .foregroundStyle(TSFTheme.secondaryInk)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .background(TSFTheme.mint.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 26)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { store.route = .welcome } label: { Label("Accueil", systemImage: "chevron.left") }
            }
            KeyboardDoneToolbar()
        }
        .onChange(of: store.loginDraft.identifier) { _, _ in identifierError = nil }
        .onChange(of: store.loginDraft.password) { _, _ in passwordError = nil }
        .alert("Authentification biométrique", isPresented: Binding(
            get: { biometricMessage != nil },
            set: { if !$0 { biometricMessage = nil } }
        )) {
            Button("Compris", role: .cancel) { biometricMessage = nil }
        } message: {
            Text(biometricMessage ?? "")
        }
    }

    private func submit() {
        guard !store.loginAction.isLoading else { return }
        identifierError = nil
        passwordError = nil
        if store.loginDraft.identifier.trimmed.isEmpty {
            identifierError = "Renseignez votre identifiant ou votre e-mail."
            focusedField = .identifier
            return
        }
        if store.loginDraft.password.isEmpty {
            passwordError = "Renseignez votre mot de passe."
            focusedField = .password
            return
        }
        focusedField = nil
        Task {
            if !(await store.authenticate()) {
                passwordError = "Vérifiez ce mot de passe ou réessayez."
                focusedField = .password
                UIAccessibility.post(notification: .announcement, argument: "La connexion a échoué.")
            }
        }
    }
}

private enum ForgotField: Hashable { case email, password, confirmation }

struct ForgotPasswordView: View {
    @Environment(AppStore.self) private var store
    @FocusState private var focusedField: ForgotField?
    @State private var emailError: String?
    @State private var passwordError: String?
    @State private var confirmationError: String?

    var body: some View {
        @Bindable var store = store
        ZStack {
            PageBackground()
            ScrollView {
                VStack(spacing: 24) {
                    TSFLogoView(size: 64, showsWordmark: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ScreenIntro(eyebrow: "Assistance", title: title, subtitle: subtitle)

                    VStack(spacing: 18) {
                        switch store.passwordResetStep {
                        case .request:
                            emailRequest
                        case .createNew:
                            newPasswordForm
                        case .linkSent, .unknownAccount:
                            // Même écran dans les deux cas, et c'est voulu : ne
                            // pas laisser deviner si l'adresse est enregistrée.
                            instructionsSentState
                        }

                        SecondaryButton(title: "Retour vers la connexion") { store.returnToLogin() }
                    }
                    .tsfCard()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 26)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    if store.passwordResetStep == .request { store.returnToLogin() }
                    else { store.restartPasswordReset() }
                } label: {
                    Label(store.passwordResetStep == .request ? "Connexion" : "Adresse e-mail", systemImage: "chevron.left")
                }
            }
            KeyboardDoneToolbar()
        }
        .onChange(of: store.forgotEmail) { _, _ in emailError = nil }
        .onChange(of: store.passwordResetDraft.password) { _, _ in passwordError = nil }
        .onChange(of: store.passwordResetDraft.confirmation) { _, _ in confirmationError = nil }
    }

    private var title: String {
        store.passwordResetStep == .createNew ? "Nouveau mot de passe" : "Mot de passe oublié ?"
    }

    private var subtitle: String {
        store.passwordResetStep == .createNew
            ? "Choisissez un nouveau mot de passe pour ce compte local."
            : "Indiquez l’adresse e-mail enregistrée dans la base locale TSF."
    }

    private var emailRequest: some View {
        @Bindable var store = store
        return Group {
            FormField("Adresse e-mail", error: emailError) {
                TextField("demo@tsf.fr", text: $store.forgotEmail)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .email)
                    .submitLabel(.send)
                    .onSubmit(submitEmail)
            }
            PrimaryButton(title: "Vérifier l’adresse", state: store.forgotAction,
                          disabled: store.forgotEmail.trimmed.isEmpty) { submitEmail() }
        }
    }

    private var newPasswordForm: some View {
        @Bindable var store = store
        return Group {
            if case let .success(message) = store.forgotAction {
                FeedbackBanner(message: message, kind: .success)
            } else if case let .failure(message) = store.forgotAction {
                FeedbackBanner(message: message, kind: .error)
            }
            PasswordFormField(title: "Nouveau mot de passe", placeholder: "8 caractères minimum",
                              text: $store.passwordResetDraft.password, error: passwordError,
                              field: ForgotField.password, focus: $focusedField,
                              onSubmit: { focusedField = .confirmation })
            PasswordFormField(title: "Confirmation", placeholder: "Répétez le mot de passe",
                              text: $store.passwordResetDraft.confirmation, error: confirmationError,
                              field: ForgotField.confirmation, focus: $focusedField,
                              submitLabel: .done, onSubmit: submitNewPassword)
            PrimaryButton(title: "Enregistrer le nouveau mot de passe", state: store.forgotAction,
                          disabled: store.passwordResetDraft.password.isEmpty || store.passwordResetDraft.confirmation.isEmpty) {
                submitNewPassword()
            }
        }
    }

    private var instructionsSentState: some View {
        Group {
            if case let .success(message) = store.forgotAction {
                FeedbackBanner(message: message, kind: .success)
            }
            Text("Revenez à la connexion ou essayez une autre adresse si nécessaire.")
                .font(.subheadline)
                .foregroundStyle(TSFTheme.secondaryInk)
                .multilineTextAlignment(.center)
            SecondaryButton(title: "Essayer une autre adresse") { store.restartPasswordReset() }
        }
    }

    private func submitEmail() {
        guard !store.forgotAction.isLoading else { return }
        emailError = nil
        guard Validator.isValidEmail(store.forgotEmail) else {
            emailError = "Saisissez une adresse e-mail valide."
            focusedField = .email
            return
        }
        focusedField = nil
        Task { _ = await store.requestPasswordReset() }
    }

    private func submitNewPassword() {
        guard !store.forgotAction.isLoading else { return }
        passwordError = nil
        confirmationError = nil
        guard Validator.isValidPassword(store.passwordResetDraft.password) else {
            passwordError = "Utilisez au moins 8 caractères, avec une lettre et un chiffre."
            focusedField = .password
            return
        }
        guard store.passwordResetDraft.password == store.passwordResetDraft.confirmation else {
            confirmationError = "Les mots de passe ne correspondent pas."
            focusedField = .confirmation
            return
        }
        focusedField = nil
        Task { _ = await store.completePasswordReset() }
    }
}
