import SwiftUI

struct AkosSubsectionModuleView: View {
    let subsection: AppSubsection

    @ViewBuilder
    var body: some View {
        switch subsection {
        case .vehicles: AkosVehiclesView()
        case .drivers: AkosDriversView()
        case .tariffs: AkosTariffsView()
        case .vat: AkosVATView()
        case .options: AkosOptionsView()
        default: AkosGenericReferenceView(subsection: subsection)
        }
    }
}

private struct AkosGenericReferenceView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    let subsection: AppSubsection
    @State private var query = ""
    @State private var draft = PrototypeReferenceDraft()
    @State private var showsEditor = false
    @State private var showsOptions = false
    @State private var pendingDeletion: PrototypeReferenceItem?
    @State private var feedback: String?

    private var rows: [PrototypeReferenceItem] {
        workflow.referenceCatalog.items(for: subsection).filter { row in
            query.trimmed.isEmpty || [row.title, row.code, row.detail, row.department]
                .joined(separator: " ").localizedCaseInsensitiveContains(query.trimmed)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: subsection.title, subtitle: subtitle, icon: subsection.icon)
                TSFListActionBar(query: $query, placeholder: placeholder, onCreate: create, onOptions: { showsOptions = true })
                if let feedback { FeedbackBanner(message: feedback, kind: .success) }

                if rows.isEmpty {
                    TSFModuleEmptyState(title: "Pas de données", message: "Ajoutez un premier élément dans \(subsection.title.lowercased()).", icon: subsection.icon, retryTitle: "Ajouter", onRetry: create)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(rows) { row in
                            referenceCard(row)
                                .contentShape(Rectangle())
                                .onTapGesture { edit(row) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) { pendingDeletion = row } label: { Label("Supprimer", systemImage: "trash") }
                                    Button { edit(row) } label: { Label("Modifier", systemImage: "pencil") }.tint(TSFTheme.forest)
                                }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showsEditor) {
            AkosReferenceEditor(subsection: subsection, draft: $draft) {
                workflow.referenceCatalog.save(draft, in: subsection)
                feedback = "\(draft.title.trimmed) enregistré dans la session."
                showsEditor = false
            }
        }
        .confirmationDialog("Options", isPresented: $showsOptions) {
            Button("Trier par nom") { feedback = "Tri alphabétique appliqué à l’affichage." }
            Button("Exporter la liste") { feedback = "Export simulé préparé." }
            Button("Annuler", role: .cancel) {}
        }
        .alert("Supprimer cet élément ?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Annuler", role: .cancel) { pendingDeletion = nil }
            Button("Supprimer", role: .destructive) {
                if let id = pendingDeletion?.id { workflow.referenceCatalog.delete(id, from: subsection) }
                pendingDeletion = nil
            }
        } message: {
            Text("Les écrans déjà ouverts conserveront leur brouillon, mais cet élément ne sera plus proposé dans les sélecteurs.")
        }
    }

    private var subtitle: String {
        switch subsection {
        case .funds: "Organismes payeurs proposés dans les prescriptions et les lots."
        case .mutuals: "Complémentaires et paramètres de télétransmission."
        case .prescribers: "Professionnels et établissements réutilisables."
        case .sites: "Lieux fréquents avec coordonnées et identifiants FINESS."
        case .articles: "Prestations proposées dans les factures libres."
        case .miscellaneousClients: "Tiers hors parcours du transport sanitaire."
        case .contacts: "Carnet de contacts de la structure."
        case .postalCodes: "Communes, départements et codes INSEE."
        case .paymentMethods: "Moyens d’encaissement du reste à charge."
        default: subsection.title
        }
    }

    private var placeholder: String {
        subsection == .funds || subsection == .mutuals ? "Nom, code…" : "Nom, numéro…"
    }

    private func create() {
        draft = PrototypeReferenceDraft()
        showsEditor = true
    }

    private func edit(_ row: PrototypeReferenceItem) {
        draft = PrototypeReferenceDraft(row)
        showsEditor = true
    }

    private func referenceCard(_ row: PrototypeReferenceItem) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: subsection.icon)
                .foregroundStyle(TSFTheme.forest)
                .frame(width: 42, height: 42)
                .background(TSFTheme.mint, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.title).font(.headline)
                    Spacer()
                    GuideStatusPill(text: row.status)
                }
                Text(row.code).font(.subheadline.weight(.semibold)).foregroundStyle(TSFTheme.forest)
                Text(row.detail).font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                HStack(spacing: 6) {
                    if row.isTeletransmissible { GuideStatusPill(text: "Télétrans.") }
                    if !row.department.isEmpty { GuideStatusPill(text: "Dép. \(row.department)") }
                }
            }
        }
        .tsfCard(padding: 14)
    }
}

private struct AkosReferenceEditor: View {
    @Environment(\.dismiss) private var dismiss
    let subsection: AppSubsection
    @Binding var draft: PrototypeReferenceDraft
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Identification") {
                    TextField(titleLabel, text: $draft.title)
                    TextField(codeLabel, text: $draft.code)
                    TextField(detailLabel, text: $draft.detail, axis: .vertical)
                        .lineLimit(2...4)
                    TextField("Département", text: $draft.department)
                        .keyboardType(.numberPad)
                    Picker("Statut", selection: $draft.status) {
                        ForEach(["Actif", "Inactif", "À vérifier"], id: \.self) { Text($0) }
                    }
                }
                if subsection == .funds || subsection == .mutuals {
                    Section("Échanges") { Toggle("Télétransmission disponible", isOn: $draft.isTeletransmissible) }
                }
                Section {
                    Label("Données mockées : Claude reliera cette fiche au référentiel de la société.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            .navigationTitle(draft.editingID == nil ? "Ajouter" : "Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer", action: onSave).fontWeight(.bold).disabled(draft.title.trimmed.isEmpty || draft.code.trimmed.isEmpty) }
            }
        }
    }

    private var titleLabel: String { subsection == .prescribers ? "Nom du prescripteur *" : "Nom *" }
    private var codeLabel: String {
        switch subsection {
        case .prescribers: "N° AM / FINESS / RPPS *"
        case .postalCodes: "Code postal *"
        case .articles: "Code article *"
        default: "Code *"
        }
    }
    private var detailLabel: String { subsection == .prescribers ? "Structure, spécialité et contact" : "Détail" }
}

private struct AkosVehiclesView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var query = ""
    @State private var editing: PrototypeVehicleReference?
    @State private var showsEditor = false
    @State private var pendingDeletion: PrototypeVehicleReference?
    @State private var feedback: String?

    private var rows: [PrototypeVehicleReference] {
        workflow.referenceCatalog.vehicles.filter { query.isEmpty || "\($0.designation) \($0.registration) \($0.adsNumber)".localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: "Véhicules", subtitle: "ADS, immatriculation et paramètres déterminant le tarif.", icon: "car.side.fill")
                TSFListActionBar(query: $query, placeholder: "Désignation, plaque, ADS…", onCreate: { editing = nil; showsEditor = true }, onOptions: { feedback = "Export véhicules simulé." })
                if let feedback { FeedbackBanner(message: feedback, kind: .success) }
                ForEach(rows) { vehicle in
                    VStack(alignment: .leading, spacing: 11) {
                        HStack { Text(vehicle.designation).font(.headline); Spacer(); GuideStatusPill(text: vehicle.isActive ? "Actif" : "Inactif") }
                        Text("ADS \(vehicle.adsNumber) · DÉP \(vehicle.adsDepartment)").font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                        Divider()
                        Text(vehicle.registration)
                            .font(.system(.title3, design: .monospaced, weight: .bold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .overlay { RoundedRectangle(cornerRadius: 8).stroke(TSFTheme.ink, lineWidth: 1.5) }
                        Label("Depuis \(vehicle.startDate.formatted(date: .numeric, time: .omitted))", systemImage: "calendar")
                            .font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    .tsfCard(padding: 15)
                    .contentShape(Rectangle())
                    .onTapGesture { editing = vehicle; showsEditor = true }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { pendingDeletion = vehicle } label: { Label("Supprimer", systemImage: "trash") }
                        Button { editing = vehicle; showsEditor = true } label: { Label("Modifier", systemImage: "pencil") }.tint(TSFTheme.forest)
                    }
                }
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .sheet(isPresented: $showsEditor) {
            AkosVehicleEditor(vehicle: editing) { value in
                if let index = workflow.referenceCatalog.vehicles.firstIndex(where: { $0.id == value.id }) { workflow.referenceCatalog.vehicles[index] = value } else { workflow.referenceCatalog.vehicles.insert(value, at: 0) }
                feedback = "Véhicule enregistré et disponible dans les transports."
                showsEditor = false
            }
        }
        .alert("Supprimer ce véhicule ?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Annuler", role: .cancel) { pendingDeletion = nil }
            Button("Supprimer", role: .destructive) { if let id = pendingDeletion?.id { workflow.referenceCatalog.vehicles.removeAll { $0.id == id } }; pendingDeletion = nil }
        }
    }
}

private struct AkosVehicleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (PrototypeVehicleReference) -> Void
    @State private var value: PrototypeVehicleReference
    @State private var reminder = ""

    init(vehicle: PrototypeVehicleReference?, onSave: @escaping (PrototypeVehicleReference) -> Void) {
        self.onSave = onSave
        _value = State(initialValue: vehicle ?? .init(id: UUID(), designation: "", registration: "", adsDepartment: "78", adsNumber: "", adsINSEE: "", adsFundCode: "", startDate: .now, tollBadge: "", isTPMR: false, isActive: true, reminders: []))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Véhicule") {
                    TextField("Désignation *", text: $value.designation)
                    TextField("N° Immatriculation *", text: $value.registration)
                    Text("Le département d’ADS détermine la grille tarifaire applicable.").font(.footnote).foregroundStyle(TSFTheme.secondaryInk)
                    TextField("Département d’ADS *", text: $value.adsDepartment).keyboardType(.numberPad)
                    TextField("Numéro ADS *", text: $value.adsNumber)
                    TextField("Code commune ADS", text: $value.adsINSEE).keyboardType(.numberPad)
                    TextField("Code caisse ADS", text: $value.adsFundCode).keyboardType(.numberPad)
                    DatePicker("Date de début", selection: $value.startDate, displayedComponents: .date)
                    TextField("Code télépéage", text: $value.tollBadge)
                    Toggle("Compatible TPMR", isOn: $value.isTPMR)
                    Toggle("Actif", isOn: $value.isActive)
                }
                Section("Rappels") {
                    ForEach(value.reminders, id: \.self) { Label($0, systemImage: "bell") }
                    HStack { TextField("Nouveau rappel", text: $reminder); Button("Ajouter") { if !reminder.trimmed.isEmpty { value.reminders.append(reminder.trimmed); reminder = "" } } }
                }
            }
            .navigationTitle("Véhicule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(value) }.fontWeight(.bold).disabled(value.designation.trimmed.isEmpty || value.registration.trimmed.isEmpty || value.adsNumber.trimmed.isEmpty) }
            }
        }
    }
}

private struct AkosDriversView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var query = ""
    @State private var editing: PrototypeDriverReference?
    @State private var showsEditor = false
    @State private var pendingDeletion: PrototypeDriverReference?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: "Chauffeurs", subtitle: "Personnel actif et véhicule attribué par défaut.", icon: "person.text.rectangle.fill")
                TSFListActionBar(query: $query, placeholder: "Nom, carte professionnelle…", onCreate: { editing = nil; showsEditor = true })
                ForEach(workflow.referenceCatalog.drivers.filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }) { driver in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack { Text(driver.displayName).font(.headline); Spacer(); GuideStatusPill(text: driver.isActive ? "Actif" : "Inactif") }
                        Text(driver.professionalCard).font(.subheadline).foregroundStyle(TSFTheme.forest)
                        if let vehicle = workflow.referenceCatalog.vehicles.first(where: { $0.id == driver.assignedVehicleID }) { Label(vehicle.designation, systemImage: "car.fill").font(.caption) }
                        Text("DÉP \(driver.department)").font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    .tsfCard(padding: 15).contentShape(Rectangle()).onTapGesture { editing = driver; showsEditor = true }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { pendingDeletion = driver } label: { Label("Supprimer", systemImage: "trash") }
                        Button { editing = driver; showsEditor = true } label: { Label("Modifier", systemImage: "pencil") }.tint(TSFTheme.forest)
                    }
                }
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PageBackground())
        .sheet(isPresented: $showsEditor) {
            AkosDriverEditor(driver: editing, vehicles: workflow.referenceCatalog.vehicles) { driver in
                if let index = workflow.referenceCatalog.drivers.firstIndex(where: { $0.id == driver.id }) { workflow.referenceCatalog.drivers[index] = driver } else { workflow.referenceCatalog.drivers.insert(driver, at: 0) }
                showsEditor = false
            }
        }
        .alert("Supprimer ce chauffeur ?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Annuler", role: .cancel) { pendingDeletion = nil }
            Button("Supprimer", role: .destructive) { if let id = pendingDeletion?.id { workflow.referenceCatalog.drivers.removeAll { $0.id == id } }; pendingDeletion = nil }
        }
    }
}

private struct AkosDriverEditor: View {
    @Environment(\.dismiss) private var dismiss
    let vehicles: [PrototypeVehicleReference]
    let onSave: (PrototypeDriverReference) -> Void
    @State private var value: PrototypeDriverReference

    init(driver: PrototypeDriverReference?, vehicles: [PrototypeVehicleReference], onSave: @escaping (PrototypeDriverReference) -> Void) {
        self.vehicles = vehicles; self.onSave = onSave
        _value = State(initialValue: driver ?? .init(id: UUID(), firstName: "", lastName: "", professionalCard: "", department: "", assignedVehicleID: vehicles.first?.id, isActive: true))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Prénom *", text: $value.firstName)
                TextField("Nom *", text: $value.lastName)
                TextField("Carte professionnelle *", text: $value.professionalCard)
                TextField("Département", text: $value.department).keyboardType(.numberPad)
                Picker("Véhicule attribué", selection: $value.assignedVehicleID) { Text("Aucun").tag(nil as UUID?); ForEach(vehicles) { Text($0.designation).tag(Optional($0.id)) } }
                Toggle("Actif", isOn: $value.isActive)
            }
            .navigationTitle("Chauffeur").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(value) }.fontWeight(.bold).disabled(value.firstName.trimmed.isEmpty || value.lastName.trimmed.isEmpty || value.professionalCard.trimmed.isEmpty) }
            }
        }
    }
}

private struct AkosTariffsView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var editing: PrototypeTariffReference?
    @State private var showsEditor = false
    @State private var feedback: String?

    var body: some View {
        @Bindable var workflow = workflow
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: "Tarifs", subtitle: "Conventions mockées par département et date d’application.", icon: "eurosign.arrow.circlepath", primaryTitle: "Nouveau tarif", primaryAction: { editing = nil; showsEditor = true })
                if let feedback { FeedbackBanner(message: feedback, kind: .info) }
                ForEach(workflow.referenceCatalog.tariffs) { tariff in
                    Button { editing = tariff; showsEditor = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Dép. \(tariff.department)").font(.headline).foregroundStyle(TSFTheme.ink)
                                Text(tariff.convention).font(.subheadline.bold()).foregroundStyle(.blue)
                                Text("Application : \(tariff.effectiveDate.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                            }
                            Spacer(); Image(systemName: "chevron.right").foregroundStyle(TSFTheme.secondaryInk)
                        }.padding(.vertical, 12)
                    }.buttonStyle(.plain)
                    Divider()
                }
                Label("Ces montants ne sont pas réglementaires. Le moteur serveur reste l’unique source de calcul.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(TSFTheme.warning).tsfCard(padding: 14)
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PageBackground())
        .sheet(isPresented: $showsEditor) {
            AkosTariffEditor(tariff: editing) { tariff in
                if let index = workflow.referenceCatalog.tariffs.firstIndex(where: { $0.id == tariff.id }) { workflow.referenceCatalog.tariffs[index] = tariff } else { workflow.referenceCatalog.tariffs.insert(tariff, at: 0) }
                feedback = "Tarif mocké enregistré."
                showsEditor = false
            }
        }
    }
}

private struct AkosTariffEditor: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (PrototypeTariffReference) -> Void
    @State private var value: PrototypeTariffReference

    init(tariff: PrototypeTariffReference?, onSave: @escaping (PrototypeTariffReference) -> Void) {
        self.onSave = onSave
        _value = State(initialValue: tariff ?? .init(id: UUID(), department: "", convention: "Convention 2026 V1", effectiveDate: .now, forfaitDayCents: 0, forfaitNightCents: 0, kilometerCents: 0, waitingCents: 0, localSupplementCodes: ["01", "02", "03"]))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Convention") { TextField("Département *", text: $value.department).keyboardType(.numberPad); TextField("Convention *", text: $value.convention); DatePicker("Date d’application", selection: $value.effectiveDate, displayedComponents: .date) }
                Section("Grille de démonstration") {
                    centsField("Forfait jour", value: $value.forfaitDayCents)
                    centsField("Forfait nuit 20:00–08:00", value: $value.forfaitNightCents)
                    centsField("Tarif kilométrique", value: $value.kilometerCents)
                    centsField("Attente", value: $value.waitingCents)
                    LabeledContent("Suppléments disponibles", value: value.localSupplementCodes.joined(separator: ", "))
                }
            }
            .navigationTitle("Tarif").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(value) }.fontWeight(.bold).disabled(value.department.trimmed.isEmpty || value.convention.trimmed.isEmpty) } }
        }
    }

    private func centsField(_ title: String, value: Binding<Int>) -> some View {
        HStack { Text(title); Spacer(); TextField("Centimes", value: value, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 100); Text("ct").foregroundStyle(TSFTheme.secondaryInk) }
    }
}

private struct AkosVATView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var editing: PrototypeVATReference?
    @State private var showsEditor = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: "TVA", subtitle: "Taux datés utilisés hors calcul réglementaire B2.", icon: "percent", primaryTitle: "Ajouter", primaryAction: { editing = nil; showsEditor = true })
                ForEach(workflow.referenceCatalog.vatRates) { rate in
                    VStack(spacing: 7) { Text(rate.label).font(.headline).foregroundStyle(.blue); Text("Taux : \(rate.rate.formatted()) %"); Text("Date d’application : \(rate.effectiveDate.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(TSFTheme.secondaryInk) }
                        .frame(maxWidth: .infinity).tsfCard(padding: 16).onTapGesture { editing = rate; showsEditor = true }
                }
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PageBackground())
        .sheet(isPresented: $showsEditor) {
            AkosVATEditor(rate: editing) { rate in
                if let index = workflow.referenceCatalog.vatRates.firstIndex(where: { $0.id == rate.id }) { workflow.referenceCatalog.vatRates[index] = rate } else { workflow.referenceCatalog.vatRates.insert(rate, at: 0) }
                showsEditor = false
            }
        }
    }
}

private struct AkosVATEditor: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (PrototypeVATReference) -> Void
    @State private var value: PrototypeVATReference
    init(rate: PrototypeVATReference?, onSave: @escaping (PrototypeVATReference) -> Void) { self.onSave = onSave; _value = State(initialValue: rate ?? .init(id: UUID(), label: "", rate: 0, effectiveDate: .now)) }
    var body: some View {
        NavigationStack { Form { TextField("Libellé *", text: $value.label); TextField("Taux", value: $value.rate, format: .number).keyboardType(.decimalPad); DatePicker("Date d’application", selection: $value.effectiveDate, displayedComponents: .date) }
            .navigationTitle("TVA").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(value) }.fontWeight(.bold).disabled(value.label.trimmed.isEmpty) } }
        }
    }
}

private struct AkosOptionsView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var phone = "06 00 00 00 00"
    @State private var siret = "123 456 789 00012"
    @State private var postalCode = "75015"
    @State private var city = "Paris"
    @State private var timezone = "Europe/Paris"
    @State private var numbering = "F-{AAAA}-{000000}"
    @State private var printMode = "Spécifique à la convention"
    @State private var cardMode = "Carte"
    @State private var accountingExport = true
    @State private var gestures = true
    @State private var feedback: String?

    var body: some View {
        @Bindable var workflow = workflow
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GuideModuleHeader(title: "Options", subtitle: "Configuration fixe reprise automatiquement sur les documents.", icon: "slider.horizontal.3", primaryTitle: "Enregistrer", primaryAction: save)
                if let feedback { FeedbackBanner(message: feedback, kind: .success) }
                DisclosureGroup("Société") {
                    VStack(spacing: 12) {
                        Text("N° d’agrément : \(workflow.companyB2Profile.billingIdentifier)").font(.headline).frame(maxWidth: .infinity)
                        TSFOutlinedField("Nom", required: true) { TextField("Raison sociale", text: $workflow.companyB2Profile.companyName) }
                        TSFOutlinedField("Téléphone mobile") { TextField("Téléphone", text: $phone).keyboardType(.phonePad) }
                        TSFOutlinedField("N° SIRET") { TextField("SIRET", text: $siret).keyboardType(.numberPad) }
                        TSFOutlinedField("Adresse") { TextField("Adresse", text: $workflow.companyB2Profile.address) }
                        TSFOutlinedField("Code postal") { TextField("Code postal", text: $postalCode).keyboardType(.numberPad) }
                        TSFOutlinedField("Ville") { TextField("Ville", text: $city) }
                        Picker("Fuseau horaire", selection: $timezone) { Text("Europe/Paris").tag("Europe/Paris") }
                    }.padding(.top, 12)
                }.tsfCard(padding: 16)
                DisclosureGroup("Numérotation") { TSFOutlinedField("Format des factures") { TextField("Format", text: $numbering) }.padding(.top, 12) }.tsfCard(padding: 16)
                DisclosureGroup("Paramètres") { Toggle("Export comptable", isOn: $accountingExport).padding(.top, 12) }.tsfCard(padding: 16)
                DisclosureGroup("Impression & Signatures") {
                    VStack(spacing: 12) {
                        Button { feedback = "Sélection de logo simulée." } label: { Label("Choisir un logo", systemImage: "plus").frame(maxWidth: .infinity).padding(20).overlay { RoundedRectangle(cornerRadius: 14).stroke(style: StrokeStyle(lineWidth: 1, dash: [5])) } }.buttonStyle(.plain)
                        Picker("Support", selection: $printMode) { Text("Papier libre").tag("Papier libre"); Text("Spécifique à la convention").tag("Spécifique à la convention") }.pickerStyle(.segmented)
                        Button("Configurer la signature de bordé") { feedback = "Configuration de signature simulée." }.buttonStyle(.bordered)
                        Text("Les mentions légales restent gérées par le moteur documentaire.").font(.footnote).italic().foregroundStyle(TSFTheme.secondaryInk)
                    }.padding(.top, 12)
                }.tsfCard(padding: 16)
                DisclosureGroup("Export comptable") { Toggle("Activer l’export", isOn: $accountingExport).padding(.top, 12) }.tsfCard(padding: 16)
                DisclosureGroup("Sélections par défaut") { Text("Chauffeur : \(workflow.referenceCatalog.drivers.first?.displayName ?? "Aucun")").padding(.top, 12) }.tsfCard(padding: 16)
                DisclosureGroup("Interface") { VStack { Picker("Format des cartes", selection: $cardMode) { Text("Carte").tag("Carte"); Text("Grille").tag("Grille") }.pickerStyle(.segmented); Toggle("Utiliser les gestes", isOn: $gestures) }.padding(.top, 12) }.tsfCard(padding: 16)
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PageBackground()).scrollDismissesKeyboard(.interactively)
    }

    private func save() { feedback = "Options enregistrées dans la session. Elles seront reprises en lecture seule pendant la facturation." }
}

struct AkosNoemieModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var query = ""
    @State private var selected: PrototypeNoemieReturnItem?
    @State private var feedback: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GuideModuleHeader(title: "Retours NOEMIE", subtitle: "Acceptations et rejets rattachés aux lots.", icon: "envelope.badge.fill")
                TSFListActionBar(query: $query, placeholder: "N° retour, caisse…", createTitle: "Actualiser", onCreate: { feedback = "Retours NOEMIE actualisés avec les données de démonstration." })
                if let feedback { FeedbackBanner(message: feedback, kind: .success) }
                ForEach(workflow.referenceCatalog.noemieReturns.filter { query.isEmpty || "\($0.number) \($0.fundName)".localizedCaseInsensitiveContains(query) }) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Text(item.fundName).font(.headline); Spacer(); GuideStatusPill(text: item.rejectedActs > 0 ? "⚠ \(item.rejectedActs) rejet(s)" : "\(item.acceptedActs) acte(s)") }
                        Text("RETOUR N° \(item.number)").font(.caption.bold()).foregroundStyle(TSFTheme.secondaryInk)
                        HStack { Label(item.importedAt.guideDayText, systemImage: "calendar"); Spacer(); Text(item.amountCents.tsfCurrency).font(.headline) }
                    }.tsfCard(padding: 15).contentShape(Rectangle()).onTapGesture { selected = item }
                }
            }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(PageBackground())
        .sheet(item: $selected) { AkosNoemieDetail(item: $0) }
    }
}

private struct AkosNoemieDetail: View {
    @Environment(\.dismiss) private var dismiss
    let item: PrototypeNoemieReturnItem
    @State private var feedback: String?
    var body: some View {
        NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 14) {
            if let feedback { FeedbackBanner(message: feedback, kind: .success) }
            PrototypeValueRow(label: "Numéro", value: item.number); PrototypeValueRow(label: "Date import", value: item.importedAt.guideDayText); PrototypeValueRow(label: "Nom centre", value: item.fundName); PrototypeValueRow(label: "Référence", value: item.reference); PrototypeValueRow(label: "Montant actes", value: item.amountCents.tsfCurrency)
            PrototypeSectionTitle(title: "Infos Lots", systemImage: "shippingbox.fill")
            Button { feedback = "Ouverture du lot \(item.batchNumber) simulée." } label: { HStack { Text(item.batchNumber); Spacer(); Image(systemName: "magnifyingglass") } }.buttonStyle(.bordered)
            Button("Bordereau") { feedback = "Bordereau NOEMIE simulé ouvert." }.buttonStyle(.borderedProminent).tint(TSFTheme.forest).frame(maxWidth: .infinity)
        }.padding(20) }.background(PageBackground()).navigationTitle("Retour NOEMIE").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } } }
    }
}

struct AkosFinancialModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var kind = PrototypeFinancialKind.invoice
    @State private var query = ""
    @State private var feedback: String?
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            GuideModuleHeader(title: "Suivi financier", subtitle: "Factures, règlements et avoirs sans modifier les documents validés.", icon: "eurosign.circle.fill")
            GuideSearchField(placeholder: "Sélectionner un tiers facturé", query: $query)
            Picker("Flux", selection: $kind) { ForEach(PrototypeFinancialKind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if let feedback { FeedbackBanner(message: feedback, kind: .success) }
            ForEach(workflow.referenceCatalog.financialEntries.filter { $0.kind == kind && (query.isEmpty || $0.thirdParty.localizedCaseInsensitiveContains(query)) }) { item in
                VStack(alignment: .leading, spacing: 9) { HStack { Text(item.reference).font(.headline); Spacer(); GuideStatusPill(text: item.status) }; Text(item.thirdParty).foregroundStyle(TSFTheme.secondaryInk); HStack { Text(item.date.guideDayText); Spacer(); Text(item.amountCents.tsfCurrency).font(.headline) }; Menu("Actions") { Button("Rapprocher") { feedback = "Rapprochement simulé." }; Button("Créer un avoir") { feedback = "Brouillon d’avoir simulé." } } }.tsfCard(padding: 15)
            }
        }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity) }.background(PageBackground())
    }
}

struct AkosReportsModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var kind = "Journal des ventes"
    @State private var start = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
    @State private var end = Date.now
    @State private var feedback: String?
    private let kinds = ["Journal des ventes", "Ventes encaissées", "Règlements", "Parts à facturer", "Retards de transport", "Export comptable"]
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            GuideModuleHeader(title: "États", subtitle: "Journaux et exports sur une période.", icon: "chart.bar.doc.horizontal.fill")
            Picker("Journaux à imprimer", selection: $kind) { ForEach(kinds, id: \.self) { Text($0) } }.tsfCard(padding: 14)
            Text(kind).font(.title3.bold()).frame(maxWidth: .infinity)
            DatePicker("Date de début", selection: $start, displayedComponents: .date).tsfCard(padding: 14)
            DatePicker("Date de fin", selection: $end, in: start..., displayedComponents: .date).tsfCard(padding: 14)
            if let feedback { FeedbackBanner(message: feedback, kind: .success) }
            HStack { Spacer(); Button("Imprimer", systemImage: "printer.fill") { workflow.referenceCatalog.registerReport(kind: kind, start: start, end: end); feedback = "Aperçu et impression simulés." }.buttonStyle(.borderedProminent).tint(TSFTheme.forest) }
            ForEach(workflow.referenceCatalog.reportRequests) { request in HStack { VStack(alignment: .leading) { Text(request.kind).font(.headline); Text("\(request.startDate.guideDayText) – \(request.endDate.guideDayText)").font(.caption) }; Spacer(); GuideStatusPill(text: request.status) }.tsfCard(padding: 14) }
        }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity) }.background(PageBackground())
    }
}

struct AkosSharedTransportsModuleView: View {
    var body: some View {
        VStack(spacing: 18) {
            GuideModuleHeader(title: "Transports partagés", subtitle: "Courses partagées reçues d’autres structures.", icon: "person.3.fill")
            Spacer()
            TSFModuleEmptyState(title: "Aucun transport partagé", message: "Aucun transport partagé reçu pour le moment.", icon: "car.2.fill")
            Spacer()
        }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity).background(PageBackground())
    }
}

struct AkosFreeInvoicesModuleView: View {
    @Environment(PrototypeWorkflowStore.self) private var workflow
    @State private var query = ""
    @State private var showsForm = false
    @State private var feedback: String?
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            GuideModuleHeader(title: "Factures libres", subtitle: "Devis et prestations hors transport sanitaire.", icon: "square.and.pencil")
            TSFListActionBar(query: $query, placeholder: "N° devis/facture…", onCreate: { showsForm = true }, onOptions: { feedback = "Options d’export simulées." })
            if let feedback { FeedbackBanner(message: feedback, kind: .success) }
            ForEach(workflow.referenceCatalog.freeInvoices.filter { query.isEmpty || "\($0.number) \($0.account)".localizedCaseInsensitiveContains(query) }) { invoice in
                HStack { VStack(alignment: .leading, spacing: 5) { Text(invoice.number).font(.headline); Text(invoice.account).foregroundStyle(TSFTheme.secondaryInk); Text(invoice.kind).font(.caption) }; Spacer(); VStack(alignment: .trailing) { GuideStatusPill(text: invoice.status); Text(invoice.totalCents.tsfCurrency).font(.headline) } }.tsfCard(padding: 15)
            }
        }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity) }.background(PageBackground())
        .sheet(isPresented: $showsForm) { AkosFreeInvoiceEditor { kind, account, method, lines in workflow.referenceCatalog.addFreeInvoice(kind: kind, account: account, paymentMethod: method, lines: lines); feedback = "Document libre ajouté."; showsForm = false } }
    }
}

private struct AkosFreeInvoiceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PrototypeWorkflowStore.self) private var workflow
    let onSave: (String, String, String, [PrototypeFreeInvoiceLine]) -> Void
    @State private var kind = "Facture"
    @State private var account = ""
    @State private var paymentMethod = "Virement"
    @State private var lines: [PrototypeFreeInvoiceLine] = []
    @State private var lineLabel = ""
    @State private var linePrice = 0
    var body: some View {
        NavigationStack { Form {
            Section("En-tête") { Picker("Type", selection: $kind) { Text("Devis").tag("Devis"); Text("Facture").tag("Facture") }; DatePicker("Date", selection: .constant(.now), displayedComponents: .date); TextField("Compte de rattachement *", text: $account); Picker("Mode de règlement", selection: $paymentMethod) { ForEach(workflow.referenceCatalog.paymentMethods) { Text($0.title).tag($0.title) } } }
            Section("Lignes") { ForEach(lines) { line in LabeledContent("\(line.quantity) × \(line.label)", value: line.totalCents.tsfCurrency) }; TextField("Libellé", text: $lineLabel); TextField("Prix en centimes", value: $linePrice, format: .number).keyboardType(.numberPad); Button("Ajouter une ligne", systemImage: "plus") { guard !lineLabel.trimmed.isEmpty, linePrice > 0 else { return }; lines.append(.init(id: UUID(), label: lineLabel.trimmed, quantity: 1, unitPriceCents: linePrice, vatRate: 20)); lineLabel = ""; linePrice = 0 }; Button("Créer un article") { lineLabel = workflow.referenceCatalog.articles.first?.title ?? "Nouvel article" } }
        }.navigationTitle("Facture libre").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(kind, account.trimmed, paymentMethod, lines) }.fontWeight(.bold).disabled(account.trimmed.isEmpty || lines.isEmpty) } } }
    }
}
