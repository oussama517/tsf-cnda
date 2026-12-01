import SwiftUI

private enum RegistrationField: Hashable {
    case firstName, lastName, email, phone
    case password, passwordConfirmation
    case companyName, siret, address, postalCode, city, activities
}

struct RegistrationView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: RegistrationField?
    @State private var errors: [FieldKey: String] = [:]
    @State private var showsAbandonAlert = false

    var body: some View {
        @Bindable var store = store

        ZStack {
            PageBackground()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        ScreenIntro(
                            eyebrow: store.registrationStep.eyebrow,
                            title: store.registrationStep.title,
                            subtitle: subtitle
                        )

                        progressIndicator

                        if case let .failure(message) = store.registrationAction {
                            FeedbackBanner(message: message, kind: .error)
                        }

                        if store.restoredSensitiveFields && store.registrationStep != .personal && store.registrationDraft.password.isEmpty {
                            FeedbackBanner(
                                message: "Pour votre sécurité, ressaisissez votre mot de passe après cette reprise.",
                                kind: .info
                            )
                        }

                        Group {
                            switch store.registrationStep {
                            case .personal:
                                personalFields
                            case .security:
                                securityFields
                            case .company:
                                companyFields
                            }
                        }
                        .tsfCard()

                        actionButtons(proxy: proxy)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    handleBack()
                } label: {
                    Label(store.registrationStep == .personal ? "Accueil" : "Étape précédente", systemImage: "chevron.left")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Quitter", role: .destructive) { requestExit() }
            }
            KeyboardDoneToolbar()
        }
        .alert("Voulez-vous abandonner vos modifications ?", isPresented: $showsAbandonAlert) {
            Button("Continuer l’édition", role: .cancel) {}
            Button("Abandonner", role: .destructive) { store.abandonRegistration() }
        } message: {
            Text("Les informations saisies dans ce brouillon seront supprimées.")
        }
        .onChange(of: store.registrationDraft.password) { _, newValue in
            if !newValue.isEmpty { store.restoredSensitiveFields = false }
        }
    }

    private var subtitle: String {
        switch store.registrationStep {
        case .personal: "Commençons par les informations nécessaires pour vous contacter."
        case .security: "Choisissez un mot de passe fiable pour protéger votre espace."
        case .company: "Ajoutez les informations utilisées pour votre activité de transport."
        }
    }

    private var progressIndicator: some View {
        HStack(spacing: 8) {
            ForEach(RegistrationStep.allCases, id: \.rawValue) { step in
                Capsule()
                    .fill(step.rawValue <= store.registrationStep.rawValue ? TSFTheme.forest : TSFTheme.line)
                    .frame(height: 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("Progression de l’inscription")
        .accessibilityValue(store.registrationStep.eyebrow)
    }

    private var personalFields: some View {
        @Bindable var store = store

        return VStack(spacing: 18) {
            FormField("Prénom", error: errors[.firstName]) {
                TextField("Camille", text: $store.registrationDraft.firstName)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .focused($focusedField, equals: .firstName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .lastName }
            }
            .id(RegistrationField.firstName)

            FormField("Nom", error: errors[.lastName]) {
                TextField("Martin", text: $store.registrationDraft.lastName)
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .focused($focusedField, equals: .lastName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .email }
            }
            .id(RegistrationField.lastName)

            FormField("Adresse e-mail", error: errors[.email]) {
                TextField("camille@exemple.fr", text: $store.registrationDraft.email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .phone }
            }
            .id(RegistrationField.email)

            FormField("Téléphone", error: errors[.phone]) {
                TextField("06 12 34 56 78", text: $store.registrationDraft.phone)
                    .textContentType(.telephoneNumber)
                    .keyboardType(.phonePad)
                    .focused($focusedField, equals: .phone)
            }
            .id(RegistrationField.phone)
        }
    }

    private var securityFields: some View {
        @Bindable var store = store

        return VStack(spacing: 18) {
            PasswordFormField(
                title: "Mot de passe",
                placeholder: "8 caractères minimum",
                text: $store.registrationDraft.password,
                error: errors[.password],
                field: RegistrationField.password,
                focus: $focusedField,
                onSubmit: { focusedField = .passwordConfirmation }
            )
            .id(RegistrationField.password)

            PasswordFormField(
                title: "Confirmation du mot de passe",
                placeholder: "Répétez votre mot de passe",
                text: $store.registrationDraft.passwordConfirmation,
                error: errors[.passwordConfirmation],
                field: RegistrationField.passwordConfirmation,
                focus: $focusedField,
                submitLabel: .done,
                onSubmit: { focusedField = nil }
            )
            .id(RegistrationField.passwordConfirmation)

            Label("Au moins 8 caractères, avec une lettre et un chiffre.", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(TSFTheme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var companyFields: some View {
        @Bindable var store = store

        return VStack(spacing: 18) {
            FormField("Raison sociale", error: errors[.companyName]) {
                TextField("TSF Mobilité Santé", text: $store.registrationDraft.companyName)
                    .textContentType(.organizationName)
                    .focused($focusedField, equals: .companyName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .siret }
            }
            .id(RegistrationField.companyName)

            FormField("SIRET", error: errors[.siret]) {
                TextField("12345678900012", text: $store.registrationDraft.siret)
                    .keyboardType(.numberPad)
                    .focused($focusedField, equals: .siret)
            }
            .id(RegistrationField.siret)

            FormField("Adresse", error: errors[.address]) {
                TextField("12 rue de la Santé", text: $store.registrationDraft.address)
                    .textContentType(.streetAddressLine1)
                    .focused($focusedField, equals: .address)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .postalCode }
            }
            .id(RegistrationField.address)

            HStack(alignment: .top, spacing: 12) {
                FormField("Code postal", error: errors[.postalCode]) {
                    TextField("75000", text: $store.registrationDraft.postalCode)
                        .textContentType(.postalCode)
                        .keyboardType(.numberPad)
                        .focused($focusedField, equals: .postalCode)
                }
                .id(RegistrationField.postalCode)

                FormField("Ville", error: errors[.city]) {
                    TextField("Paris", text: $store.registrationDraft.city)
                        .textContentType(.addressCity)
                        .textInputAutocapitalization(.words)
                        .focused($focusedField, equals: .city)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                }
                .id(RegistrationField.city)
            }

            FormField("Activité", error: errors[.activities]) {
                ViewThatFits {
                    HStack(spacing: 8) { activityButtons }
                    VStack(alignment: .leading, spacing: 8) { activityButtons }
                }
                .padding(.vertical, 8)
            }
            .id(RegistrationField.activities)
        }
    }

    @ViewBuilder
    private var activityButtons: some View {
        @Bindable var store = store

        ForEach(TransportActivity.allCases) { activity in
            let selected = store.registrationDraft.activities.contains(activity)
            Button {
                if selected {
                    store.registrationDraft.activities.remove(activity)
                } else {
                    store.registrationDraft.activities.insert(activity)
                }
            } label: {
                Label(activity.rawValue, systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? .white : TSFTheme.forest)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(selected ? TSFTheme.forest : TSFTheme.mint,
                                in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityValue(selected ? "Sélectionné" : "Non sélectionné")
        }
    }

    private func actionButtons(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 12) {
            PrimaryButton(
                title: store.registrationStep == .company ? "Créer mon compte" : "Continuer",
                state: store.registrationAction,
                disabled: store.registrationAction.isLoading
            ) {
                validateCurrentStep(proxy: proxy)
            }

            if store.registrationStep != .personal {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut) {
                        store.registrationStep = RegistrationStep(rawValue: store.registrationStep.rawValue - 1) ?? .personal
                        errors = [:]
                        focusedField = nil
                    }
                } label: {
                    Label("Étape précédente", systemImage: "arrow.left")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(TSFTheme.forest)
                .padding(.vertical, 8)
            }
        }
    }

    private func validateCurrentStep(proxy: ScrollViewProxy) {
        guard !store.registrationAction.isLoading else { return }
        focusedField = nil

        let validation: [FieldKey: String]
        let firstField: RegistrationField?
        switch store.registrationStep {
        case .personal:
            validation = Validator.personal(store.registrationDraft)
            firstField = [.firstName, .lastName, .email, .phone].first { validation[fieldKey(for: $0)] != nil }
        case .security:
            validation = Validator.security(store.registrationDraft)
            firstField = [.password, .passwordConfirmation].first { validation[fieldKey(for: $0)] != nil }
        case .company:
            validation = Validator.company(store.registrationDraft)
            firstField = [.companyName, .siret, .address, .postalCode, .city, .activities].first { validation[fieldKey(for: $0)] != nil }
        }

        errors = validation
        if let firstField {
            focus(firstField, proxy: proxy)
            return
        }

        if store.registrationStep == .company {
            let securityErrors = Validator.security(store.registrationDraft)
            if !securityErrors.isEmpty {
                store.registrationStep = .security
                errors = securityErrors
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    focus(securityErrors[.password] == nil ? .passwordConfirmation : .password, proxy: proxy)
                }
                return
            }
            Task {
                if let failedKey = await store.completeRegistration() {
                    let message: String
                    if case let .failure(value) = store.registrationAction {
                        message = value
                    } else {
                        message = "Vérifiez cette information."
                    }
                    errors[failedKey] = message
                    if let failedField = registrationField(for: failedKey) {
                        try? await Task.sleep(for: .milliseconds(180))
                        focus(failedField, proxy: proxy)
                    }
                }
            }
        } else {
            withAnimation(reduceMotion ? nil : .easeInOut) {
                store.registrationStep = RegistrationStep(rawValue: store.registrationStep.rawValue + 1) ?? .company
                errors = [:]
                focusedField = nil
            }
        }
    }

    private func fieldKey(for field: RegistrationField) -> FieldKey {
        switch field {
        case .firstName: .firstName
        case .lastName: .lastName
        case .email: .email
        case .phone: .phone
        case .password: .password
        case .passwordConfirmation: .passwordConfirmation
        case .companyName: .companyName
        case .siret: .siret
        case .address: .address
        case .postalCode: .postalCode
        case .city: .city
        case .activities: .activities
        }
    }

    private func registrationField(for key: FieldKey) -> RegistrationField? {
        switch key {
        case .firstName: .firstName
        case .lastName: .lastName
        case .email: .email
        case .phone: .phone
        case .password: .password
        case .passwordConfirmation: .passwordConfirmation
        case .companyName: .companyName
        case .siret: .siret
        case .address: .address
        case .postalCode: .postalCode
        case .city: .city
        case .activities: .activities
        case .identifier, .forgotEmail: nil
        // La fiche patient n'a pas de champ correspondant dans l'inscription.
        case .nir, .birthDate: nil
        }
    }

    private func focus(_ field: RegistrationField, proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.25)) {
            proxy.scrollTo(field, anchor: .center)
        }
        focusedField = field == .activities ? nil : field
        UIAccessibility.post(notification: .announcement, argument: "Veuillez corriger le champ indiqué.")
    }

    private func handleBack() {
        if store.registrationStep == .personal {
            requestExit()
        } else {
            store.registrationStep = RegistrationStep(rawValue: store.registrationStep.rawValue - 1) ?? .personal
            errors = [:]
            focusedField = nil
        }
    }

    private func requestExit() {
        if store.registrationDraft.hasEdits {
            showsAbandonAlert = true
        } else {
            store.route = .welcome
        }
    }
}
