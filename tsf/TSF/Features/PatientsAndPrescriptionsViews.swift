import SwiftUI

struct PatientsModuleView: View {
    @State private var query = ""
    @State private var isPresentingForm = false
    @State private var isPresentingScanner = false
    @State private var editingPatient: PatientCardModel?
    @State private var feedback: String?

    private var filteredPatients: [PatientCardModel] {
        GuidePreviewData.patients.filter {
            query.isEmpty || $0.fullName.localizedCaseInsensitiveContains(query) ||
            $0.nir.localizedCaseInsensitiveContains(query) || $0.city.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                GuideModuleHeader(
                    title: "Patients",
                    subtitle: "Assurés, ayants droit et informations de télétransmission.",
                    icon: "person.2.fill",
                    primaryTitle: "Nouveau patient",
                    secondaryTitle: "Carte Vitale",
                    primaryAction: { editingPatient = nil; isPresentingForm = true },
                    secondaryAction: { isPresentingScanner = true }
                )
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 8, trailing: 20))

                if let feedback {
                    FeedbackBanner(message: feedback, kind: .success)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                }

                GuideSearchField(placeholder: "Nom, NIR, ville…", query: $query)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                ForEach(filteredPatients) { patient in
                    PatientCard(patient: patient)
                        .contentShape(Rectangle())
                        .onTapGesture { editingPatient = patient; isPresentingForm = true }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button {
                                editingPatient = patient
                                isPresentingForm = true
                            } label: { Label("Modifier", systemImage: "pencil") }
                            .tint(.blue)

                            Button {
                                feedback = "Nouvelle course préparée pour \(patient.fullName)."
                            } label: { Label("Course", systemImage: "car.side.fill") }
                            .tint(TSFTheme.forest)

                            Button {
                                feedback = "Fiche de \(patient.fullName) prête à partager."
                            } label: { Label("Partager", systemImage: "square.and.arrow.up") }
                            .tint(TSFTheme.gold)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                feedback = "Suppression simulée : aucune donnée n’a été modifiée."
                            } label: { Label("Supprimer", systemImage: "trash") }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PageBackground())
        .sheet(isPresented: $isPresentingForm) {
            PatientFormView(patient: editingPatient) {
                feedback = editingPatient == nil ? "Patient ajouté dans la démonstration." : "Modifications enregistrées dans la démonstration."
            }
        }
        .alert("Scanner la Carte Vitale", isPresented: $isPresentingScanner) {
            Button("Fermer", role: .cancel) {}
        } message: {
            Text("La fenêtre caméra et OCR est prête côté interface. La lecture réelle de la Carte Vitale sera branchée ultérieurement sur le service validé.")
        }
    }
}

private struct PatientCard: View {
    let patient: PatientCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(patient.civility) \(patient.fullName)")
                        .font(.headline)
                        .foregroundStyle(TSFTheme.ink)
                    Text(patient.nir)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                GuideStatusPill(text: patient.status)
            }
            Divider()
            HStack(spacing: 14) {
                Label(patient.city, systemImage: "mappin.and.ellipse")
                Spacer(minLength: 0)
                Label(patient.phone, systemImage: "phone.fill")
            }
            .font(.caption)
            .foregroundStyle(TSFTheme.secondaryInk)
            Label(patient.fund, systemImage: "cross.case.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TSFTheme.forest)
        }
        .tsfCard(padding: 16)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Touchez pour modifier. Balayez pour afficher les actions.")
    }
}

private struct PatientFormView: View {
    @Environment(\.dismiss) private var dismiss
    let patient: PatientCardModel?
    let onSave: () -> Void

    @State private var civility = "Mme"
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var maidenName = ""
    @State private var nir = ""
    @State private var nirKey = ""
    @State private var birthDate = Calendar.current.date(byAdding: .year, value: -40, to: .now) ?? .now
    @State private var rank = 1
    @State private var phone = ""
    @State private var email = ""
    @State private var address = ""
    @State private var city = ""
    @State private var fund = "CPAM Paris"
    @State private var prescriber = "Dr Élodie Garnier"
    @State private var insuranceNature = "10 - Maladie"
    @State private var proofNature = "4 - Carte VITALE"
    @State private var exemptionCode = "0 - Pas d’exonération"
    @State private var isTPMR = false
    @State private var isDeceased = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Identité") {
                    Picker("Civilité", selection: $civility) {
                        Text("M.").tag("M.")
                        Text("Mme").tag("Mme")
                    }
                    TextField("Nom *", text: $lastName)
                        .textContentType(.familyName)
                    TextField("Prénom *", text: $firstName)
                        .textContentType(.givenName)
                    TextField("Nom de naissance", text: $maidenName)
                    TextField("NIR — 13 chiffres *", text: $nir)
                        .keyboardType(.numberPad)
                    TextField("Clé — 2 chiffres *", text: $nirKey)
                        .keyboardType(.numberPad)
                    DatePicker("Date de naissance *", selection: $birthDate, displayedComponents: .date)
                    Stepper("Rang : \(rank)", value: $rank, in: 1...9)
                    Toggle("Patient TPMR", isOn: $isTPMR)
                    Toggle("Patient décédé", isOn: $isDeceased)
                }

                Section("Contact") {
                    TextField("Adresse", text: $address)
                        .textContentType(.streetAddressLine1)
                    TextField("Ville", text: $city)
                        .textContentType(.addressCity)
                    TextField("Téléphone", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    TextField("E-mail", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                }

                Section("Organismes et prescripteur") {
                    Picker("Caisse *", selection: $fund) {
                        Text("CPAM Paris").tag("CPAM Paris")
                        Text("CPAM 92").tag("CPAM 92")
                        Text("MSA Île-de-France").tag("MSA Île-de-France")
                    }
                    Picker("Prescripteur", selection: $prescriber) {
                        Text("Dr Élodie Garnier").tag("Dr Élodie Garnier")
                        Text("Hôpital Saint-Joseph").tag("Hôpital Saint-Joseph")
                    }
                }

                Section("Télétransmission") {
                    Picker("Nature d’assurance", selection: $insuranceNature) {
                        ForEach(["10 - Maladie", "13 - Régime local", "30 - Maternité", "41 - Accident du travail"], id: \.self) { Text($0) }
                    }
                    Picker("Pièce justificative", selection: $proofNature) {
                        ForEach(["0 - Aucune", "2 - Carte d’assuré social", "4 - Carte VITALE", "9 - Service PEC"], id: \.self) { Text($0) }
                    }
                    Picker("Code d’exonération", selection: $exemptionCode) {
                        ForEach(["0 - Pas d’exonération", "4 - ALD", "8 - Régime général", "20 - HAC", "21 - THAC"], id: \.self) { Text($0) }
                    }
                    Button("Appliquer le raccourci ALD") {
                        insuranceNature = "10 - Maladie"
                        proofNature = "2 - Carte d’assuré social"
                        exemptionCode = "4 - ALD"
                    }
                }

                Section {
                    Text("Les contrôles NIR et réglementaires définitifs seront exécutés par le backend. Cette fenêtre valide uniquement le parcours et l’ergonomie.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            .navigationTitle(patient == nil ? "Nouveau patient" : "Modifier le patient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        onSave()
                        dismiss()
                    }
                    .disabled(firstName.trimmed.isEmpty || lastName.trimmed.isEmpty)
                }
                KeyboardDoneToolbar()
            }
            .onAppear {
                guard let patient else { return }
                civility = patient.civility
                firstName = patient.firstName
                lastName = patient.lastName
                nir = patient.nir
                phone = patient.phone
                city = patient.city
                fund = patient.fund
            }
        }
    }
}

struct PrescriptionsModuleView: View {
    @State private var query = ""
    @State private var selectedPrescription: PrescriptionCardModel?
    @State private var isPresentingForm = false
    @State private var feedback: String?

    private var filtered: [PrescriptionCardModel] {
        GuidePreviewData.prescriptions.filter {
            query.isEmpty || $0.number.localizedCaseInsensitiveContains(query) ||
            $0.patientName.localizedCaseInsensitiveContains(query) || $0.prescriber.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(
                title: "Prescriptions",
                subtitle: "Ordonnances, séries et consommation des transports.",
                icon: "doc.text.fill",
                primaryTitle: "Nouvelle prescription",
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

            GuideSearchField(placeholder: "Patient, numéro, prescripteur…", query: $query)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            ForEach(filtered) { prescription in
                PrescriptionCard(prescription: prescription)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedPrescription = prescription }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { selectedPrescription = prescription } label: {
                            Label("Info", systemImage: "info.circle")
                        }
                        .tint(TSFTheme.forest)
                        Button { feedback = "Transport préparé depuis \(prescription.number)." } label: {
                            Label("Transport", systemImage: "car.side.fill")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { feedback = "Suppression simulée." } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PageBackground())
        .sheet(item: $selectedPrescription) { prescription in
            PrescriptionInfoView(prescription: prescription)
        }
        .sheet(isPresented: $isPresentingForm) {
            PrescriptionFormView {
                feedback = "Prescription ajoutée dans la démonstration."
            }
        }
    }
}

private struct PrescriptionCard: View {
    let prescription: PrescriptionCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(prescription.patientName)
                        .font(.headline)
                        .foregroundStyle(TSFTheme.ink)
                    Text("\(prescription.number) · \(prescription.date.guideDayText)")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                GuideStatusPill(text: prescription.status)
            }
            Label(prescription.prescriber, systemImage: "stethoscope")
                .font(.subheadline)
                .foregroundStyle(TSFTheme.secondaryInk)
            ProgressView(value: Double(prescription.completedTransports), total: Double(prescription.plannedTransports))
                .tint(prescription.completedTransports + 1 >= prescription.plannedTransports ? TSFTheme.warning : TSFTheme.forest)
            Text("\(prescription.completedTransports) transports effectués sur \(prescription.plannedTransports)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TSFTheme.secondaryInk)
        }
        .tsfCard(padding: 16)
    }
}

private struct PrescriptionInfoView: View {
    @Environment(\.dismiss) private var dismiss
    let prescription: PrescriptionCardModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(prescription.patientName)
                            .font(.title2.bold())
                        Text("Nombre de transports effectués : \(prescription.completedTransports) / \(prescription.plannedTransports)")
                            .font(.headline)
                        ProgressView(value: Double(prescription.completedTransports), total: Double(prescription.plannedTransports))
                            .tint(TSFTheme.forest)
                    }
                    .padding(.vertical, 8)
                } header: { Text("Info prescription") }

                Section("Historique de la série") {
                    ForEach(0..<prescription.completedTransports, id: \.self) { index in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(Calendar.current.date(byAdding: .day, value: -index * 2, to: .now)?.guideDayText ?? "")
                                    .font(.body.weight(.semibold))
                                Text(index.isMultiple(of: 2) ? "Sens Aller" : "Sens Retour")
                                    .font(.caption)
                                    .foregroundStyle(TSFTheme.secondaryInk)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(TSFTheme.forest)
                        }
                    }
                }
            }
            .navigationTitle(prescription.number)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
        }
    }
}

private struct PrescriptionFormView: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: () -> Void
    @State private var label = ""
    @State private var date = Date.now
    @State private var patient = "Claire Martin"
    @State private var prescriber = "Dr Élodie Garnier"
    @State private var fund = "CPAM Paris"
    @State private var planned = 1
    @State private var isSeries = false
    @State private var isLongDistance = false
    @State private var isHospitalization = false
    @State private var isDialysis = false
    @State private var isDirectPayment = true
    @State private var applyTPMR = false
    @State private var oldConvention = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Ordonnance") {
                    TextField("Libellé *", text: $label)
                    DatePicker("Date *", selection: $date, displayedComponents: .date)
                    Picker("Patient *", selection: $patient) {
                        ForEach(GuidePreviewData.patients.map(\.fullName), id: \.self) { Text($0) }
                    }
                    Picker("Prescripteur *", selection: $prescriber) {
                        Text("Dr Élodie Garnier").tag("Dr Élodie Garnier")
                        Text("Hôpital Saint-Joseph").tag("Hôpital Saint-Joseph")
                    }
                    Picker("Caisse *", selection: $fund) {
                        Text("CPAM Paris").tag("CPAM Paris")
                        Text("CPAM 92").tag("CPAM 92")
                    }
                    Stepper("Transports prévus : \(planned)", value: $planned, in: 1...99)
                }

                Section("Contexte") {
                    Toggle("Paiement direct", isOn: $isDirectPayment)
                    Toggle("Prescription en série", isOn: $isSeries)
                    Toggle("Longue distance", isOn: $isLongDistance)
                    Toggle("Hospitalisation", isOn: $isHospitalization)
                    Toggle("Dialyse", isOn: $isDialysis)
                }

                Section("Tarification par défaut") {
                    Toggle("Transports d’avant le 01/11/2025", isOn: $oldConvention)
                    Picker("Forfait", selection: .constant("FX1")) {
                        Text("FX1").tag("FX1")
                        Text("Départemental").tag("Départemental")
                    }
                    Toggle("Appliquer le supplément TPMR", isOn: $applyTPMR)
                }
            }
            .navigationTitle("Nouvelle prescription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") { onSave(); dismiss() }
                        .disabled(label.trimmed.isEmpty)
                }
                KeyboardDoneToolbar()
            }
        }
    }
}
