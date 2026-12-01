import SwiftUI
import PDFKit

struct PrototypePrescriptionReviewView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let prescriptionID: UUID?
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void
    @State private var hasValidityEnd = false
    @State private var feedback: String?
    @State private var error: String?
    @FocusState private var labelFocused: Bool

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Text("Vérifiez les informations de la prescription avant de facturer.")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.ink)
                if let feedback { FeedbackBanner(message: feedback, kind: .success) }
            }

            Section("Ordonnance") {
                TextField("Libellé *", text: $store.prescriptionDraft.label)
                    .focused($labelFocused)
                DatePicker("Date *", selection: $store.prescriptionDraft.date, displayedComponents: .date)
                Picker("Patient *", selection: $store.prescriptionDraft.patientID) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.patients) { Text($0.displayName).tag(Optional($0.id)) }
                }
                Picker("Prescripteur du référentiel", selection: Binding(
                    get: { store.prescriptionDraft.prescriberID },
                    set: { store.selectPrescriber($0) }
                )) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.referenceCatalog.prescribers) { item in
                        Text(item.title).tag(Optional(item.id))
                    }
                }
                TextField("Établissement ou cabinet", text: $store.prescriptionDraft.prescriber)
                Picker("Caisse *", selection: Binding(
                    get: { store.prescriptionDraft.fundID },
                    set: { store.selectFund($0) }
                )) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.referenceCatalog.funds) { item in
                        Text(item.title).tag(Optional(item.id))
                    }
                }
                TextField("Libellé de la caisse *", text: $store.prescriptionDraft.fund)
                Stepper("Transports prévus : \(store.prescriptionDraft.plannedTransports)", value: $store.prescriptionDraft.plannedTransports, in: 1...99)
                Toggle("Définir une fin de validité", isOn: $hasValidityEnd)
                if hasValidityEnd {
                    DatePicker("Fin de validité", selection: Binding(
                        get: { store.prescriptionDraft.validityEnd ?? .now },
                        set: { store.prescriptionDraft.validityEnd = $0 }
                    ), displayedComponents: .date)
                }
                if let item = store.prescription(prescriptionID) {
                    DisclosureGroup("Nombre de transports : \(item.completedTransports) (sur \(item.plannedTransports))") {
                        ForEach(store.transports.filter { $0.prescriptionID == item.id }.prefix(5)) { transport in
                            LabeledContent(transport.departureDate.prototypeDay, value: "\(transport.direction) · \(transport.departureDate.prototypeTime)")
                        }
                    }
                }
            }

            Section("Prescripteur et structure") {
                TextField("Nom du prescripteur *", text: $store.prescriptionDraft.prescriberLastName)
                TextField("Prénom du prescripteur *", text: $store.prescriptionDraft.prescriberFirstName)
                TextField("Numéro AM *", text: $store.prescriptionDraft.prescriberAMNumber)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Numéro RPPS *", text: $store.prescriptionDraft.prescriberRPPSNumber)
                    .keyboardType(.numberPad)
                TextField("Raison sociale de la structure *", text: $store.prescriptionDraft.prescriberStructure)
                Picker("Type d’identifiant", selection: $store.prescriptionDraft.prescriberStructureIdentifierType) {
                    ForEach(["AM", "FINESS", "SIRET"], id: \.self) { Text($0) }
                }
                TextField("Identifiant de la structure *", text: $store.prescriptionDraft.prescriberStructureIdentifier)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("N° de prescription en ligne", text: $store.prescriptionDraft.onlinePrescriptionNumber)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }

            Section("Mutuelle") {
                Picker("Mutuelle du référentiel", selection: Binding(
                    get: { store.prescriptionDraft.mutualID },
                    set: { store.selectMutual($0) }
                )) {
                    Text("Aucune").tag(UUID?.none)
                    ForEach(store.referenceCatalog.mutuals) { item in
                        Text(item.title).tag(Optional(item.id))
                    }
                }
                TextField("Mutuelle", text: $store.prescriptionDraft.mutual)
                TextField("N° d’adhérent mutuelle", text: $store.prescriptionDraft.mutualMemberNumber)
            }

            Section("Télétransmission") {
                Button("Appliquer le raccourci ALD") {
                    store.prescriptionDraft.insuranceNature = "10 - Maladie"
                    store.prescriptionDraft.proofNature = "2 - Carte d’assuré social"
                    store.prescriptionDraft.exemptionCode = "4 - Soins conformes au protocole"
                    store.prescriptionDraft.fundShare = 100
                    store.prescriptionDraft.mutualShare = 0
                }
                Picker("Nature d’assurance", selection: $store.prescriptionDraft.insuranceNature) {
                    ForEach(["10 - Maladie", "30 - Maternité", "41 - Accident du travail"], id: \.self) { Text($0) }
                }
                Picker("Nature pièce justificative", selection: $store.prescriptionDraft.proofNature) {
                    ForEach(["2 - Carte d’assuré social", "4 - Carte Vitale", "9 - Service PEC"], id: \.self) { Text($0) }
                }
                Picker("Code d’exonération", selection: $store.prescriptionDraft.exemptionCode) {
                    ForEach(["0 - Pas d’exonération", "4 - Soins conformes au protocole", "8 - Régime exonéré"], id: \.self) { Text($0) }
                }
                Stepper("Part caisse : \(store.prescriptionDraft.fundShare) %", value: $store.prescriptionDraft.fundShare, in: 0...100)
                Stepper("Part mutuelle : \(store.prescriptionDraft.mutualShare) %", value: $store.prescriptionDraft.mutualShare, in: 0...100)
                DatePicker("Date d’accident du travail", selection: .constant(.now), displayedComponents: .date)
                Toggle("Article 115", isOn: .constant(false))
            }

            if let error {
                Section { PrototypeFieldError(message: error) }
            }

            Section {
                Button {
                    savePrescription()
                } label: {
                    Label("Enregistrer la prescription", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    guard let id = savePrescription() else { return }
                    path.append(.pecLogin(id))
                } label: {
                    Label("PEC+", systemImage: "checkmark.shield.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)

                Button {
                    guard let id = savePrescription() else { return }
                    store.prepareInvoice(for: originTransportID)
                    store.invoiceDraft.prescriptionID = id
                    path.append(.invoicePreparation(originTransportID))
                } label: {
                    Label("Préparer la facture", systemImage: "doc.text.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            PrototypeWorkflowToolbar(title: "Prescription", onClose: onClose)
            KeyboardDoneToolbar()
        }
        .onAppear {
            if store.prescriptionDraft.editingID != prescriptionID {
                store.loadPrescriptionDraft(prescriptionID)
            }
            hasValidityEnd = store.prescriptionDraft.validityEnd != nil
        }
    }

    @discardableResult
    private func savePrescription() -> UUID? {
        guard !store.prescriptionDraft.label.trimmed.isEmpty else {
            error = "Le libellé est obligatoire."
            labelFocused = true
            return nil
        }
        guard !store.prescriptionDraft.prescriberAMNumber.trimmed.isEmpty,
              !store.prescriptionDraft.prescriberLastName.trimmed.isEmpty,
              !store.prescriptionDraft.prescriberFirstName.trimmed.isEmpty,
              !store.prescriptionDraft.prescriberRPPSNumber.trimmed.isEmpty,
              !store.prescriptionDraft.prescriberStructureIdentifier.trimmed.isEmpty else {
            error = "Complétez les identifiants AM, RPPS et structure du prescripteur."
            return nil
        }
        error = nil
        let id = store.saveQuickPrescription()
        if id != nil { feedback = "Prescription enregistrée dans la session." }
        return id
    }

    private var originTransportID: UUID? {
        for route in path.reversed() {
            if case let .confirmation(id) = route { return id }
        }
        return nil
    }
}

struct PrototypePECLoginView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let prescriptionID: UUID
    @Binding var path: [PrototypeWorkflowRoute]
    @State private var username = ""
    @State private var password = ""
    @State private var passwordVisible = false
    @State private var error: String?
    @FocusState private var focused: Field?

    enum Field { case username, password }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label("Service PEC+", systemImage: "checkmark.shield.fill")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.blue)
                Text("Connexion mockée au service d’aide à la prise en charge de l’Assurance Maladie.")
                    .foregroundStyle(TSFTheme.secondaryInk)

                VStack(alignment: .leading, spacing: 14) {
                    FormField("Nom d’utilisateur", error: error?.contains("identifiant") == true ? error : nil) {
                        TextField("Identifiant PEC+", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .username)
                    }
                    FormField("Mot de passe", error: error?.contains("mot de passe") == true ? error : nil) {
                        HStack {
                            Group {
                                if passwordVisible { TextField("Mot de passe", text: $password) }
                                else { SecureField("Mot de passe", text: $password) }
                            }
                            .textInputAutocapitalization(.never)
                            .focused($focused, equals: .password)
                            Button { passwordVisible.toggle() } label: {
                                Image(systemName: passwordVisible ? "eye.slash.fill" : "eye.fill")
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(passwordVisible ? "Masquer le mot de passe" : "Afficher le mot de passe")
                        }
                    }
                }
                .tsfCard()

                if let errorMessage = error,
                   !errorMessage.contains("identifiant"),
                   !errorMessage.contains("mot de passe") {
                    FeedbackBanner(message: errorMessage, kind: .error)
                    Button("Réessayer") {
                        error = nil
                        store.pecAction = .idle
                        focused = .username
                    }
                    .buttonStyle(.bordered)
                }

                PrimaryButton(title: "Connexion PEC+", state: store.pecAction, disabled: username.trimmed.isEmpty || password.isEmpty) {
                    authenticate()
                }

                Button {
                    username = "demo-pec"
                    password = "empreinte"
                    authenticate()
                } label: {
                    Label("Connexion par empreinte digitale", systemImage: "touchid")
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 50)
                }
                .buttonStyle(.bordered)

                Text("Astuce de test : utilisez « erreur » comme identifiant pour simuler un échec réseau.")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            .padding(20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationTitle("PEC+")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDoneToolbar() }
        .onDisappear {
            username = ""
            password = ""
            store.clearPECCredentials()
        }
    }

    private func authenticate() {
        guard !store.pecAction.isLoading else { return }
        if username.trimmed.isEmpty {
            error = "L’identifiant est obligatoire."
            focused = .username
            return
        }
        if password.isEmpty {
            error = "Le mot de passe est obligatoire."
            focused = .password
            return
        }
        error = nil
        store.pecAction = .loading
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard username.trimmed.lowercased() != "erreur" else {
                store.pecAction = .failure("Le service PEC+ est momentanément indisponible.")
                error = "Le service PEC+ est momentanément indisponible."
                return
            }
            store.pecAction = .success("Prise en charge reçue.")
            path.append(.pecResult(prescriptionID))
        }
    }
}

struct PrototypePECResultView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let prescriptionID: UUID
    @Binding var path: [PrototypeWorkflowRoute]

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                FeedbackBanner(message: "Une réponse de prise en charge mockée a été reçue.", kind: .success)
            }
            Section("Retour PEC+") {
                TextField("Situation particulière", text: $store.coverageDraft.particularSituation)
                Toggle("Tiers payant AMO", isOn: $store.coverageDraft.thirdPartyAMO)
                Toggle("Tiers payant AMC", isOn: $store.coverageDraft.thirdPartyAMC)
                TextField("Code nature d’assurance", text: $store.coverageDraft.insuranceNatureCode)
                    .keyboardType(.numberPad)
                TextField("Justificatif Exo TM", text: $store.coverageDraft.exemptionProof)
                TextField("Grand régime", text: $store.coverageDraft.mainScheme)
                TextField("Organisme", text: $store.coverageDraft.organization)
                TextField("Entité de gestion", text: $store.coverageDraft.managementEntity)
                Stepper("Taux applicable : \(store.coverageDraft.coverageRate) %", value: $store.coverageDraft.coverageRate, in: 0...100)
            }
            Section {
                Text("Ce taux n’est applicable que si le transport est lié à une situation permettant son remboursement par l’Assurance Maladie obligatoire.")
                    .font(.footnote)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            Section {
                Button {
                    store.coverageDraft.isIntegrated = true
                    store.prepareInvoice(for: originTransportID)
                    store.invoiceDraft.prescriptionID = prescriptionID
                    store.invoiceDraft.pecIntegrated = true
                    path.append(.invoicePreparation(originTransportID))
                } label: {
                    Label("Intégrer et continuer", systemImage: "square.and.arrow.down.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .controlSize(.large)
            }
        }
        .navigationTitle("Retour PEC+")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDoneToolbar() }
    }

    private var originTransportID: UUID? {
        for route in path.reversed() {
            if case let .confirmation(id) = route { return id }
        }
        return nil
    }
}

struct PrototypeInvoicePreparationView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let transportID: UUID?
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void
    @State private var error: String?

    private var eligibleTransports: [PrototypeTransport] {
        store.transports.filter { $0.prescriptionID == store.invoiceDraft.prescriptionID }
    }

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Transporteur — repris automatiquement") {
                LabeledContent("Raison sociale", value: store.companyB2Profile.companyName)
                LabeledContent("Identifiant AM", value: store.companyB2Profile.billingIdentifier)
                LabeledContent("Adresse", value: store.companyB2Profile.address)
                LabeledContent("Cachet", value: store.companyB2Profile.hasConfiguredStamp ? "Configuré" : "Manquant")
                Text("Ces informations sont verrouillées ici. Toute correction se fait depuis Structure.")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            Section("Facturation") {
                DatePicker("Date de facturation *", selection: $store.invoiceDraft.date, displayedComponents: .date)
                Picker("Volet", selection: $store.invoiceDraft.copy) {
                    ForEach(PrototypeInvoiceCopy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Télétransmission", selection: $store.invoiceDraft.transmissionMode) {
                    ForEach(["B2", "SEFi"], id: \.self) { Text($0) }
                }
                Picker("Prescription *", selection: $store.invoiceDraft.prescriptionID) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.prescriptions) { item in
                        Text(item.label).tag(Optional(item.id))
                    }
                }
                .onChange(of: store.invoiceDraft.prescriptionID) { _, _ in
                    store.invoiceDraft.selectedTransportIDs.removeAll()
                }
            }

            Section("Tarification et paiement") {
                Picker("Forfait", selection: $store.invoiceDraft.forfaitCode) {
                    Text("FX1").tag("FX1")
                    Text("FX2").tag("FX2")
                }
                Stepper("Taux de prise en charge : \(store.invoiceDraft.coverageRate) %", value: $store.invoiceDraft.coverageRate, in: 0...100)
                Picker("Dispense d’avance", selection: $store.invoiceDraft.advanceMode) {
                    ForEach(PrototypeAdvanceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Paiement direct", isOn: $store.invoiceDraft.directPayment)
                Toggle("Subrogation autorisée par l’assuré", isOn: $store.invoiceDraft.subrogationAuthorized)
            }

            Section("Transports à facturer") {
                if eligibleTransports.isEmpty {
                    ContentUnavailableView("Aucun transport", systemImage: "car.side", description: Text("Cette prescription ne contient aucun transport."))
                }
                ForEach(eligibleTransports) { item in
                    Toggle(isOn: Binding(
                        get: { store.invoiceDraft.selectedTransportIDs.contains(item.id) },
                        set: { selected in
                            if selected { store.invoiceDraft.selectedTransportIDs.insert(item.id) }
                            else { store.invoiceDraft.selectedTransportIDs.remove(item.id) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(item.direction) · \(item.departureDate.prototypeTime)")
                                .font(.headline)
                            Text("\(item.departureTitle) → \(item.arrivalTitle)")
                                .font(.caption)
                                .foregroundStyle(TSFTheme.secondaryInk)
                            HStack {
                                GuideStatusPill(text: item.isSigned ? "Signé" : "Non signé")
                                Text(item.amount, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
                                    .font(.caption.bold())
                            }
                        }
                    }
                }
            }

            Section {
                PrototypeB2PricingBreakdown(
                    lines: store.pricingPreview(),
                    forfaitCode: store.invoiceDraft.forfaitCode
                )
                Text("Simulation d’interface uniquement. Le backend calculera et figera les montants réglementaires.")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.secondaryInk)
            } header: {
                Text("Ventilation 606b")
            }

            if store.invoiceDraft.pecIntegrated {
                Section { FeedbackBanner(message: "La réponse PEC+ est intégrée à cette facture.", kind: .success) }
            }
            if let error { Section { PrototypeFieldError(message: error) } }

            Section {
                Button {
                    createInvoice()
                } label: {
                    Label("Facturer", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)

                Button {
                    guard let prescriptionID = store.invoiceDraft.prescriptionID else {
                        error = "Sélectionnez une prescription."
                        return
                    }
                    path.append(.pecLogin(prescriptionID))
                } label: {
                    Label("PEC+ et facturer", systemImage: "checkmark.shield.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
            }
            .controlSize(.large)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { PrototypeWorkflowToolbar(title: "Nouvelle facture", onClose: onClose) }
        .onAppear {
            if store.invoiceDraft.prescriptionID == nil || (transportID != nil && !store.invoiceDraft.selectedTransportIDs.contains(transportID!)) {
                store.prepareInvoice(for: transportID)
            }
        }
    }

    private func createInvoice() {
        guard store.invoiceDraft.prescriptionID != nil else {
            error = "Sélectionnez une prescription."
            return
        }
        guard !store.invoiceDraft.selectedTransportIDs.isEmpty else {
            error = "Sélectionnez au moins un transport."
            return
        }
        guard let id = store.createInvoice() else {
            error = "La facture temporaire n’a pas pu être créée."
            return
        }
        error = nil
        path.append(.invoiceDetail(id))
    }
}

struct PrototypeB2PricingBreakdown: View {
    let lines: [PrototypeB2PricingLine]
    let forfaitCode: String

    private var totalBase: Int { lines.reduce(0) { $0 + $1.baseCents } }
    private var totalOrganisme: Int { lines.reduce(0) { $0 + $1.organismeCents } }
    private var totalAssure: Int { lines.reduce(0) { $0 + $1.insuredCents } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow {
                    Text("Code").gridColumnAlignment(.leading)
                    Text("Dépense")
                    Text("Organisme")
                    Text("Assuré")
                }
                .font(.caption2.bold())
                .foregroundStyle(TSFTheme.secondaryInk)

                Divider().gridCellColumns(4)

                ForEach(lines) { line in
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.code == .forfait ? forfaitCode : line.code.rawValue)
                                .font(.caption.bold())
                            Text(line.code.title)
                                .font(.caption2)
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                        .gridColumnAlignment(.leading)
                        Text(money(line.baseCents))
                        Text(money(line.organismeCents))
                        Text(money(line.insuredCents))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(line.isBalanced ? TSFTheme.ink : TSFTheme.danger)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(line.code.title), dépense \(money(line.baseCents)), organisme \(money(line.organismeCents)), assuré \(money(line.insuredCents))")
                }

                Divider().gridCellColumns(4)

                GridRow {
                    Text("Total").font(.caption.bold()).gridColumnAlignment(.leading)
                    Text(money(totalBase))
                    Text(money(totalOrganisme))
                    Text(money(totalAssure))
                }
                .font(.caption.bold().monospacedDigit())
                }
                .frame(minWidth: 490)
            }
            .accessibilityLabel("Ventilation tarifaire de la facture")

            Label(
                lines.allSatisfy(\.isBalanced)
                    ? "Chaque dépense est égale à la somme des deux parts."
                    : "Une ligne présente un écart de ventilation.",
                systemImage: lines.allSatisfy(\.isBalanced) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .font(.caption)
            .foregroundStyle(lines.allSatisfy(\.isBalanced) ? TSFTheme.forest : TSFTheme.danger)
        }
    }

    private func money(_ cents: Int) -> String {
        (Double(cents) / 100).formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
    }
}

struct PrototypeInvoiceDetailView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let invoiceID: UUID
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void
    @State private var tab = "Paiements"
    @State private var validationError: String?

    private var issues: [PrototypeB2Issue] { store.b2Issues(for: invoiceID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let invoice = store.invoice(invoiceID) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Facture temporaire")
                                .font(.largeTitle.bold())
                            Text(invoice.number)
                                .font(.caption.monospaced())
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                        Spacer()
                        GuideStatusPill(text: invoice.status)
                    }

                    Picker("Informations", selection: $tab) {
                        Text("Paiements").tag("Paiements")
                        Text("Transport").tag("Transport")
                        Text("Tarification").tag("Tarification")
                    }
                    .pickerStyle(.segmented)

                    detail(invoice)

                    VStack(alignment: .leading, spacing: 12) {
                        Label("Contrôle avant génération", systemImage: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(issues.isEmpty ? TSFTheme.forest : TSFTheme.warning)
                        if issues.isEmpty {
                            FeedbackBanner(message: "Tous les champs nécessaires au formulaire 606b sont disponibles.", kind: .success)
                        } else {
                            Text("Corrigez les informations dans leur fiche source. Le brouillon de facture sera conservé.")
                                .font(.subheadline)
                                .foregroundStyle(TSFTheme.secondaryInk)
                            ForEach(PrototypeB2IssueModule.allCases) { module in
                                let moduleIssues = issues.filter { $0.module == module }
                                if !moduleIssues.isEmpty {
                                    Text(module.rawValue)
                                        .font(.caption.bold())
                                        .foregroundStyle(TSFTheme.forest)
                                        .padding(.top, 4)
                                    ForEach(moduleIssues) { issue in
                                        Button {
                                            open(issue.target)
                                        } label: {
                                            HStack(alignment: .top, spacing: 12) {
                                                Image(systemName: "arrowshape.turn.up.right.circle.fill")
                                                    .foregroundStyle(TSFTheme.forest)
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(issue.title).font(.subheadline.bold())
                                                    Text(issue.detail)
                                                        .font(.caption)
                                                        .foregroundStyle(TSFTheme.secondaryInk)
                                                        .multilineTextAlignment(.leading)
                                                    Text(issue.fieldKey)
                                                        .font(.caption2.monospaced())
                                                        .foregroundStyle(TSFTheme.secondaryInk.opacity(0.75))
                                                }
                                                Spacer()
                                            }
                                            .frame(minHeight: 44)
                                        }
                                        .buttonStyle(.plain)
                                        if issue.id != moduleIssues.last?.id { Divider() }
                                    }
                                }
                            }
                        }
                    }
                    .tsfCard(padding: 16)

                    if let validationError {
                        FeedbackBanner(message: validationError, kind: .error)
                    }

                    Button {
                        if store.finalizeInvoice(invoiceID) {
                            validationError = nil
                            path.append(.pdf(invoiceID))
                        } else {
                            validationError = "Complétez les éléments signalés avant de valider la facture."
                        }
                    } label: {
                        Label("Valider et afficher le document", systemImage: "doc.richtext.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .controlSize(.large)
                    .disabled(!issues.isEmpty)

                    // La ventilation affichée provient du barème conventionnel
                    // dès que l'aperçu a été préparé : elle n'est plus un
                    // exemple d'interface.
                    Text("Les montants sont calculés par le barème conventionnel côté serveur. L’aperçu affiche la facture réellement produite.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                } else {
                    ContentUnavailableView("Facture introuvable", systemImage: "doc.badge.ellipsis")
                }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { PrototypeWorkflowToolbar(title: "Facture", onClose: onClose) }
    }

    @ViewBuilder
    private func detail(_ invoice: PrototypeInvoice) -> some View {
        switch tab {
        case "Paiements":
            VStack(spacing: 0) {
                PrototypeValueRow(label: "Date de facturation", value: invoice.date.prototypeDay)
                PrototypeValueRow(label: "Patient", value: store.patient(invoice.patientID)?.displayName ?? "Patient")
                PrototypeValueRow(label: "Total", value: invoice.total.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))
                PrototypeValueRow(label: "Solde dû", value: invoice.balance.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))), danger: invoice.balance > 0)
                PrototypeValueRow(label: "Part organisme", value: invoice.insurerShare.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))
                PrototypeValueRow(label: "Part assuré", value: invoice.patientShare.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))
                PrototypeValueRow(label: "Dispense d’avance", value: invoice.advanceMode.rawValue)
                PrototypeValueRow(label: "Paiement direct", value: invoice.directPayment ? "Oui" : "Non")
                PrototypeValueRow(label: "Subrogation", value: invoice.subrogationAuthorized ? "Autorisée" : "Non autorisée")
                PrototypeValueRow(label: "PEC+", value: invoice.pecIntegrated ? "Intégrée" : "Non interrogée")
                PrototypeValueRow(label: "Volet", value: invoice.copy.rawValue)
                PrototypeValueRow(label: "Télétransmission", value: invoice.transmissionMode)
                PrototypeValueRow(label: "Modèle figé", value: B2FormTemplateDescriptor.current.version)
                PrototypeValueRow(label: "Documents", value: "\(invoice.documentPageCount) page(s), dont \(invoice.annexSheetCount) annexe(s)")
                PrototypeValueRow(label: "Transporteur", value: store.companyB2Profile.companyName)
                PrototypeValueRow(label: "Identifiant AM", value: store.companyB2Profile.billingIdentifier)
            }
            .tsfCard(padding: 0)
        case "Transport":
            VStack(spacing: 0) {
                ForEach(invoice.transportIDs, id: \.self) { id in
                    if let transport = store.transport(id) {
                        PrototypeValueRow(label: "Date", value: transport.departureDate.prototypeDay)
                        PrototypeValueRow(label: "Sens", value: transport.direction)
                        PrototypeValueRow(label: "Départ", value: transport.departureTitle)
                        PrototypeValueRow(label: "Horaire", value: "\(transport.departureDate.prototypeTime) → \(transport.arrivalDate.prototypeTime)")
                        PrototypeValueRow(label: "Adresses", value: "\(transport.departureAddress) → \(transport.arrivalAddress)")
                        PrototypeValueRow(label: "INSEE", value: "\(transport.departureINSEE) → \(transport.arrivalINSEE)")
                        PrototypeValueRow(label: "FINESS", value: "\(transport.departureFINESS.isEmpty ? "—" : transport.departureFINESS) → \(transport.arrivalFINESS.isEmpty ? "—" : transport.arrivalFINESS)")
                        PrototypeValueRow(label: "Conducteur", value: transport.driver)
                        PrototypeValueRow(label: "Véhicule / ADS", value: "\(transport.vehicleRegistration) · \(transport.adsNumber)")
                        PrototypeValueRow(label: "Majoration", value: transport.majoration)
                        PrototypeValueRow(label: "Voyageurs", value: "\(transport.passengerCount)")
                        PrototypeValueRow(label: "Trajet seul ≥ 30 km", value: transport.soloOver30KM ? "Oui" : "Non")
                        PrototypeValueRow(label: "Abattement partagé", value: "\(transport.sharedDiscountPercent) %")
                        PrototypeValueRow(label: "Distance", value: "\(transport.distance.formatted()) km")
                        PrototypeValueRow(label: "Retour hospitalier à vide", value: transport.emptyHospitalReturn ? "Oui" : "Non")
                        PrototypeValueRow(label: "Tarif kilométrique", value: transport.kilometerRate.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))
                        PrototypeValueRow(label: "Supplément local", value: "\(transport.localSupplementCode) · \(transport.supplementDetails.isEmpty ? "Aucun" : transport.supplementDetails)")
                        PrototypeValueRow(label: "Télépéage / péage", value: "\(transport.tollBadgeNumber.isEmpty ? "—" : transport.tollBadgeNumber) · \(transport.toll.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))")
                        PrototypeValueRow(label: "TPMR", value: transport.isTPMR ? "Oui" : "Non")
                    }
                }
            }
            .tsfCard(padding: 0)
        default:
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Forfait \(invoice.forfaitCode)").font(.headline)
                    Spacer()
                    Text("Prise en charge \(invoice.coverageRate) %")
                        .font(.caption.bold())
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                PrototypeB2PricingBreakdown(lines: invoice.pricingLines, forfaitCode: invoice.forfaitCode)
            }
            .tsfCard(padding: 16)
        }
    }

    private func open(_ target: PrototypeB2IssueTarget) {
        switch target {
        case .company:
            path.append(.companyB2)
        case let .patient(id):
            path.append(.patientB2(id))
        case let .prescription(id):
            store.loadPrescriptionDraft(id)
            path.append(.prescriptionReview(id))
        case let .transport(id):
            store.loadTransportB2Draft(id)
            path.append(.transportB2(id))
        case let .invoicePricing(id):
            path.append(.invoicePricing(id))
        case let .patientSignature(id):
            path.append(.signature(id))
        case let .carrierSignature(id):
            path.append(.carrierSignature(id))
        }
    }
}

struct PrototypeCompanyB2SettingsView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = PrototypeB2CompanyProfile()
    @State private var didLoad = false
    @State private var error: String?
    let onSaved: (() -> Void)?

    init(onSaved: (() -> Void)? = nil) {
        self.onSaved = onSaved
    }

    var body: some View {
        Form {
            Section {
                FeedbackBanner(
                    message: "Ces informations sont reprises sur chaque facture. Elles ne sont jamais ressaisies pendant la facturation.",
                    kind: .info
                )
            }
            Section("Transporteur") {
                TextField("Raison sociale *", text: $draft.companyName)
                TextField("Adresse de facturation *", text: $draft.address, axis: .vertical)
                    .lineLimit(2...4)
                TextField("Numéro AM / identifiant de facturation *", text: $draft.billingIdentifier)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Lieu de signature par défaut *", text: $draft.defaultSignaturePlace)
            }
            Section("B2 et numérotation") {
                Picker("Mode de télétransmission", selection: $draft.transmissionMode) {
                    Text("B2").tag("B2")
                    Text("SEFi").tag("SEFi")
                }
                TextField("Prochaine facture", text: $draft.nextInvoiceNumber)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }
            Section("Cachet de l’entreprise") {
                Toggle("Cachet configuré", isOn: $draft.hasConfiguredStamp)
                if draft.hasConfiguredStamp {
                    TextField("Libellé du cachet", text: $draft.stampLabel)
                    VStack(spacing: 5) {
                        Text(draft.stampLabel.trimmed.isEmpty ? draft.companyName : draft.stampLabel)
                            .font(.headline)
                        Text(draft.billingIdentifier)
                            .font(.caption.monospaced())
                        Text(draft.address)
                            .font(.caption2)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(TSFTheme.forest)
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(12)
                    .background(TSFTheme.forest.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).stroke(TSFTheme.forest, style: StrokeStyle(lineWidth: 2, dash: [5])) }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Aperçu du cachet de l’entreprise")
                } else {
                    ContentUnavailableView("Aucun cachet", systemImage: "seal", description: Text("Le backend stockera l’actif privé lorsqu’il sera connecté."))
                }
            }
            Section("Tarifs conventionnels") {
                TextField("Forfait FX1", text: $draft.fx1Amount).keyboardType(.decimalPad)
                TextField("Forfait FX2", text: $draft.fx2Amount).keyboardType(.decimalPad)
                TextField("Supplément local par défaut", text: $draft.localSupplementAmount).keyboardType(.decimalPad)
            }
            if let error { Section { PrototypeFieldError(message: error) } }
        }
        .navigationTitle("Profil B2 de la structure")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Enregistrer", action: save).fontWeight(.bold) }
            KeyboardDoneToolbar()
        }
        .onAppear {
            guard !didLoad else { return }
            draft = store.companyB2Profile
            didLoad = true
        }
    }

    private func save() {
        guard !draft.companyName.trimmed.isEmpty,
              !draft.address.trimmed.isEmpty,
              !draft.billingIdentifier.trimmed.isEmpty,
              !draft.defaultSignaturePlace.trimmed.isEmpty,
              !draft.hasConfiguredStamp || !draft.stampLabel.trimmed.isEmpty else {
            error = "Complétez les champs obligatoires du profil transporteur."
            return
        }
        store.companyB2Profile = draft
        store.feedback = "Profil B2 de la structure enregistré dans la session."
        onSaved?()
        dismiss()
    }
}

struct PrototypePatientB2SourceView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let patientID: UUID
    @State private var details = PrototypeB2PatientDetails()
    @State private var hasBirthDate = false
    @State private var birthDate = Date.now
    @State private var didLoad = false
    @State private var error: String?

    var body: some View {
        Form {
            if let patient = store.patient(patientID) {
                Section("Bénéficiaire") {
                    LabeledContent("Identité", value: patient.displayName)
                    TextField("NIR *", text: $details.beneficiaryNIR)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Toggle("Date de naissance connue", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker("Date de naissance *", selection: $birthDate, in: ...Date.now, displayedComponents: .date)
                    }
                }
            }
            Section("Centre payeur") {
                TextField("Nom du centre *", text: $details.paymentCenterName)
                TextField("Numéro du centre *", text: $details.paymentCenterNumber)
                    .keyboardType(.numbersAndPunctuation)
            }
            Section("Assuré") {
                Toggle("Assuré différent du bénéficiaire", isOn: $details.hasDifferentInsured)
                if details.hasDifferentInsured {
                    TextField("Nom de l’assuré *", text: $details.insuredLastName)
                    TextField("Prénom de l’assuré", text: $details.insuredFirstName)
                    TextField("Nom de naissance de l’assuré", text: $details.insuredBirthName)
                    TextField("NIR de l’assuré *", text: $details.insuredNIR)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
            }
            if let patient = store.patient(patientID) {
                Section("Accident causé par un tiers") {
                    LabeledContent("Déclaration", value: patient.thirdPartyAccident ? "Oui" : "Non")
                    if let date = patient.thirdPartyAccidentOn {
                        LabeledContent("Date", value: date.prototypeDay)
                    }
                    Text("La déclaration principale reste modifiable depuis la fiche Patient.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            if let error { Section { PrototypeFieldError(message: error) } }
        }
        .navigationTitle("Source Patient / Assuré")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Enregistrer", action: save).fontWeight(.bold) }
            KeyboardDoneToolbar()
        }
        .onAppear {
            guard !didLoad else { return }
            details = store.b2PatientDetails(for: patientID)
            if let storedDate = details.beneficiaryBirthDate ?? store.patient(patientID)?.birthDate {
                birthDate = storedDate
                hasBirthDate = true
            }
            didLoad = true
        }
    }

    private func save() {
        do {
            guard let normalized = try NIR.validate(details.beneficiaryNIR) else {
                error = "Le NIR du bénéficiaire est obligatoire."
                return
            }
            details.beneficiaryNIR = normalized
            if details.hasDifferentInsured {
                guard !details.insuredLastName.trimmed.isEmpty,
                      let insuredNIR = try NIR.validate(details.insuredNIR) else {
                    error = "Complétez le nom et le NIR de l’assuré."
                    return
                }
                details.insuredNIR = insuredNIR
            }
        } catch {
            self.error = "Vérifiez le format du NIR saisi."
            return
        }
        guard hasBirthDate,
              !details.paymentCenterName.trimmed.isEmpty,
              !details.paymentCenterNumber.trimmed.isEmpty else {
            error = "La date de naissance et le centre payeur sont obligatoires."
            return
        }
        details.beneficiaryBirthDate = birthDate
        store.saveB2PatientDetails(details, for: patientID)
        dismiss()
    }
}

struct PrototypeTransportB2SourceView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let transportID: UUID
    @State private var error: String?

    var body: some View {
        @Bindable var store = store
        Form {
            if let item = store.transport(transportID) {
                Section {
                    LabeledContent("Trajet", value: "\(item.departureTitle) → \(item.arrivalTitle)")
                }
            }
            Section("Horaires et adresses") {
                DatePicker("Départ *", selection: $store.transportB2Draft.departureDate)
                TextField("Adresse de départ *", text: $store.transportB2Draft.departureAddress, axis: .vertical)
                DatePicker("Arrivée *", selection: $store.transportB2Draft.arrivalDate)
                TextField("Adresse d’arrivée *", text: $store.transportB2Draft.arrivalAddress, axis: .vertical)
            }
            Section("Codes géographiques") {
                TextField("INSEE départ *", text: $store.transportB2Draft.departureINSEE).keyboardType(.numberPad)
                TextField("FINESS départ", text: $store.transportB2Draft.departureFINESS).keyboardType(.numberPad)
                TextField("INSEE arrivée *", text: $store.transportB2Draft.arrivalINSEE).keyboardType(.numberPad)
                TextField("FINESS arrivée", text: $store.transportB2Draft.arrivalFINESS).keyboardType(.numberPad)
            }
            Section("Véhicule et convention") {
                TextField("Conducteur *", text: $store.transportB2Draft.driver)
                TextField("Immatriculation *", text: $store.transportB2Draft.vehicleRegistration)
                    .textInputAutocapitalization(.characters)
                TextField("Numéro ADS *", text: $store.transportB2Draft.adsNumber)
                    .textInputAutocapitalization(.characters)
                Picker("Majoration", selection: $store.transportB2Draft.majoration) {
                    ForEach(["Aucune", "Nuit", "Dimanche / jour férié"], id: \.self) { Text($0) }
                }
                Toggle("Trajet seul ≥ 30 km", isOn: $store.transportB2Draft.soloOver30KM)
                Stepper("Abattement partagé : \(store.transportB2Draft.sharedDiscountPercent) %", value: $store.transportB2Draft.sharedDiscountPercent, in: 0...100, step: 5)
                Toggle("Retour hospitalier à vide", isOn: $store.transportB2Draft.emptyHospitalReturn)
            }
            Section("Tarifs et frais") {
                TextField("Distance parcourue *", text: $store.transportB2Draft.distance).keyboardType(.decimalPad)
                Stepper("Nombre de voyageurs : \(store.transportB2Draft.passengerCount)", value: $store.transportB2Draft.passengerCount, in: 1...8)
                TextField("Tarif kilométrique *", text: $store.transportB2Draft.kilometerRate).keyboardType(.decimalPad)
                Picker("Code du supplément local", selection: $store.transportB2Draft.localSupplementCode) {
                    ForEach(["Aucun", "SX1", "DROM"], id: \.self) { Text($0) }
                }
                TextField("Détail du supplément local", text: $store.transportB2Draft.supplementDetails)
                TextField("Montant du supplément", text: $store.transportB2Draft.supplementAmount).keyboardType(.decimalPad)
                TextField("Numéro de télépéage", text: $store.transportB2Draft.tollBadgeNumber)
                TextField("Montant du péage", text: $store.transportB2Draft.tollAmount).keyboardType(.decimalPad)
                Toggle("Transport TPMR", isOn: $store.transportB2Draft.isTPMR)
            }
            if let error { Section { PrototypeFieldError(message: error) } }
        }
        .navigationTitle("Source Transport B2")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Enregistrer", action: save).fontWeight(.bold) }
            KeyboardDoneToolbar()
        }
        .onAppear {
            if store.transportB2Draft.transportID != transportID {
                store.loadTransportB2Draft(transportID)
            }
        }
    }

    private func save() {
        guard !store.transportB2Draft.departureINSEE.trimmed.isEmpty,
              !store.transportB2Draft.arrivalINSEE.trimmed.isEmpty,
              !store.transportB2Draft.departureAddress.trimmed.isEmpty,
              !store.transportB2Draft.arrivalAddress.trimmed.isEmpty,
              store.transportB2Draft.arrivalDate > store.transportB2Draft.departureDate,
              !store.transportB2Draft.driver.trimmed.isEmpty,
              !store.transportB2Draft.vehicleRegistration.trimmed.isEmpty,
              !store.transportB2Draft.adsNumber.trimmed.isEmpty,
              let distance = Double(store.transportB2Draft.distance.replacingOccurrences(of: ",", with: ".")), distance > 0,
              let rate = Double(store.transportB2Draft.kilometerRate.replacingOccurrences(of: ",", with: ".")), rate > 0 else {
            error = "Complétez les horaires, adresses, codes INSEE, conducteur, véhicule, distance, ADS et tarif kilométrique."
            return
        }
        if store.transportB2Draft.localSupplementCode != "Aucun" {
            guard !store.transportB2Draft.supplementDetails.trimmed.isEmpty,
                  let amount = Double(store.transportB2Draft.supplementAmount.replacingOccurrences(of: ",", with: ".")),
                  amount > 0 else {
                error = "Complétez le détail et le montant du supplément local."
                return
            }
        }
        if store.saveTransportB2Draft() { dismiss() }
    }
}

struct PrototypeInvoicePricingSourceView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let invoiceID: UUID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let invoice = store.invoice(invoiceID) {
                    PrototypeSectionTitle(title: "Ventilation de la facture", systemImage: "eurosign.circle.fill")
                    Text("Les cinq composantes correspondent exactement à la grille du formulaire 606b. Les valeurs restent mockées jusqu’au branchement du moteur tarifaire.")
                        .font(.subheadline)
                        .foregroundStyle(TSFTheme.secondaryInk)

                    PrototypeB2PricingBreakdown(lines: invoice.pricingLines, forfaitCode: invoice.forfaitCode)
                        .tsfCard(padding: 16)

                    Button {
                        store.recalculatePricing(for: invoiceID)
                    } label: {
                        Label("Recalculer la simulation", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .controlSize(.large)

                    Button("Retour au contrôle") { dismiss() }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                } else {
                    ContentUnavailableView("Facture introuvable", systemImage: "doc.badge.ellipsis")
                }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationTitle("Source Tarification")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrototypeCarrierSignatureView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let invoiceID: UUID
    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var place = ""
    @State private var date = Date.now

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PrototypeSectionTitle(title: "Signature du transporteur", systemImage: "signature")
                Text("Cette signature est distincte de l’attestation du patient et sera appliquée uniquement à cette facture.")
                    .foregroundStyle(TSFTheme.secondaryInk)
                TextField("Fait à", text: $place)
                    .textFieldStyle(.roundedBorder)
                DatePicker("Le", selection: $date, displayedComponents: .date)
                Canvas { context, _ in
                    for stroke in strokes + (currentStroke.isEmpty ? [] : [currentStroke]) {
                        guard let first = stroke.first else { continue }
                        var path = Path()
                        path.move(to: first)
                        for point in stroke.dropFirst() { path.addLine(to: point) }
                        context.stroke(path, with: .color(TSFTheme.ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 320)
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(TSFTheme.gold.opacity(0.65)) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { currentStroke.append($0.location) }
                    .onEnded { _ in
                        if !currentStroke.isEmpty { strokes.append(currentStroke) }
                        currentStroke = []
                    })
                .accessibilityLabel("Zone de signature du transporteur")

                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        strokes.removeAll()
                        currentStroke.removeAll()
                    } label: {
                        Label("Effacer", systemImage: "eraser.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.signCarrierInvoice(invoiceID, place: place, date: date, strokes: strokes)
                        dismiss()
                    } label: {
                        Label("Valider", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .disabled(strokes.isEmpty || place.trimmed.isEmpty)
                }
                .controlSize(.large)
            }
            .padding(20)
        }
        .background(PageBackground())
        .navigationTitle("Signer la facture")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let invoice = store.invoice(invoiceID) {
                place = invoice.carrierSignaturePlace.trimmed.isEmpty
                    ? store.companyB2Profile.defaultSignaturePlace
                    : invoice.carrierSignaturePlace
                date = invoice.carrierSignatureDate
                strokes = invoice.carrierSignature.points
            } else {
                place = store.companyB2Profile.defaultSignaturePlace
            }
        }
    }
}

struct PrototypeInvoicePDFView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let invoiceID: UUID
    let onClose: () -> Void
    @State private var page = 0
    @State private var showsPrintOptions = false
    @State private var feedback: String?
    @State private var zoom = 1.0

    private let template = B2FormTemplateDescriptor.current

    private var invoice: PrototypeInvoice? { store.invoice(invoiceID) }
    private var templateURL: URL? {
        Bundle.main.url(forResource: template.resourceName, withExtension: "pdf")
    }

    /// Le document rempli par le moteur, quand il a pu être produit.
    private var rendered: PDFDocument? {
        store.renderedInvoicePDF.flatMap(PDFDocument.init(data:))
    }

    /// Le nombre de pages vient du DOCUMENT quand il existe, et de la règle
    /// d'annexes sinon : un aperçu qui annoncerait trois pages pour un document
    /// qui n'en porte qu'une mentirait sur ce qui sera transmis.
    private var pageCount: Int {
        if let rendered { return max(1, rendered.pageCount) }
        return max(1, invoice?.documentPageCount ?? 1)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Label("Modèle officiel \(template.version)", systemImage: "checkmark.seal.fill")
                    .font(.caption.bold())
                    .foregroundStyle(TSFTheme.forest)
                Spacer()
                GuideStatusPill(text: invoice?.status ?? "Brouillon")
            }
            .padding(.horizontal, 16)

            if let feedback {
                FeedbackBanner(message: feedback, kind: .success)
                    .padding(.horizontal, 16)
            }
            // Le document se prépare sur le serveur : ce qui échoue doit se
            // lire, sans quoi un fond vierge passerait pour un formulaire vide.
            switch store.documentState {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Préparation de la facture…").font(.caption)
                }
                .padding(.horizontal, 16)
            case let .failure(message):
                FeedbackBanner(message: message, kind: .error)
                    .padding(.horizontal, 16)
            default:
                EmptyView()
            }
            TabView(selection: $page) {
                ForEach(0..<pageCount, id: \.self) { pageIndex in
                    Group {
                        if let data = store.renderedInvoicePDF {
                            PrototypeOfficialPDFPageView(
                                source: .rendered(data),
                                sourcePageIndex: pageIndex,
                                zoom: zoom
                            )
                        } else if let templateURL {
                            PrototypeOfficialPDFPageView(
                                source: .blank(templateURL),
                                sourcePageIndex: pageIndex == 0 ? 0 : 1,
                                zoom: zoom
                            )
                            .overlay(alignment: .topTrailing) {
                                if pageIndex > 0 {
                                    Text("Feuillet \(pageIndex) / \(invoice?.annexSheetCount ?? 0)")
                                        .font(.caption.bold().monospacedDigit())
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(.thinMaterial, in: Capsule())
                                        .padding(12)
                                }
                            }
                        } else {
                            ContentUnavailableView(
                                "Formulaire indisponible",
                                systemImage: "doc.badge.ellipsis",
                                description: Text("La ressource \(template.resourceName).pdf est absente de l’application.")
                            )
                        }
                    }
                    .tag(pageIndex)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Le document est préparé à l'ouverture de l'aperçu, et non à la
            // validation : l'utilisateur doit pouvoir VOIR sa facture avant de
            // la figer.
            .task(id: invoiceID) { await store.prepareDocument(invoiceID) }

            HStack {
                Label("\(min(page + 1, pageCount)) sur \(pageCount)", systemImage: "doc.on.doc")
                Spacer()
                // Le partage opère désormais sur le document RÉEL. Il reste
                // absent tant que l'aperçu n'a rien produit : proposer de
                // partager un fond vierge n'aurait aucun sens.
                if let data = store.renderedInvoicePDF {
                    ShareLink(item: data,
                              preview: SharePreview("\(invoice?.number ?? "Facture").pdf")) {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Partager la facture")
                }
                Button { showsPrintOptions = true } label: {
                    Image(systemName: "printer.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Imprimer")
                .disabled(store.renderedInvoicePDF == nil)
            }
            .padding(.horizontal, 18)

            HStack(spacing: 12) {
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $zoom, in: 0.75...1.50, step: 0.05)
                    .accessibilityLabel("Zoom du document")
                    .accessibilityValue("\(Int(zoom * 100)) pour cent")
                Image(systemName: "plus.magnifyingglass")
                Text("\(Int(zoom * 100)) %")
                    .font(.caption.monospacedDigit())
                    .frame(width: 48)
            }
            .padding(.horizontal, 18)
        }
        .padding(.vertical, 12)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(invoice?.number ?? "Facture")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer", action: onClose) } }
        .confirmationDialog("Imprimer", isPresented: $showsPrintOptions, titleVisibility: .visible) {
            Button("Tous les documents") { feedback = "Impression de tous les documents simulée." }
            Button("Uniquement la facture") { feedback = "Impression de la facture simulée." }
            Button("Uniquement les annexes") { feedback = "Impression des annexes simulée." }
            Button("Annuler", role: .cancel) {}
        }
        .onChange(of: pageCount) { _, newValue in
            page = min(page, max(0, newValue - 1))
        }
    }
}

/// Lecteur du fond officiel uniquement. Le PDF n'est jamais modifié ni rempli
/// par cette vue : le document final viendra du moteur backend via une URL
/// privée une fois l'intégration réalisée.
private struct PrototypeOfficialPDFPageView: UIViewRepresentable {
    /// D'où viennent les pages affichées.
    ///
    /// `.blank` est le fond officiel du bundle, en lecture seule — le
    /// comportement d'origine, conservé comme repli. `.rendered` est le
    /// document réellement rempli par le moteur depuis l'instantané serveur.
    enum Source: Equatable {
        case blank(URL)
        case rendered(Data)
    }

    let source: Source
    let sourcePageIndex: Int
    let zoom: Double

    final class Coordinator {
        var loadedSource: Source?
        var document: PDFDocument?
        var pageIndex = -1
        var zoom = -1.0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor.secondarySystemGroupedBackground
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        view.autoScales = true
        return view
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        if context.coordinator.loadedSource != source {
            context.coordinator.loadedSource = source
            context.coordinator.document = switch source {
            case let .blank(url):    PDFDocument(url: url)
            case let .rendered(data): PDFDocument(data: data)
            }
            pdfView.document = context.coordinator.document
            context.coordinator.pageIndex = -1
        }

        let availablePages = context.coordinator.document?.pageCount ?? 0
        let safePageIndex = min(max(0, sourcePageIndex), max(0, availablePages - 1))
        if context.coordinator.pageIndex != safePageIndex,
           let page = context.coordinator.document?.page(at: safePageIndex) {
            context.coordinator.pageIndex = safePageIndex
            pdfView.go(to: page)
        }

        if context.coordinator.zoom != zoom {
            context.coordinator.zoom = zoom
            DispatchQueue.main.async {
                let fitted = pdfView.scaleFactorForSizeToFit
                guard fitted > 0 else { return }
                pdfView.minScaleFactor = fitted * 0.75
                pdfView.maxScaleFactor = fitted * 3
                pdfView.scaleFactor = fitted * zoom
            }
        }
    }
}
