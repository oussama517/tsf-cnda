import SwiftUI

struct TransportsModuleView: View {
    @State private var query = ""
    @State private var filter = "Tous"
    @State private var isPresentingForm = false
    @State private var signatureTransport: TransportCardModel?
    @State private var isShowingReturnProposal = false
    @State private var feedback: String?

    private var filtered: [TransportCardModel] {
        GuidePreviewData.transports.filter { transport in
            let matchesQuery = query.isEmpty || transport.patientName.localizedCaseInsensitiveContains(query) ||
                transport.destination.localizedCaseInsensitiveContains(query)
            let matchesFilter = filter == "Tous" || transport.status == filter || (filter == "Partagés" && transport.shared)
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(
                title: "Transports",
                subtitle: "Création et suivi des courses Aller, Retour et partagées.",
                icon: "car.side.fill",
                primaryTitle: "Nouveau transport",
                primaryAction: { isPresentingForm = true }
            )
            .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 8, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if let feedback {
                FeedbackBanner(message: feedback, kind: .success)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            GuideSearchField(placeholder: "Patient, destination…", query: $query)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 6, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Picker("Filtrer les transports", selection: $filter) {
                ForEach(["Tous", "À venir", "Terminé", "Partagés"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 12, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(filtered) { transport in
                TransportCard(transport: transport)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { signatureTransport = transport } label: {
                            Label("Signature", systemImage: "signature")
                        }
                        .tint(TSFTheme.forest)
                        Button { feedback = "Transport dupliqué dans la démonstration." } label: {
                            Label("Dupliquer", systemImage: "plus.square.on.square")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { feedback = "Facturation préparée pour \(transport.patientName)." } label: {
                            Label("Facturer", systemImage: "eurosign.circle.fill")
                        }
                        .tint(TSFTheme.forest)
                        Button(role: .destructive) { feedback = "Annulation simulée." } label: {
                            Label("Annuler", systemImage: "xmark.circle")
                        }
                    }
                    .contextMenu {
                        Button("Voir les documents", systemImage: "folder") {}
                        Button("Voir la prescription", systemImage: "doc.text") {}
                        Button("Changer la prescription", systemImage: "arrow.triangle.2.circlepath") {}
                        Button("Partager", systemImage: "square.and.arrow.up") {}
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PageBackground())
        .sheet(isPresented: $isPresentingForm) {
            TransportFormView {
                feedback = "Transport Aller enregistré dans la démonstration."
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    isShowingReturnProposal = true
                }
            }
        }
        .sheet(item: $signatureTransport) { transport in
            SignatureCaptureView(patientName: transport.patientName) {
                feedback = "Signature validée pour \(transport.patientName)."
            }
        }
        .alert("Associer un transport Retour", isPresented: $isShowingReturnProposal) {
            Button("Non", role: .cancel) {
                feedback = "Seul le transport Aller a été conservé."
            }
            Button("Oui") {
                feedback = "Trajet Retour symétrique créé avec les adresses inversées."
            }
        } message: {
            Text("Souhaitez-vous créer automatiquement le trajet Retour avec le même patient, la même prescription, le même chauffeur et le même véhicule ?")
        }
    }
}

private struct TransportCard: View {
    let transport: TransportCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(transport.patientName)
                        .font(.headline)
                        .foregroundStyle(TSFTheme.ink)
                    Text("\(transport.date.guideDayText) · \(transport.date.guideTimeText)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    GuideStatusPill(text: transport.status)
                    if transport.shared {
                        Label("Partagé", systemImage: "person.2.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.blue)
                    }
                }
            }

            HStack(spacing: 10) {
                Text(transport.direction)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(TSFTheme.forest, in: Capsule())
                Text("\(transport.departure) → \(transport.destination)")
                    .font(.subheadline)
                    .foregroundStyle(TSFTheme.ink)
                    .lineLimit(2)
            }

            Divider()
            HStack {
                Label(transport.driver, systemImage: "person.fill")
                Spacer()
                Label(transport.vehicle, systemImage: "car.fill")
            }
            .font(.caption)
            .foregroundStyle(TSFTheme.secondaryInk)
        }
        .tsfCard(padding: 16)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Balayez pour signer, dupliquer, facturer ou annuler.")
    }
}

private struct TransportFormView: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: () -> Void
    @State private var departureDate = Date.now
    @State private var arrivalDate = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now
    @State private var patient = "Claire Martin"
    @State private var prescription = "P-1052"
    @State private var createPrescription = false
    @State private var oldConvention = false
    @State private var direction = "Aller"
    @State private var driver = "Camille Martin"
    @State private var vehicle = "AB-123-TS"
    @State private var departure = "Domicile patient"
    @State private var destination = "Hôpital Saint-Joseph"
    @State private var forfait = "FX1"
    @State private var distance = "12"
    @State private var passengerCount = 1
    @State private var toll = "0"
    @State private var isTPMR = false
    @State private var isAlone = true
    @State private var refusesShared = false
    @State private var comment = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Départ et ordonnance") {
                    DatePicker("Départ *", selection: $departureDate)
                    Button("Ici et maintenant") { departureDate = .now }
                    DatePicker("Arrivée estimée", selection: $arrivalDate)
                    Picker("Patient *", selection: $patient) {
                        ForEach(GuidePreviewData.patients.map(\.fullName), id: \.self) { Text($0) }
                    }
                    Toggle("Créer une nouvelle prescription / série", isOn: $createPrescription)
                    if !createPrescription {
                        Picker("Prescription", selection: $prescription) {
                            ForEach(GuidePreviewData.prescriptions.map(\.number), id: \.self) { Text($0) }
                        }
                        Button("Consulter l’Info prescription") {}
                    }
                    Toggle("Transports d’avant le 01/11/2025", isOn: $oldConvention)
                }

                Section("Course") {
                    Picker("Sens", selection: $direction) {
                        Text("Aller").tag("Aller")
                        Text("Retour").tag("Retour")
                    }
                    Picker("Chauffeur *", selection: $driver) {
                        Text("Camille Martin").tag("Camille Martin")
                        Text("Nora Petit").tag("Nora Petit")
                    }
                    Picker("Véhicule *", selection: $vehicle) {
                        Text("AB-123-TS · Berline").tag("AB-123-TS")
                        Text("VSL-208-TS · TPMR").tag("VSL-208-TS")
                    }
                    TextField("Adresse de départ *", text: $departure)
                    TextField("Adresse d’arrivée *", text: $destination)
                    Picker("Forfait *", selection: $forfait) {
                        Text("FX1").tag("FX1")
                        Text("Forfait départemental").tag("Forfait départemental")
                    }
                    TextField("Distance en kilomètres *", text: $distance)
                        .keyboardType(.decimalPad)
                    Stepper("Personnes transportées : \(passengerCount)", value: $passengerCount, in: 1...8)
                    Toggle("Trajet seul", isOn: $isAlone)
                }

                Section("Péages et suppléments") {
                    TextField("Montant des péages", text: $toll)
                        .keyboardType(.decimalPad)
                    Toggle("Supplément TPMR", isOn: $isTPMR)
                    Toggle("Refuse le transport partagé", isOn: $refusesShared)
                }

                Section("Notes") {
                    TextField("Commentaire", text: $comment, axis: .vertical)
                        .lineLimit(3...6)
                    Text("Les montants et règles B2 affichés dans cette fenêtre sont des valeurs de présentation. Le moteur de calcul appartient au backend.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            .navigationTitle("Nouveau transport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        onSave()
                        dismiss()
                    }
                    .disabled(patient.isEmpty || departure.trimmed.isEmpty || destination.trimmed.isEmpty || distance.trimmed.isEmpty)
                }
                KeyboardDoneToolbar()
            }
        }
    }
}

private struct SignatureCaptureView: View {
    @Environment(\.dismiss) private var dismiss
    let patientName: String
    let onValidate: () -> Void
    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var isNPPS = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Signature du patient")
                        .font(.title2.bold())
                    Text(patientName)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Canvas { context, _ in
                    for stroke in strokes + (currentStroke.isEmpty ? [] : [currentStroke]) {
                        guard let first = stroke.first else { continue }
                        var path = Path()
                        path.move(to: first)
                        for point in stroke.dropFirst() { path.addLine(to: point) }
                        context.stroke(path, with: .color(TSFTheme.ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 330)
                .background(Color(red: 1, green: 0.96, blue: 0.86), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(TSFTheme.gold.opacity(0.6), lineWidth: 1) }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { currentStroke.append($0.location) }
                        .onEnded { _ in
                            if !currentStroke.isEmpty { strokes.append(currentStroke) }
                            currentStroke = []
                        }
                )
                .accessibilityLabel("Zone de capture de signature")

                Toggle("NPPS — signature non recueillie dans les conditions standards", isOn: $isNPPS)

                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        strokes.removeAll()
                        currentStroke.removeAll()
                    } label: {
                        Label("Effacer", systemImage: "eraser.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        onValidate()
                        dismiss()
                    } label: {
                        Label("Valider", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
                    .controlSize(.large)
                    .disabled(strokes.isEmpty && !isNPPS)
                }
            }
            .padding(20)
            .background(PageBackground())
            .navigationTitle("Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        }
    }
}

struct AgendaModuleView: View {
    @State private var selectedDate = Date.now
    @State private var mode = "Jour"
    @State private var isPresentingTransport = false
    @State private var feedback: String?

    private let calendar = Calendar.current

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GuideModuleHeader(
                    title: "Agenda",
                    subtitle: "Transports planifiés sous forme de créneaux horaires.",
                    icon: "calendar",
                    primaryTitle: "Nouveau transport",
                    primaryAction: { isPresentingTransport = true }
                )

                if let feedback { FeedbackBanner(message: feedback, kind: .success) }

                VStack(spacing: 14) {
                    Picker("Affichage de l’agenda", selection: $mode) {
                        ForEach(["Jour", "Semaine", "Mois"], id: \.self) { Text($0) }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Button { selectedDate = calendar.date(byAdding: .day, value: -1, to: selectedDate) ?? selectedDate } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }
                        Spacer()
                        DatePicker("Date", selection: $selectedDate, displayedComponents: .date)
                            .labelsHidden()
                        Spacer()
                        Button { selectedDate = calendar.date(byAdding: .day, value: 1, to: selectedDate) ?? selectedDate } label: {
                            Image(systemName: "chevron.right").frame(width: 44, height: 44)
                        }
                    }
                }
                .tsfCard(padding: 15)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(GuidePreviewData.transports.enumerated()), id: \.element.id) { index, transport in
                        HStack(alignment: .top, spacing: 14) {
                            Text(transport.date.guideTimeText)
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(TSFTheme.secondaryInk)
                                .frame(width: 48, alignment: .trailing)
                                .padding(.top, 15)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(transport.patientName)
                                        .font(.headline)
                                    Spacer()
                                    Text(transport.direction)
                                        .font(.caption.bold())
                                }
                                Text(transport.destination)
                                    .font(.subheadline)
                                Label("\(transport.driver) · \(transport.vehicle)", systemImage: "car.fill")
                                    .font(.caption)
                            }
                            .foregroundStyle(index.isMultiple(of: 3) ? .white : TSFTheme.ink)
                            .padding(15)
                            .background(index.isMultiple(of: 3) ? TSFTheme.forest : (index.isMultiple(of: 2) ? TSFTheme.gold.opacity(0.18) : Color.blue.opacity(0.10)), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .onTapGesture { feedback = "Fiche transport ouverte pour \(transport.patientName)." }
                        }
                        .padding(.bottom, 10)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .sheet(isPresented: $isPresentingTransport) {
            TransportFormView { feedback = "Transport ajouté depuis l’agenda." }
        }
    }
}
