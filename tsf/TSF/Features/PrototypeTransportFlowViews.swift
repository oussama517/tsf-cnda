import SwiftUI

struct PrototypeTransportStartView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void
    @State private var error: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Préparer une course")
                        .font(.title2.bold())
                        .foregroundStyle(TSFTheme.ink)
                    Text("Choisissez le patient et l’ordonnance avant de renseigner le trajet.")
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                .padding(.vertical, 8)
            }

            Section("Départ") {
                DatePicker("Date et heure *", selection: $store.transportDraft.departureDate)
                Button("Ici et maintenant", systemImage: "location.fill") {
                    store.transportDraft.departureDate = .now
                    store.transportDraft.arrivalDate = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now
                }
            }

            Section("Patient") {
                Picker("Patient *", selection: $store.transportDraft.patientID) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.patients) { patient in
                        Text(patient.displayName).tag(Optional(patient.id))
                    }
                }
                .onChange(of: store.transportDraft.patientID) { _, patientID in
                    store.transportDraft.prescriptionID = store.prescriptions.first(where: { $0.patientID == patientID })?.id
                }
            }

            Section("Prescription ou série") {
                Toggle("Créer une nouvelle prescription / série", isOn: $store.transportDraft.createNewPrescription)
                Toggle("Contiendra des transports d’avant le 01/11/2025", isOn: $store.transportDraft.oldConvention)

                if !store.transportDraft.createNewPrescription {
                    Button {
                        path.append(.prescriptionPicker)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Prescription *")
                                    .font(.caption)
                                    .foregroundStyle(TSFTheme.secondaryInk)
                                Text(store.prescription(store.transportDraft.prescriptionID)?.label ?? "Sélectionner une prescription")
                                    .foregroundStyle(TSFTheme.ink)
                            }
                            Spacer()
                            Image(systemName: "magnifyingglass")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if let error {
                Section { PrototypeFieldError(message: error) }
            }

            Section {
                Button {
                    continueFlow()
                } label: {
                    Label("Suivant", systemImage: "arrow.right.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .controlSize(.large)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { PrototypeWorkflowToolbar(title: "Transport", onClose: onClose) }
        .accessibilityIdentifier("transport.start")
    }

    private func continueFlow() {
        guard store.transportDraft.patientID != nil else {
            error = "Sélectionnez un patient."
            return
        }
        if store.transportDraft.createNewPrescription {
            store.prepareQuickPrescription()
            path.append(.quickPrescription)
            return
        }
        guard store.transportDraft.prescriptionID != nil else {
            error = "Sélectionnez une prescription ou créez-en une nouvelle."
            path.append(.prescriptionPicker)
            return
        }
        error = nil
        path.append(.transportDetails)
    }
}

struct PrototypePrescriptionPickerView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var path: [PrototypeWorkflowRoute]
    @State private var query = ""

    private var available: [PrototypePrescription] {
        store.prescriptions.filter { item in
            item.patientID == store.transportDraft.patientID &&
            (query.isEmpty || item.label.localizedCaseInsensitiveContains(query) || item.prescriber.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        List {
            Section {
                GuideSearchField(placeholder: "Patient, libellé, prescripteur…", query: $query)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                Button {
                    store.prepareQuickPrescription()
                    path.append(.quickPrescription)
                } label: {
                    Label("Nouvelle prescription", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }

            Section("Prescriptions disponibles") {
                if available.isEmpty {
                    ContentUnavailableView("Aucune prescription", systemImage: "doc.text.magnifyingglass", description: Text("Créez une nouvelle prescription pour poursuivre."))
                }
                ForEach(available) { prescription in
                    Button {
                        store.transportDraft.prescriptionID = prescription.id
                        store.transportDraft.createNewPrescription = false
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(prescription.label)
                                    .font(.headline)
                                    .foregroundStyle(TSFTheme.ink)
                                Spacer()
                                if prescription.id == store.transportDraft.prescriptionID {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(TSFTheme.forest)
                                }
                            }
                            Text(prescription.prescriber)
                                .font(.subheadline)
                                .foregroundStyle(TSFTheme.secondaryInk)
                            Label("Prescrite le \(prescription.date.prototypeDay)", systemImage: "calendar")
                                .font(.caption)
                                .foregroundStyle(TSFTheme.secondaryInk)
                            ProgressView(value: Double(prescription.completedTransports), total: Double(max(1, prescription.plannedTransports)))
                                .tint(TSFTheme.forest)
                            Text("\(prescription.completedTransports) transports effectués sur \(prescription.plannedTransports)")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationTitle("Sélectionner une prescription")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

struct PrototypeQuickPrescriptionView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Binding var path: [PrototypeWorkflowRoute]
    @State private var hasValidityEnd = false
    @State private var error: String?
    @FocusState private var labelFocused: Bool

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Text("Nouvelle prescription")
                    .font(.title2.bold())
                    .foregroundStyle(TSFTheme.ink)
                Text(store.patient(store.prescriptionDraft.patientID)?.displayName ?? "Patient")
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            Section("Série") {
                TextField("Libellé : Dialyse, Kiné… *", text: $store.prescriptionDraft.label)
                    .focused($labelFocused)
                DatePicker("Date de prescription", selection: $store.prescriptionDraft.date, displayedComponents: .date)
                Stepper("Nombre de transports : \(store.prescriptionDraft.plannedTransports)", value: $store.prescriptionDraft.plannedTransports, in: 1...99)
                Toggle("Définir une fin de validité", isOn: $hasValidityEnd)
                if hasValidityEnd {
                    DatePicker("Fin de validité", selection: Binding(
                        get: { store.prescriptionDraft.validityEnd ?? .now },
                        set: { store.prescriptionDraft.validityEnd = $0 }
                    ), displayedComponents: .date)
                }
            }
            if let error { Section { PrototypeFieldError(message: error) } }
            Section {
                Button {
                    guard !store.prescriptionDraft.label.trimmed.isEmpty else {
                        error = "Le libellé est obligatoire."
                        labelFocused = true
                        return
                    }
                    guard store.saveQuickPrescription() != nil else { return }
                    path.removeLast()
                    path.append(.transportDetails)
                } label: {
                    Label("Créer et continuer", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .controlSize(.large)
            }
        }
        .navigationTitle("Prescription")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KeyboardDoneToolbar() }
        .onAppear { labelFocused = true }
    }
}

struct PrototypeTransportDetailsView: View {
    enum Field: Hashable { case departure, arrival, distance }
    @Environment(PrototypeWorkflowStore.self) private var store
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void
    @State private var error: String?
    @FocusState private var focused: Field?

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(store.patient(store.transportDraft.patientID)?.displayName ?? "Patient")
                        .font(.title2.bold())
                    Text(store.prescription(store.transportDraft.prescriptionID)?.label ?? "Prescription")
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                .padding(.vertical, 6)
                TextField("Libellé du transport", text: $store.transportDraft.label)
                Picker("Sens", selection: $store.transportDraft.direction) {
                    Text("Aller").tag("Aller")
                    Text("Retour").tag("Retour")
                }
                .pickerStyle(.segmented)
                Picker("Chauffeur *", selection: Binding(
                    get: { store.transportDraft.driverID },
                    set: { store.selectDriver($0) }
                )) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.referenceCatalog.drivers) { item in
                        Text(item.displayName).tag(Optional(item.id))
                    }
                }
                Picker("Véhicule *", selection: Binding(
                    get: { store.transportDraft.vehicleID },
                    set: { store.selectVehicle($0) }
                )) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(store.referenceCatalog.vehicles) { item in
                        Text("\(item.designation) · \(item.registration)").tag(Optional(item.id))
                    }
                }
                TextField("Immatriculation *", text: $store.transportDraft.vehicleRegistration)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Numéro ADS *", text: $store.transportDraft.adsNumber)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }

            addressSection(
                title: "Départ", date: $store.transportDraft.departureDate,
                placeTitle: $store.transportDraft.departureTitle,
                address: $store.transportDraft.departureAddress,
                postalCity: $store.transportDraft.departurePostalCity,
                insee: $store.transportDraft.departureINSEE,
                finess: $store.transportDraft.departureFINESS,
                focus: .departure
            )
            addressSection(
                title: "Arrivée", date: $store.transportDraft.arrivalDate,
                placeTitle: $store.transportDraft.arrivalTitle,
                address: $store.transportDraft.arrivalAddress,
                postalCity: $store.transportDraft.arrivalPostalCity,
                insee: $store.transportDraft.arrivalINSEE,
                finess: $store.transportDraft.arrivalFINESS,
                focus: .arrival
            )

            Section("Forfait et transport") {
                Picker("Forfait *", selection: $store.transportDraft.forfait) {
                    Text("FX1 - Prise en charge et accompagnement").tag("FX1 - Prise en charge et accompagnement")
                    Text("Forfait départemental").tag("Forfait départemental")
                }
                TextField("Distance en kilomètres *", text: $store.transportDraft.distance)
                    .keyboardType(.decimalPad)
                    .focused($focused, equals: .distance)
                TextField("Tarif kilométrique *", text: $store.transportDraft.kilometerRate)
                    .keyboardType(.decimalPad)
                Picker("Majoration", selection: $store.transportDraft.majoration) {
                    ForEach(["Aucune", "Nuit", "Dimanche / jour férié"], id: \.self) { Text($0) }
                }
                Stepper("Personnes transportées : \(store.transportDraft.passengerCount)", value: $store.transportDraft.passengerCount, in: 1...8)
                Toggle("Cas de trajet seul", isOn: $store.transportDraft.isSolo)
                Toggle("Trajet seul ≥ 30 km", isOn: $store.transportDraft.soloOver30KM)
                Stepper("Abattement transport partagé : \(store.transportDraft.sharedDiscountPercent) %", value: $store.transportDraft.sharedDiscountPercent, in: 0...100, step: 5)
            }

            Section("Péages, suppléments et options") {
                TextField("Montant des péages", text: $store.transportDraft.toll)
                    .keyboardType(.decimalPad)
                TextField("Numéro de télépéage", text: $store.transportDraft.tollBadgeNumber)
                Toggle("Supplément", isOn: $store.transportDraft.hasSupplement)
                if store.transportDraft.hasSupplement {
                    Picker("Code du supplément", selection: $store.transportDraft.localSupplementCode) {
                        ForEach(["SX1", "DROM"], id: \.self) { Text($0) }
                    }
                    TextField("Détail du supplément local", text: $store.transportDraft.supplementDetails)
                    TextField("Montant du supplément", text: $store.transportDraft.supplementAmount)
                        .keyboardType(.decimalPad)
                }
                Toggle("Appliquer le supplément TPMR", isOn: $store.transportDraft.isTPMR)
                Toggle("A/R à vide lié à l’hospitalisation", isOn: $store.transportDraft.emptyHospitalReturn)
                Toggle("Refuse le transport partagé", isOn: $store.transportDraft.refusesShared)
            }

            if let error { Section { PrototypeFieldError(message: error) } }

            Section {
                Button {
                    submit()
                } label: {
                    Label(store.transportDraft.editingID == nil ? "Ajouter le transport" : "Enregistrer les modifications", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .controlSize(.large)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            PrototypeWorkflowToolbar(title: "Transport", onClose: onClose)
            KeyboardDoneToolbar()
        }
    }

    private func addressSection(title: String, date: Binding<Date>, placeTitle: Binding<String>, address: Binding<String>, postalCity: Binding<String>, insee: Binding<String>, finess: Binding<String>, focus: Field) -> some View {
        Section {
            DatePicker("Date et heure *", selection: date)
            HStack {
                Button("Adresse domicile", systemImage: "house.fill") {
                    placeTitle.wrappedValue = "Domicile"
                    address.wrappedValue = "17a rue du muguet"
                    postalCity.wrappedValue = "78120 - RAMBOUILLET"
                }
                Spacer()
                Button("Adresses sites", systemImage: "cross.case.fill") {
                    placeTitle.wrappedValue = "Hôpital de Rambouillet"
                    address.wrappedValue = "5 rue Pierre et Marie Curie"
                    postalCity.wrappedValue = "78120 - RAMBOUILLET"
                }
            }
            .font(.caption.weight(.semibold))
            TextField("Intitulé *", text: placeTitle)
            TextField("Adresse *", text: address)
                .focused($focused, equals: focus)
            TextField("Code postal / ville *", text: postalCity)
            TextField("Code INSEE *", text: insee)
                .keyboardType(.numberPad)
            TextField("FINESS géographique", text: finess)
                .keyboardType(.numberPad)
        } header: {
            Text(title)
        }
    }

    private func submit() {
        guard store.transportDraft.arrivalDate > store.transportDraft.departureDate else {
            error = "L’heure d’arrivée doit être postérieure au départ."
            return
        }
        guard !store.transportDraft.departureAddress.trimmed.isEmpty else {
            error = "Saisissez l’adresse de départ."
            focused = .departure
            return
        }
        guard !store.transportDraft.arrivalAddress.trimmed.isEmpty else {
            error = "Saisissez l’adresse d’arrivée."
            focused = .arrival
            return
        }
        guard let distance = Double(store.transportDraft.distance.replacingOccurrences(of: ",", with: ".")), distance > 0 else {
            error = "Saisissez une distance valide."
            focused = .distance
            return
        }
        guard !store.transportDraft.departureINSEE.trimmed.isEmpty,
              !store.transportDraft.arrivalINSEE.trimmed.isEmpty else {
            error = "Renseignez les codes INSEE de départ et d’arrivée."
            return
        }
        guard !store.transportDraft.vehicleRegistration.trimmed.isEmpty,
              !store.transportDraft.adsNumber.trimmed.isEmpty else {
            error = "Renseignez l’immatriculation et le numéro ADS du véhicule."
            return
        }
        guard let kilometerRate = Double(store.transportDraft.kilometerRate.replacingOccurrences(of: ",", with: ".")), kilometerRate > 0 else {
            error = "Saisissez un tarif kilométrique valide."
            return
        }
        error = nil
        if store.evaluateConflicts().isEmpty {
            if let id = store.saveTransport() { path.append(.confirmation(id)) }
        } else {
            path.append(.conflicts)
        }
    }
}

struct PrototypeConflictsView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var path: [PrototypeWorkflowRoute]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                FeedbackBanner(message: "Des transports utilisent le même chauffeur ou le même véhicule sur ce créneau.", kind: .error)
                ForEach(store.conflicts) { conflict in
                    VStack(alignment: .leading, spacing: 10) {
                        Label(conflict.title, systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(TSFTheme.danger)
                        Text(conflict.detail)
                            .foregroundStyle(TSFTheme.secondaryInk)
                        if let transport = store.transport(conflict.transportID) {
                            Text("\(transport.departureTitle) → \(transport.arrivalTitle)")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .tsfCard(padding: 16)
                }
                HStack(spacing: 12) {
                    Button("Modifier les horaires") { dismiss() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    Button("Ignorer et ajouter") {
                        if let id = store.saveTransport() { path.append(.confirmation(id)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }
            .padding(20)
        }
        .background(PageBackground())
        .navigationTitle("Chevauchements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrototypeTransportConfirmationView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let transportID: UUID
    @Binding var path: [PrototypeWorkflowRoute]
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 66))
                    .foregroundStyle(TSFTheme.forest)
                Text("Transport enregistré")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                if let item = store.transport(transportID) {
                    VStack(spacing: 0) {
                        PrototypeValueRow(label: "Patient", value: store.patient(item.patientID)?.displayName ?? "Patient")
                        PrototypeValueRow(label: "Trajet", value: "\(item.departureTitle) → \(item.arrivalTitle)")
                        PrototypeValueRow(label: "Horaire", value: "\(item.departureDate.prototypeDay) · \(item.departureDate.prototypeTime)")
                        PrototypeValueRow(label: "Statut", value: item.isSigned ? "Signé" : "Non signé")
                    }
                    .tsfCard(padding: 0)
                }
                Button {
                    path.append(.signature(transportID))
                } label: {
                    Label("Faire signer", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .controlSize(.large)

                Button {
                    guard let prescriptionID = store.transport(transportID)?.prescriptionID else { return }
                    store.loadPrescriptionDraft(prescriptionID)
                    path.append(.prescriptionReview(prescriptionID))
                } label: {
                    Label("Vérifier la prescription et facturer", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button("Retour aux transports", action: onClose)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationBarBackButtonHidden()
        .navigationTitle("Confirmation")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrototypeSignatureView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let transportID: UUID
    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var isNPPS = false
    @State private var refusesShared = false
    @State private var attestationConfirmed = false
    @State private var subrogationAuthorized = false
    @State private var attestationPlace = ""
    @State private var attestationDate = Date.now

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PrototypeSectionTitle(title: "Signature du patient", systemImage: "signature")
                Text(store.patient(store.transport(transportID)?.patientID)?.displayName ?? "Patient")
                    .foregroundStyle(TSFTheme.secondaryInk)

                Toggle("J’atteste la réalité et les conditions du transport", isOn: $attestationConfirmed)
                    .font(.subheadline.weight(.semibold))
                Toggle("J’autorise le versement direct au transporteur (subrogation)", isOn: $subrogationAuthorized)
                    .font(.subheadline)
                TextField("Fait à", text: $attestationPlace)
                    .textFieldStyle(.roundedBorder)
                DatePicker("Le", selection: $attestationDate, displayedComponents: .date)

                Canvas { context, _ in
                    for stroke in strokes + (currentStroke.isEmpty ? [] : [currentStroke]) {
                        guard let first = stroke.first else { continue }
                        var path = Path()
                        path.move(to: first)
                        for point in stroke.dropFirst() { path.addLine(to: point) }
                        context.stroke(path, with: .color(TSFTheme.ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 380)
                .background(Color(red: 1, green: 0.96, blue: 0.85), in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(TSFTheme.gold.opacity(0.65)) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { currentStroke.append($0.location) }
                    .onEnded { _ in
                        if !currentStroke.isEmpty { strokes.append(currentStroke) }
                        currentStroke = []
                    })
                .accessibilityLabel("Zone de signature tactile")

                Toggle("Refus du transport partagé", isOn: $refusesShared)
                Toggle("Impossibilité de signer / NPPS", isOn: $isNPPS)

                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        strokes.removeAll()
                        currentStroke.removeAll()
                    } label: {
                        Label("Effacer", systemImage: "eraser.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.signTransport(
                            transportID,
                            place: attestationPlace,
                            date: attestationDate,
                            unableToSign: isNPPS,
                            refusesShared: refusesShared,
                            attestationConfirmed: attestationConfirmed,
                            subrogationAuthorized: subrogationAuthorized,
                            strokes: strokes
                        )
                        dismiss()
                    } label: {
                        Label("Valider", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .disabled(!attestationConfirmed || (strokes.isEmpty && !isNPPS) || attestationPlace.trimmed.isEmpty)
                }
                .controlSize(.large)
            }
            .padding(20)
        }
        .background(PageBackground())
        .navigationTitle("Signature")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard let item = store.transport(transportID) else { return }
            refusesShared = item.refusesShared
            attestationPlace = item.patientAttestationPlace
            attestationDate = item.patientAttestationDate
            isNPPS = item.unableToSign
            attestationConfirmed = item.attestationConfirmed
            subrogationAuthorized = item.subrogationAuthorized
            strokes = item.patientSignature.points
        }
    }
}

struct PrototypeValueRow: View {
    let label: String
    let value: String
    var danger = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(TSFTheme.secondaryInk)
            Spacer(minLength: 14)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(danger ? TSFTheme.danger : TSFTheme.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(15)
        .overlay(alignment: .bottom) { Divider() }
    }
}
