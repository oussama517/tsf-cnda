import SwiftUI

struct PrototypePatientsModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @State private var query = ""
    @State private var filter: StatusFilter = .all
    @State private var editingPatient: PatientRecord?
    @State private var presentsNewPatient = false
    @State private var presentsScanner = false
    @State private var pendingDeletion: PatientRecord?

    enum StatusFilter: Hashable, CaseIterable {
        case all
        case status(PatientRecordStatus)

        static var allCases: [StatusFilter] { [.all] + PatientRecordStatus.allCases.map(StatusFilter.status) }

        var label: String {
            switch self {
            case .all: "Tous"
            case let .status(value): value.label
            }
        }

        func accepts(_ patient: PatientRecord) -> Bool {
            switch self {
            case .all: true
            case let .status(value): patient.status == value
            }
        }
    }

    private var filtered: [PatientRecord] {
        store.patients.filter { filter.accepts($0) && $0.matches(query) }
    }

    var body: some View {
        List {
            GuideModuleHeader(
                title: "Patients",
                subtitle: "Assurés, ayants droit et accès rapide à la création d’une course.",
                icon: "person.2.fill",
                primaryTitle: "Nouveau patient",
                secondaryTitle: "Scanner",
                primaryAction: { presentsNewPatient = true },
                secondaryAction: { presentsScanner = true }
            )
            .prototypeListHeader()

            if case let .failure(message) = store.patientsState {
                FeedbackBanner(message: message, kind: .error)
                    .prototypeListRow()
            } else if store.patientsSource == .cache, !store.patients.isEmpty {
                // Afficher des fiches périmées sans le dire serait pire que ne
                // rien afficher : l'utilisateur agirait dessus en confiance.
                FeedbackBanner(
                    message: "Copie locale. Les modifications faites ailleurs n’apparaissent pas encore.",
                    kind: .info
                )
                .prototypeListRow()
            } else if let feedback = store.feedback {
                FeedbackBanner(message: feedback, kind: .success)
                    .prototypeListRow()
            }

            GuideSearchField(placeholder: "Nom, NIR ou ville…", query: $query)
                .prototypeListRow()

            Picker("Filtrer", selection: $filter) {
                ForEach(StatusFilter.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .prototypeListRow()

            if store.patientsState.isLoading && store.patients.isEmpty {
                HStack { Spacer(); ProgressView("Chargement des fiches…"); Spacer() }
                    .prototypeListRow()
            } else if filtered.isEmpty {
                if query.isEmpty && store.patients.isEmpty {
                    ContentUnavailableView(
                        "Aucun patient",
                        systemImage: "person.2",
                        description: Text("Créez une première fiche pour commencer un transport.")
                    )
                    .prototypeListRow()
                } else {
                    ContentUnavailableView.search(text: query)
                        .prototypeListRow()
                }
            }

            ForEach(filtered) { patient in
                PatientCard(patient: patient)
                    .contentShape(Rectangle())
                    .onTapGesture { editingPatient = patient }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { editingPatient = patient } label: { Label("Modifier", systemImage: "pencil") }.tint(.blue)
                        Button { store.startTransport(patientID: patient.id) } label: { Label("Transport", systemImage: "car.side.fill") }.tint(TSFTheme.forest)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { pendingDeletion = patient } label: { Label("Supprimer", systemImage: "trash") }
                    }
                    .prototypeListRow(vertical: 6)
            }
        }
        .prototypeListStyle()
        .refreshable { await store.loadPatients() }
        .sheet(item: $editingPatient) { patient in
            PrototypePatientEditor(patient: patient)
        }
        .sheet(isPresented: $presentsNewPatient) {
            PrototypePatientEditor(patient: nil)
        }
        .confirmationDialog(
            "Supprimer la fiche de \(pendingDeletion?.displayName ?? "") ?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button("Supprimer", role: .destructive) {
                if let id = pendingDeletion?.id {
                    Task { await store.deletePatient(id) }
                }
                pendingDeletion = nil
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("La suppression est définitive. Elle est refusée si des transports référencent encore cette fiche.")
        }
        .alert("Scanner une Carte Vitale", isPresented: $presentsScanner) {
            Button("Ouvrir une fiche pré-remplie") {
                // Aucune lecture réelle n'est encore spécifiée : la vidéo montre
                // un bouton, la spécification écrite dit « scan simulé » sans
                // préciser ce qui est lu. On ouvre donc l'éditeur au lieu
                // d'enregistrer une fiche inventée, qui partirait au serveur.
                presentsNewPatient = true
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("La lecture de la carte n’est pas encore spécifiée. Cette action ouvre simplement une nouvelle fiche.")
        }
    }
}

private struct PatientCard: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let patient: PatientRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(patient.displayName).font(.headline)
                    Text(birthLine)
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                GuideStatusPill(text: patient.status.label)
            }
            Text(nirLine)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(patient.nir == nil ? TSFTheme.secondaryInk.opacity(0.7) : TSFTheme.secondaryInk)
            Divider()
            HStack {
                Label(patient.city.isEmpty ? "Ville non renseignée" : patient.city, systemImage: "mappin.and.ellipse")
                Spacer()
                Button("Créer un transport") { store.startTransport(patientID: patient.id) }
                    .font(.caption.bold())
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
            }
            .font(.caption)
        }
        .tsfCard(padding: 16)
    }

    private var birthLine: String {
        guard let birthDate = patient.birthDate else { return "Date de naissance non renseignée" }
        guard let age = patient.age else { return birthDate.prototypeDay }
        return "\(age) ans · \(birthDate.prototypeDay)"
    }

    private var nirLine: String {
        guard let nir = patient.nir else { return "NIR non renseigné" }
        return NIR.formatted(nir)
    }
}

private struct PrototypePatientEditor: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let patient: PatientRecord?
    @State private var firstName: String
    @State private var lastName: String
    @State private var birthName: String
    @State private var hasBirthDate: Bool
    @State private var birthDate: Date
    @State private var nir: String
    @State private var phone: String
    @State private var city: String
    @State private var paymentCenter: String
    @State private var paymentCenterNumber = ""
    @State private var mutualSection: String
    @State private var hasDifferentInsured = false
    @State private var insuredLastName = ""
    @State private var insuredFirstName = ""
    @State private var insuredBirthName = ""
    @State private var insuredNIR = ""
    @State private var status: PatientRecordStatus
    @State private var thirdPartyAccident: Bool
    @State private var accidentDate: Date
    @State private var error: String?
    @State private var isSaving = false
    @State private var didLoadB2Details = false
    @FocusState private var focused: FieldKey?

    init(patient: PatientRecord?) {
        self.patient = patient
        _firstName = State(initialValue: patient?.firstName ?? "")
        _lastName = State(initialValue: patient?.lastName ?? "")
        _birthName = State(initialValue: patient?.birthName ?? "")
        _hasBirthDate = State(initialValue: patient?.birthDate != nil)
        _birthDate = State(initialValue: patient?.birthDate
            ?? Calendar.current.date(byAdding: .year, value: -40, to: .now) ?? .now)
        _nir = State(initialValue: patient?.nir.map(NIR.formatted) ?? "")
        _phone = State(initialValue: patient?.phone ?? "")
        _city = State(initialValue: patient?.city ?? "")
        _paymentCenter = State(initialValue: patient?.paymentCenter ?? "")
        _mutualSection = State(initialValue: patient?.mutualSection ?? "")
        _status = State(initialValue: patient?.status ?? .incomplet)
        _thirdPartyAccident = State(initialValue: patient?.thirdPartyAccident ?? false)
        _accidentDate = State(initialValue: patient?.thirdPartyAccidentOn ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identité") {
                    TextField("Nom *", text: $lastName).focused($focused, equals: .lastName)
                    TextField("Prénom *", text: $firstName).focused($focused, equals: .firstName)
                    TextField("Nom de naissance", text: $birthName)
                    Toggle("Date de naissance connue", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker("Date de naissance", selection: $birthDate,
                                   in: ...Date.now, displayedComponents: .date)
                    }
                }
                Section {
                    TextField("NIR", text: $nir)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .focused($focused, equals: .nir)
                } header: {
                    Text("Numéro d’immatriculation")
                } footer: {
                    // Le formulaire 606b réserve deux cases distinctes : le
                    // numéro et sa clé. Les deux longueurs sont acceptées, mais
                    // la clé, si elle est saisie, est vérifiée.
                    Text("13 caractères, ou 15 avec la clé de contrôle. La clé est vérifiée à l’enregistrement.")
                }
                Section("Coordonnées") {
                    TextField("Téléphone", text: $phone).keyboardType(.phonePad)
                    TextField("Ville", text: $city)
                }
                Section("Prise en charge") {
                    TextField("Centre de paiement", text: $paymentCenter)
                    TextField("Numéro du centre de paiement", text: $paymentCenterNumber)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("Section mutualiste", text: $mutualSection)
                    Picker("Statut du dossier", selection: $status) {
                        ForEach(PatientRecordStatus.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                Section {
                    Toggle("L’assuré est différent du bénéficiaire", isOn: $hasDifferentInsured)
                    if hasDifferentInsured {
                        TextField("Nom de l’assuré *", text: $insuredLastName)
                        TextField("Prénom de l’assuré", text: $insuredFirstName)
                        TextField("Nom de naissance de l’assuré", text: $insuredBirthName)
                        TextField("NIR de l’assuré *", text: $insuredNIR)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Assuré")
                } footer: {
                    Text("Ces informations alimentent les champs bénéficiaire et assuré du formulaire B2.")
                }
                Section {
                    Toggle("Accident causé par un tiers", isOn: $thirdPartyAccident)
                    if thirdPartyAccident {
                        DatePicker("Date de l’accident", selection: $accidentDate,
                                   in: ...Date.now, displayedComponents: .date)
                    }
                } footer: {
                    Text("Reporté sur la facture 606b lorsque la case est cochée.")
                }
                if let error { Section { PrototypeFieldError(message: error) } }
            }
            .disabled(isSaving)
            .navigationTitle(patient == nil ? "Nouveau patient" : "Modifier le patient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Enregistrer") { Task { await save() } }.fontWeight(.bold)
                    }
                }
                KeyboardDoneToolbar()
            }
            .onAppear {
                guard !didLoadB2Details, let patient else { return }
                let details = store.b2PatientDetails(for: patient.id)
                if !details.paymentCenterName.trimmed.isEmpty {
                    paymentCenter = details.paymentCenterName
                }
                paymentCenterNumber = details.paymentCenterNumber
                hasDifferentInsured = details.hasDifferentInsured
                insuredLastName = details.insuredLastName
                insuredFirstName = details.insuredFirstName
                insuredBirthName = details.insuredBirthName
                insuredNIR = details.insuredNIR
                didLoadB2Details = true
            }
        }
    }

    /// Le brouillon n'est jamais perdu : en cas de refus, la feuille reste
    /// ouverte avec la saisie intacte et le champ fautif ciblé.
    private func save() async {
        error = nil
        if hasDifferentInsured {
            guard !insuredLastName.trimmed.isEmpty else {
                error = "Le nom de l’assuré est obligatoire."
                return
            }
            do {
                _ = try NIR.validate(insuredNIR)
            } catch {
                self.error = "Le NIR de l’assuré est invalide."
                return
            }
        }
        let recordID = patient?.id ?? UUID()
        let draft = PatientRecord(
            id: recordID,
            companyID: patient?.companyID ?? UUID(),
            firstName: firstName,
            lastName: lastName,
            birthName: birthName,
            nir: nir.trimmed.isEmpty ? nil : nir,
            birthDate: hasBirthDate ? birthDate : nil,
            phone: phone,
            city: city,
            paymentCenter: paymentCenter,
            mutualSection: mutualSection,
            status: status,
            insuredID: patient?.insuredID,
            thirdPartyAccident: thirdPartyAccident,
            thirdPartyAccidentOn: thirdPartyAccident ? accidentDate : nil
        )

        do {
            _ = try draft.validated()
        } catch let failure as PatientValidationError {
            error = failure.errorDescription
            focused = failure.field
            return
        } catch {
            self.error = error.localizedDescription
            return
        }

        isSaving = true
        let saved = await store.savePatient(draft)
        isSaving = false
        if saved {
            store.saveB2PatientDetails(
                PrototypeB2PatientDetails(
                    beneficiaryNIR: NIR.normalized(nir) ?? "",
                    beneficiaryBirthDate: hasBirthDate ? birthDate : nil,
                    paymentCenterName: paymentCenter.trimmed,
                    paymentCenterNumber: paymentCenterNumber.trimmed,
                    hasDifferentInsured: hasDifferentInsured,
                    insuredLastName: insuredLastName.trimmed,
                    insuredFirstName: insuredFirstName.trimmed,
                    insuredBirthName: insuredBirthName.trimmed,
                    insuredNIR: NIR.normalized(insuredNIR) ?? ""
                ),
                for: recordID
            )
            dismiss()
        } else if case let .failure(message) = store.patientsState {
            error = message
        }
    }
}

struct PrototypeTransportsModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @State private var query = ""
    @State private var filter = "Tous"
    @State private var pendingDeletion: PrototypeTransport?

    private var filtered: [PrototypeTransport] {
        store.transports.sorted { $0.departureDate < $1.departureDate }.filter { item in
            let patientName = store.patient(item.patientID)?.displayName ?? ""
            let matchesQuery = query.isEmpty || patientName.localizedCaseInsensitiveContains(query) || item.label.localizedCaseInsensitiveContains(query)
            let matchesFilter = filter == "Tous" || (filter == "Signés" && item.isSigned) || (filter == "Non signés" && !item.isSigned) || (filter == "Retours" && item.direction == "Retour")
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(title: "Transports", subtitle: "Courses chronologiques, signatures et préparation de la facturation.", icon: "car.side.fill", primaryTitle: "Créer un transport", primaryAction: { store.startTransport() })
                .prototypeListHeader()
            HStack {
                Spacer()
                Menu {
                    Button("Transport Aller", systemImage: "arrow.right") { store.startTransport() }
                    Button("Aller / Retour", systemImage: "arrow.left.arrow.right") {
                        store.startTransport()
                        store.feedback = "Le retour sera proposé après l’enregistrement de l’aller."
                    }
                    Button("Transport Retour", systemImage: "arrow.left") {
                        store.startTransport()
                        store.transportDraft.direction = "Retour"
                    }
                } label: {
                    Label("Création rapide", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.bordered)
                .tint(TSFTheme.forest)
            }
            .prototypeListRow()
            if let feedback = store.feedback { FeedbackBanner(message: feedback, kind: .success).prototypeListRow() }
            GuideSearchField(placeholder: "Patient ou libellé…", query: $query).prototypeListRow()
            Picker("Filtrer", selection: $filter) {
                ForEach(["Tous", "Signés", "Non signés", "Retours"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .prototypeListRow()

            ForEach(filtered) { item in
                PrototypeTransportCard(item: item)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { store.editTransport(item.id) } label: { Label("Modifier", systemImage: "pencil") }.tint(.blue)
                        Button { store.feedback = "Tarification mockée recalculée. Le calcul réglementaire reste serveur." } label: { Label("Recalculer", systemImage: "arrow.clockwise") }.tint(.orange)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { store.prepareInvoice(for: item.id); store.activeFlow = .action(.invoicePreparation(item.id)) } label: { Label("Facturer", systemImage: "eurosign.circle") }.tint(TSFTheme.forest)
                        Button { store.feedback = "Aperçu d’export préparé pour \(store.patient(item.patientID)?.displayName ?? "le patient")." } label: { Label("Exporter", systemImage: "square.and.arrow.up") }.tint(.indigo)
                    }
                    .contextMenu {
                        Button("Modifier", systemImage: "pencil") { store.editTransport(item.id) }
                        Button("Dupliquer", systemImage: "plus.square.on.square") { store.duplicateTransport(item.id) }
                        Button("Signer", systemImage: "signature") { store.activeFlow = .action(.signature(item.id)) }
                        Button("Préparer la facture", systemImage: "doc.text") { store.prepareInvoice(for: item.id); store.activeFlow = .action(.invoicePreparation(item.id)) }
                        Button("Supprimer", systemImage: "trash", role: .destructive) { pendingDeletion = item }
                    }
                    .prototypeListRow(vertical: 6)
            }
        }
        .prototypeListStyle()
        .confirmationDialog("Supprimer ce transport ?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let id = pendingDeletion?.id { store.deleteTransport(id) }
                pendingDeletion = nil
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Cette suppression concerne uniquement les données de la session de démonstration.")
        }
    }
}

private struct PrototypeTransportCard: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let item: PrototypeTransport

    var body: some View {
        HStack(spacing: 13) {
            RoundedRectangle(cornerRadius: 3)
                .fill(item.direction == "Aller" ? Color.blue : TSFTheme.gold)
                .frame(width: 5)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.direction.uppercased()).font(.caption.bold()).foregroundStyle(item.direction == "Aller" ? .blue : TSFTheme.warning)
                        Text(item.departureDate.prototypeTime).font(.title3.bold())
                    }
                    Spacer()
                    Text(store.patient(item.patientID)?.displayName ?? "Patient").font(.headline)
                }
                Text("\(item.departureTitle) → \(item.arrivalTitle)")
                    .font(.subheadline)
                    .foregroundStyle(TSFTheme.secondaryInk)
                HStack {
                    GuideStatusPill(text: item.isSigned ? "Signé" : "Non signé")
                    Spacer()
                    Text(item.amount, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR"))).font(.headline)
                }
            }
        }
        .tsfCard(padding: 14)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Balayez pour modifier, signer, facturer ou supprimer.")
    }
}

struct PrototypeAgendaModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @State private var selectedDate = Date.now
    @State private var mode = "Jour"

    private var displayedItems: [PrototypeTransport] {
        store.transports.filter { item in
            if mode == "Jour" {
                return Calendar.current.isDate(item.departureDate, inSameDayAs: selectedDate)
            }
            return Calendar.current.isDate(item.departureDate, equalTo: selectedDate, toGranularity: .weekOfYear)
        }
        .sorted { $0.departureDate < $1.departureDate }
    }

    private var groupedItems: [(Date, [PrototypeTransport])] {
        let groups = Dictionary(grouping: displayedItems) { Calendar.current.startOfDay(for: $0.departureDate) }
        return groups.keys.sorted().map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GuideModuleHeader(title: "Agenda", subtitle: "Créneaux synchronisés avec les transports de la session.", icon: "calendar", primaryTitle: "Nouveau transport", primaryAction: { store.startTransport() })
                Picker("Vue", selection: $mode) { ForEach(["Jour", "Semaine"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
                HStack {
                    Button { movePeriod(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    Spacer()
                    DatePicker("Date", selection: $selectedDate, displayedComponents: .date).labelsHidden()
                    Spacer()
                    Button { movePeriod(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                }
                .tsfCard(padding: 12)
                if displayedItems.isEmpty {
                    ContentUnavailableView("Aucun transport", systemImage: "calendar.badge.checkmark", description: Text("Aucune course n’est prévue pour cette date."))
                        .tsfCard()
                }
                ForEach(groupedItems, id: \.0) { day, items in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(day.formatted(.dateTime.weekday(.wide).day().month()))
                            .font(.headline)
                            .foregroundStyle(TSFTheme.ink)
                        if Calendar.current.isDateInToday(day) {
                            Label("Maintenant · \(Date.now.prototypeTime)", systemImage: "clock.fill")
                                .font(.caption.bold())
                                .foregroundStyle(TSFTheme.forest)
                        }
                        ForEach(items) { item in PrototypeTransportCard(item: item) }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
    }

    private func movePeriod(_ direction: Int) {
        let component: Calendar.Component = mode == "Jour" ? .day : .weekOfYear
        selectedDate = Calendar.current.date(byAdding: component, value: direction, to: selectedDate) ?? selectedDate
    }
}

struct PrototypePrescriptionsModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @State private var query = ""

    private var filtered: [PrototypePrescription] {
        store.prescriptions.filter { item in
            let patientName = store.patient(item.patientID)?.displayName ?? ""
            return query.isEmpty || item.label.localizedCaseInsensitiveContains(query) || patientName.localizedCaseInsensitiveContains(query) || item.prescriber.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(title: "Prescriptions", subtitle: "Ordonnances, séries, consommation et informations de télétransmission.", icon: "doc.text.fill", primaryTitle: "Nouvelle prescription", primaryAction: { store.startPrescription() })
                .prototypeListHeader()
            GuideSearchField(placeholder: "Patient, libellé ou prescripteur…", query: $query).prototypeListRow()
            ForEach(filtered) { item in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label).font(.headline)
                            Text(store.patient(item.patientID)?.displayName ?? "Patient").foregroundStyle(TSFTheme.secondaryInk)
                        }
                        Spacer()
                        GuideStatusPill(text: item.completedTransports >= item.plannedTransports ? "Terminée" : "Valide")
                    }
                    Label(item.prescriber, systemImage: "stethoscope").font(.caption)
                    ProgressView(value: Double(item.completedTransports), total: Double(max(1, item.plannedTransports))).tint(TSFTheme.forest)
                    Text("\(item.completedTransports) transports effectués sur \(item.plannedTransports)").font(.caption.bold())
                }
                .tsfCard(padding: 16)
                .contentShape(Rectangle())
                .onTapGesture { store.startPrescription(item.id) }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button { store.startPrescription(item.id) } label: { Label("Ouvrir", systemImage: "doc.text.magnifyingglass") }.tint(TSFTheme.forest)
                    Button { store.startTransport(patientID: item.patientID); store.transportDraft.prescriptionID = item.id } label: { Label("Transport", systemImage: "car.side.fill") }.tint(.blue)
                }
                .prototypeListRow(vertical: 6)
            }
        }
        .prototypeListStyle()
    }
}

struct PrototypeInvoicesModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @State private var query = ""
    @State private var filter = "Toutes"

    private var filtered: [PrototypeInvoice] {
        store.invoices.filter { item in
            let patientName = store.patient(item.patientID)?.displayName ?? ""
            let matchesQuery = query.isEmpty || item.number.localizedCaseInsensitiveContains(query) || patientName.localizedCaseInsensitiveContains(query)
            let matchesFilter = filter == "Toutes" || item.status == filter || (filter == "Rejetées" && item.rejected)
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(title: "Factures", subtitle: "Factures temporaires, à valider, télétransmises ou rejetées.", icon: "doc.plaintext.fill", primaryTitle: "Nouvelle facture", primaryAction: { store.startInvoice() })
                .prototypeListHeader()
            if let feedback = store.feedback { FeedbackBanner(message: feedback, kind: .success).prototypeListRow() }
            GuideSearchField(placeholder: "N° de facture ou patient…", query: $query).prototypeListRow()
            Picker("Filtrer", selection: $filter) {
                ForEach(["Toutes", "À valider", "Télétransmise", "Rejetées"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .prototypeListRow()
            ForEach(filtered) { item in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.patient(item.patientID)?.displayName ?? "Patient").font(.headline)
                            Text(item.number).font(.caption.monospaced()).foregroundStyle(TSFTheme.secondaryInk)
                        }
                        Spacer()
                        GuideStatusPill(text: item.rejected ? "Rejetée" : item.status)
                    }
                    HStack {
                        Text(item.total, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR"))).font(.title3.bold())
                        Spacer()
                        Text("Solde dû \(item.balance.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))")
                            .font(.caption.bold())
                            .foregroundStyle(item.balance > 0 ? TSFTheme.danger : TSFTheme.forest)
                    }
                    Label(item.date.prototypeDay, systemImage: "calendar").font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                }
                .tsfCard(padding: 16)
                .contentShape(Rectangle())
                .onTapGesture { store.startInvoice(item.id) }
                .prototypeListRow(vertical: 6)
            }
        }
        .prototypeListStyle()
    }
}

private extension View {
    func prototypeListRow(vertical: CGFloat = 4) -> some View {
        listRowInsets(EdgeInsets(top: vertical, leading: 20, bottom: vertical, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func prototypeListHeader() -> some View {
        listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 8, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func prototypeListStyle() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(PageBackground())
    }
}
