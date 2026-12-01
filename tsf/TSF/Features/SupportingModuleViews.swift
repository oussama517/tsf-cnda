import SwiftUI

struct SupportingModuleView: View {
    @Environment(AppStore.self) private var store
    let section: AppSection
    @State private var query = ""
    @State private var selectedFilter = "Tous"
    @State private var startDate = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
    @State private var endDate = Date.now
    @State private var feedback: String?
    @State private var isShowingResetConfirmation = false
    @State private var isShowingB2Settings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GuideModuleHeader(
                    title: section.title,
                    subtitle: section.summary,
                    icon: section.icon,
                    primaryTitle: primaryTitle,
                    primaryAction: primaryTitle == nil ? nil : { feedback = primaryFeedback }
                )

                if let feedback { FeedbackBanner(message: feedback, kind: .success) }

                controls
                moduleContent

                if section == .administration {
                    resetDemoCard
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PageBackground())
        .id(section)
        .alert("Réinitialiser toutes les données locales ?", isPresented: $isShowingResetConfirmation) {
            Button("Annuler", role: .cancel) {}
            Button("Réinitialiser", role: .destructive) {
                Task { _ = await store.resetDemoDatabase() }
            }
        } message: {
            Text("Les comptes créés sur ce simulateur seront supprimés. Cette action est irréversible.")
        }
        .sheet(isPresented: $isShowingB2Settings) {
            NavigationStack {
                PrototypeCompanyB2SettingsView()
            }
        }
    }

    private var primaryTitle: String? {
        switch section {
        case .transmissions: "Créer un lot"
        case .noemieReturns: "Actualiser"
        case .financialTracking: "Nouveau règlement"
        case .reports: "Générer un état"
        case .sharedTransports: "Nouveau groupe"
        case .structure: "Ajouter"
        default: nil
        }
    }

    private var primaryFeedback: String {
        switch section {
        case .transmissions: "Création de lot ouverte en mode démonstration."
        case .noemieReturns: "Retours NOEMIE actualisés avec les données mockées."
        case .financialTracking: "Fenêtre de règlement prête."
        case .reports: "État généré avec les données de démonstration."
        case .sharedTransports: "Nouveau groupe de transport partagé préparé."
        case .structure: "Fenêtre d’ajout ouverte."
        default: "Action terminée."
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch section {
        case .transmissions:
            GuideSearchField(placeholder: "Numéro de lot ou caisse…", query: $query)
            Picker("Statut", selection: $selectedFilter) {
                ForEach(["Tous", "Préparé", "Envoyé", "Accepté", "Rejeté"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
        case .noemieReturns:
            GuideSearchField(placeholder: "Numéro, centre, référence…", query: $query)
            Picker("Statut", selection: $selectedFilter) {
                Text("Tous").tag("Tous")
                Text("Acquittés").tag("Acquittés")
                Text("Rejetés").tag("Rejetés")
            }
            .pickerStyle(.segmented)
        case .financialTracking:
            Picker("Flux financier", selection: $selectedFilter) {
                ForEach(["Factures", "Règlements", "Avoirs", "Pertes"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            GuideSearchField(placeholder: "Tiers facturé…", query: $query)
        case .reports:
            HStack {
                DatePicker("Du", selection: $startDate, displayedComponents: .date)
                DatePicker("Au", selection: $endDate, displayedComponents: .date)
            }
            .tsfCard(padding: 14)
        case .sharedTransports:
            Picker("État", selection: $selectedFilter) {
                ForEach(["Tous", "À organiser", "Confirmés", "Terminés"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
        case .structure:
            Picker("Structure", selection: $selectedFilter) {
                ForEach(["Société", "Chauffeurs", "Véhicules", "Utilisateurs"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var moduleContent: some View {
        switch section {
        case .transmissions:
            TransmissionCards()
        case .noemieReturns:
            NoemieCards()
        case .financialTracking:
            FinancialCards()
        case .reports:
            ReportCards(onAction: { feedback = $0 })
        case .sharedTransports:
            SharedTransportCards()
        case .structure:
            StructureCards(selection: selectedFilter, onOpenB2Settings: { isShowingB2Settings = true })
        case .administration:
            AdministrationCards()
        default:
            GenericStoredRows(rows: store.sectionRows, query: query)
        }
    }

    private var resetDemoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Données de démonstration", systemImage: "externaldrive.badge.checkmark")
                .font(.headline)
            Text("Supprime les comptes créés localement, restaure le compte demo et recrée les données fictives.")
                .font(.subheadline)
                .foregroundStyle(TSFTheme.secondaryInk)
            Button(role: .destructive) { isShowingResetConfirmation = true } label: {
                Label("Réinitialiser les données de démonstration", systemImage: "arrow.counterclockwise.circle.fill")
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
            }
            .buttonStyle(.bordered)
            .disabled(store.databaseResetAction.isLoading)
        }
        .tsfCard()
    }
}

private struct TransmissionCards: View {
    var body: some View {
        ForEach([("Lot 2026-045", "CPAM Paris", "8 factures", "786,30 €", "En traitement"), ("Lot 2026-044", "CPAM 92", "12 factures", "1 248,60 €", "Accepté")], id: \.0) { lot in
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lot.0).font(.headline)
                        Text(lot.1).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    Spacer()
                    GuideStatusPill(text: lot.4)
                }
                Divider()
                HStack {
                    Label(lot.2, systemImage: "doc.on.doc.fill")
                    Spacer()
                    Text(lot.3).font(.headline)
                }
                .font(.subheadline)
                Menu("Actions") {
                    Button("Ouvrir les factures") {}
                    Button("Bordereau") {}
                    Button("Tout imprimer") {}
                    Button("Télétransmettre — simulation") {}
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .tsfCard(padding: 16)
        }
    }
}

private struct NoemieCards: View {
    var body: some View {
        ForEach([("Retour N-2481", "CPAM Paris", "Lot 2026-044", "1 248,60 €", "Acquitté"), ("Retour N-2480", "CPAM 92", "F-2026-086", "96,80 €", "Rejeté")], id: \.0) { item in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.0).font(.headline)
                        Text(item.1).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    Spacer()
                    GuideStatusPill(text: item.4)
                }
                HStack {
                    Label(item.2, systemImage: "link")
                    Spacer()
                    Text(item.3).font(.headline)
                }
                .font(.subheadline)
                Button("Ouvrir le rapprochement facture ↔ lot ↔ règlement") {}
                    .font(.caption.weight(.bold))
            }
            .tsfCard(padding: 16)
        }
    }
}

private struct FinancialCards: View {
    var body: some View {
        HStack(spacing: 12) {
            FinancialMetric(title: "À encaisser", value: "642,80 €", color: TSFTheme.warning)
            FinancialMetric(title: "Rejets", value: "96,80 €", color: TSFTheme.danger)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Facture F-2026-093").font(.headline)
            Text("Jean Dupont · Solde dû 114,80 €").foregroundStyle(TSFTheme.secondaryInk)
            HStack {
                Button("Régler") {}
                Button("Associer une perte") {}
                Button("Créer un avoir") {}
            }
            .buttonStyle(.bordered)
            .font(.caption.weight(.bold))
        }
        .tsfCard(padding: 16)
    }
}

private struct FinancialMetric: View {
    let title: String
    let value: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption).foregroundStyle(TSFTheme.secondaryInk)
            Text(value).font(.title3.bold()).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tsfCard(padding: 15)
    }
}

private struct ReportCards: View {
    let onAction: (String) -> Void
    var body: some View {
        ForEach([("Journal des ventes", "doc.text.fill"), ("Journal des règlements", "eurosign.circle.fill"), ("Journal des avoirs", "arrow.uturn.backward.circle.fill")], id: \.0) { report in
            HStack {
                Image(systemName: report.1)
                    .foregroundStyle(TSFTheme.forest)
                    .frame(width: 44, height: 44)
                    .background(TSFTheme.mint, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading) {
                    Text(report.0).font(.headline)
                    Text("PDF et export comptable mockés").font(.caption).foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                Menu {
                    Button("Aperçu PDF") { onAction("Aperçu du \(report.0.lowercased()) préparé.") }
                    Button("Exporter") { onAction("Export du \(report.0.lowercased()) préparé.") }
                    Button("Imprimer") { onAction("Impression simulée.") }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
            }
            .tsfCard(padding: 14)
        }
    }
}

private struct SharedTransportCards: View {
    var body: some View {
        ForEach([("Groupe A", "Clinique du Parc", "2 patients", "14:15", "Confirmé"), ("Groupe B", "Centre médical Pasteur", "3 patients", "Demain 08:00", "À organiser")], id: \.0) { group in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(group.0).font(.headline)
                        Text(group.1).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    Spacer()
                    GuideStatusPill(text: group.4)
                }
                HStack {
                    Label(group.2, systemImage: "person.2.fill")
                    Spacer()
                    Label(group.3, systemImage: "clock.fill")
                }
                .font(.subheadline)
            }
            .tsfCard(padding: 16)
        }
    }
}

private struct StructureCards: View {
    let selection: String
    let onOpenB2Settings: () -> Void
    var body: some View {
        switch selection {
        case "Chauffeurs":
            GenericStoredRows(rows: [SectionRow(id: "driver1", title: "Camille Martin", detail: "Conductrice · Carte professionnelle TAXI-DEMO-01", status: "Active"), SectionRow(id: "driver2", title: "Nora Petit", detail: "Conductrice · Carte professionnelle TAXI-DEMO-02", status: "Active")], query: "")
        case "Véhicules":
            GenericStoredRows(rows: [SectionRow(id: "car1", title: "AB-123-TS", detail: "Berline · ADS-075-001 · Non TPMR", status: "Disponible"), SectionRow(id: "car2", title: "VSL-208-TS", detail: "VSL · ADS-092-002 · TPMR", status: "En course")], query: "")
        case "Utilisateurs":
            GenericStoredRows(rows: [SectionRow(id: "user1", title: "Camille Martin", detail: "Administrateur", status: "Compte actif"), SectionRow(id: "user2", title: "Nora Petit", detail: "Gestionnaire", status: "Compte actif")], query: "")
        default:
            VStack(alignment: .leading, spacing: 12) {
                Label("Facturation B2 / SEFi", systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.forest)
                Text("Identifiant AM, numérotation, lieu de signature et tarifs conventionnels repris sur toutes les factures.")
                    .font(.subheadline)
                    .foregroundStyle(TSFTheme.secondaryInk)
                Button("Configurer le profil B2", action: onOpenB2Settings)
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.forest)
            }
            .tsfCard(padding: 16)
            GenericStoredRows(rows: [SectionRow(id: "company", title: "TSF Mobilité Santé", detail: "SIRET 123 456 789 00012 · Europe/Paris", status: "Active"), SectionRow(id: "activities", title: "Activités", detail: "Taxi, Ambulance, VSL", status: "À jour")], query: "")
        }
    }
}

private struct AdministrationCards: View {
    @State private var expanded = "Société"
    private let sections = ["Société", "Numérotation", "Paramètres", "Impression & Signatures", "Export Comptable", "Sélections par défaut", "Interface"]

    var body: some View {
        ForEach(sections, id: \.self) { title in
            DisclosureGroup(isExpanded: Binding(get: { expanded == title }, set: { if $0 { expanded = title } })) {
                VStack(alignment: .leading, spacing: 10) {
                    adminRows(for: title)
                }
                .padding(.top, 12)
            } label: {
                Text(title).font(.headline).foregroundStyle(TSFTheme.ink)
            }
            .tint(TSFTheme.forest)
            .tsfCard(padding: 16)
        }
    }

    @ViewBuilder
    private func adminRows(for section: String) -> some View {
        switch section {
        case "Société":
            LabeledContent("N° d’agrément", value: "AG-TSF-75001")
            LabeledContent("SIRET", value: "123 456 789 00012")
            LabeledContent("Fuseau horaire", value: "Europe/Paris")
        case "Numérotation":
            LabeledContent("Prochaine facture", value: "F-2026-095")
            LabeledContent("Prochain avoir", value: "A-2026-004")
            LabeledContent("Prochain lot", value: "Lot 2026-046")
        case "Paramètres":
            Toggle("Alertes de chevauchement", isOn: .constant(true))
            Toggle("Masquer les montants aux chauffeurs", isOn: .constant(false))
        case "Impression & Signatures":
            LabeledContent("Papier", value: "A4")
            LabeledContent("Modèle facture", value: "CPAM 606b")
            Button("Configurer la signature de société") {}
        case "Export Comptable":
            LabeledContent("Compte clients", value: "411000")
            LabeledContent("Produits transport", value: "706000")
            LabeledContent("TVA", value: "445710")
        case "Sélections par défaut":
            LabeledContent("Chauffeur", value: "Camille Martin")
            LabeledContent("Règlement NOEMIE", value: "Virement")
        default:
            Picker("Format des listes", selection: .constant("Cartes")) {
                Text("Cartes").tag("Cartes")
                Text("Grille").tag("Grille")
            }
            Toggle("Gestes de balayage", isOn: .constant(true))
        }
    }
}

private struct GenericStoredRows: View {
    let rows: [SectionRow]
    let query: String

    var body: some View {
        let filtered = rows.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query) }
        if filtered.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "tray").font(.largeTitle).foregroundStyle(TSFTheme.forest)
                Text("Aucun élément").font(.headline)
                Text("Les données apparaîtront ici lorsqu’elles seront disponibles.").font(.subheadline).foregroundStyle(TSFTheme.secondaryInk)
            }
            .frame(maxWidth: .infinity)
            .tsfCard(padding: 28)
        } else {
            ForEach(filtered) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.title).font(.headline)
                        Text(row.detail).font(.subheadline).foregroundStyle(TSFTheme.secondaryInk)
                    }
                    Spacer()
                    GuideStatusPill(text: row.status)
                }
                .tsfCard(padding: 16)
            }
        }
    }
}
