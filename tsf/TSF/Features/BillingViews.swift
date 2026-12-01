import SwiftUI

struct InvoicesModuleView: View {
    @State private var query = ""
    @State private var filter = "Toutes"
    @State private var selectedInvoice: InvoiceCardModel?
    @State private var isPresentingForm = false
    @State private var feedback: String?

    private var filtered: [InvoiceCardModel] {
        GuidePreviewData.invoices.filter { invoice in
            let matchesQuery = query.isEmpty || invoice.number.localizedCaseInsensitiveContains(query) || invoice.patientName.localizedCaseInsensitiveContains(query)
            let matchesFilter = filter == "Toutes" || invoice.status == filter || (filter == "Rejetées" && invoice.rejected)
            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        List {
            GuideModuleHeader(
                title: "Factures",
                subtitle: "Cycle complet : Brouillon, À valider, Définitive, Télétransmise, Acquittée ou Rejetée.",
                icon: "doc.plaintext.fill",
                primaryTitle: "Nouvelle facture",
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

            GuideSearchField(placeholder: "Numéro ou patient…", query: $query)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 6, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Picker("Filtrer les factures", selection: $filter) {
                ForEach(["Toutes", "À valider", "Télétransmise", "Rejetées"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 12, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(filtered) { invoice in
                InvoiceCard(invoice: invoice)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedInvoice = invoice }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { selectedInvoice = invoice } label: {
                            Label("Modifier", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { feedback = "Aperçu PDF préparé pour \(invoice.number)." } label: {
                            Label("Aperçu", systemImage: "doc.richtext")
                        }
                        .tint(TSFTheme.forest)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PageBackground())
        .sheet(item: $selectedInvoice) { invoice in
            InvoiceDetailView(invoice: invoice)
        }
        .sheet(isPresented: $isPresentingForm) {
            InvoiceCreationView {
                feedback = "Facture créée dans la démonstration avec le statut À valider."
            }
        }
    }
}

private struct InvoiceCard: View {
    let invoice: InvoiceCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(invoice.patientName)
                        .font(.headline)
                        .foregroundStyle(TSFTheme.ink)
                    Text("Facture \(invoice.number) · \(invoice.date.guideDayText)")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    GuideStatusPill(text: invoice.status)
                    if invoice.rejected && invoice.status != "Rejetée" {
                        GuideStatusPill(text: "Rejetée")
                    }
                }
            }

            Divider()
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Total facturé")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                    Text(invoice.total, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
                        .font(.title3.bold())
                        .foregroundStyle(TSFTheme.ink)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Solde dû")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                    Text(invoice.balance, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
                        .font(.headline.bold())
                        .foregroundStyle(invoice.balance > 0 ? TSFTheme.danger : TSFTheme.forest)
                }
            }
        }
        .tsfCard(padding: 16)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Touchez pour ouvrir la facture. Balayez pour les actions.")
    }
}

private struct InvoiceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let invoice: InvoiceCardModel
    @State private var tab = "Paiements"
    @State private var isCalculating = false
    @State private var isShowingPreview = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(invoice.patientName)
                                .font(.title2.bold())
                            Text(invoice.number)
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                        Spacer()
                        GuideStatusPill(text: invoice.status)
                    }

                    Picker("Vue de la facture", selection: $tab) {
                        Text("Paiements").tag("Paiements")
                        Text("Tarification").tag("Tarification")
                        Text("Répartition").tag("Répartition")
                    }
                    .pickerStyle(.segmented)

                    if isCalculating {
                        FeedbackBanner(message: "Veuillez patienter… recalcul des montants.", kind: .info)
                    }

                    detailContent

                    HStack(spacing: 10) {
                        Button {
                            isShowingPreview = true
                        } label: {
                            Label("Aperçu PDF", systemImage: "doc.richtext")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TSFTheme.forest)
                        .controlSize(.large)

                        Menu {
                            Button("Tout imprimer") {}
                            Button("Facture + annexes") {}
                            Button("Uniquement la facture") {}
                            Button("Uniquement les annexes") {}
                            Button("Lettre d’appel") {}
                        } label: {
                            Label("Imprimer", systemImage: "printer.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Text("Les calculs et statuts présentés sont mockés. Le moteur réglementaire et la génération officielle seront fournis par le backend.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                .padding(20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(PageBackground())
            .navigationTitle("Fiche facture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
            .sheet(isPresented: $isShowingPreview) {
                InvoicePDFPreview(invoice: invoice)
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch tab {
        case "Paiements":
            VStack(spacing: 0) {
                InvoiceValueRow(label: "Date de facturation", value: invoice.date.guideDayText)
                InvoiceValueRow(label: "Prescription liée", value: "P-1052")
                InvoiceValueRow(label: "Total", value: invoice.total.formatted(.currency(code: "EUR")))
                InvoiceValueRow(label: "Solde dû", value: invoice.balance.formatted(.currency(code: "EUR")), emphasized: invoice.balance > 0)
                InvoiceValueRow(label: "Lot de télétransmission", value: invoice.status == "Télétransmise" ? "Lot 2026-044" : "Non attribué")
            }
            .tsfCard(padding: 0)
        case "Tarification":
            VStack(spacing: 0) {
                InvoiceValueRow(label: "Forfait", value: "FX1 · 52,40 €")
                InvoiceValueRow(label: "Tarif kilométrique", value: "1,18 € / km")
                InvoiceValueRow(label: "Distance", value: "42 km")
                InvoiceValueRow(label: "Supplément TPMR", value: "0,00 €")
                InvoiceValueRow(label: "Péages", value: "8,20 €")
                InvoiceValueRow(label: "Base de remboursement", value: "118,00 €")
                Button("Recalculer la présentation") {
                    isCalculating = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { isCalculating = false }
                }
                .padding(16)
            }
            .tsfCard(padding: 0)
        default:
            VStack(spacing: 0) {
                InvoiceValueRow(label: "Part organisme", value: "100 % · 118,00 €")
                InvoiceValueRow(label: "Part mutuelle", value: "0 % · 0,00 €")
                InvoiceValueRow(label: "Part assuré", value: "10,40 €", emphasized: true)
                InvoiceValueRow(label: "Paiement direct", value: "Oui")
                InvoiceValueRow(label: "Total général", value: invoice.total.formatted(.currency(code: "EUR")), emphasized: true)
            }
            .tsfCard(padding: 0)
        }
    }
}

private struct InvoiceValueRow: View {
    let label: String
    let value: String
    var emphasized = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(TSFTheme.secondaryInk)
            Spacer()
            Text(value)
                .fontWeight(emphasized ? .bold : .semibold)
                .foregroundStyle(emphasized ? TSFTheme.danger : TSFTheme.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(16)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct InvoicePDFPreview: View {
    @Environment(\.dismiss) private var dismiss
    let invoice: InvoiceCardModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("FACTURE DE TRANSPORT EN TAXI CONVENTIONNÉ")
                                .font(.headline)
                            Spacer()
                            Text(invoice.number)
                                .font(.caption.monospaced())
                        }
                        Divider()
                        Group {
                            Text("Personne transportée : \(invoice.patientName)")
                            Text("Prescripteur : Dr Élodie Garnier")
                            Text("Organisme : CPAM Paris")
                        }
                        .font(.subheadline)
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(TSFTheme.secondaryInk, lineWidth: 1)
                            .frame(height: 150)
                            .overlay { Text("Transport effectué · Aller / Retour\nTarification · Parts organisme et assuré").multilineTextAlignment(.center) }
                        HStack {
                            Text("Entreprise : TSF Mobilité Santé")
                            Spacer()
                            Text(invoice.total, format: .currency(code: "EUR"))
                                .font(.title3.bold())
                        }
                    }
                    .padding(28)
                    .frame(width: 620)
                    .frame(minHeight: 820, alignment: .topLeading)
                    .background(.white)
                    .overlay {
                        Text("DOCUMENT TEMPORAIRE")
                            .font(.system(size: 44, weight: .black))
                            .foregroundStyle(TSFTheme.danger.opacity(0.10))
                            .rotationEffect(.degrees(-35))
                    }
                    .shadow(radius: 8)
                    .padding(20)
                }
                HStack {
                    Label("1 sur 1", systemImage: "doc.text")
                    Spacer()
                    Button { } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }
                    Button { } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                }
                .padding(.horizontal, 20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(invoice.number)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        }
    }
}

private struct InvoiceCreationView: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: () -> Void
    @State private var patient = "Claire Martin"
    @State private var transport = "Transport du jour · 08:00"
    @State private var directPayment = true
    @State private var usePEC = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Éléments à facturer") {
                    Picker("Patient", selection: $patient) {
                        ForEach(GuidePreviewData.patients.map(\.fullName), id: \.self) { Text($0) }
                    }
                    Picker("Transport", selection: $transport) {
                        Text("Transport du jour · 08:00").tag("Transport du jour · 08:00")
                        Text("Transport du jour · 10:10").tag("Transport du jour · 10:10")
                    }
                    Toggle("Paiement direct", isOn: $directPayment)
                    Toggle("Interroger PEC+ avant facturation", isOn: $usePEC)
                }

                Section("Aperçu mocké") {
                    LabeledContent("Base de remboursement", value: "118,00 €")
                    LabeledContent("Part organisme", value: "118,00 €")
                    LabeledContent("Part assuré", value: "10,40 €")
                    LabeledContent("Total", value: "128,40 €")
                }

                Section {
                    Text("La création réelle, la numérotation et le calcul B2 sont volontairement laissés au backend.")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            .navigationTitle("Nouvelle facture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Créer") { onSave(); dismiss() } }
            }
        }
    }
}

struct FreeInvoicesModuleView: View {
    @State private var documentType = "Facture"
    @State private var thirdParty = "Client particulier"
    @State private var paymentMethod = "Carte bancaire"
    @State private var isPresentingForm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GuideModuleHeader(
                    title: "Factures libres",
                    subtitle: "Devis et prestations hors circuit du transport sanitaire.",
                    icon: "square.and.pencil",
                    primaryTitle: "Nouveau document",
                    primaryAction: { isPresentingForm = true }
                )

                ForEach([("FL-018", "Assistance administrative", "Brouillon", "65,00 €"), ("FL-017", "Prestation complémentaire", "Envoyée", "82,00 €")], id: \.0) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.0).font(.headline)
                            Text(row.1).foregroundStyle(TSFTheme.secondaryInk)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 5) {
                            GuideStatusPill(text: row.2)
                            Text(row.3).font(.headline)
                        }
                    }
                    .tsfCard(padding: 16)
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .sheet(isPresented: $isPresentingForm) {
            NavigationStack {
                Form {
                    Picker("Type de document", selection: $documentType) {
                        Text("Devis").tag("Devis")
                        Text("Facture").tag("Facture")
                    }
                    DatePicker("Date", selection: .constant(.now), displayedComponents: .date)
                    Picker("Mode de règlement", selection: $paymentMethod) {
                        ForEach(["Carte bancaire", "Chèque", "Espèces", "Virement"], id: \.self) { Text($0) }
                    }
                    TextField("Tiers", text: $thirdParty)
                    Section("Lignes") {
                        LabeledContent("Prestation diverse", value: "65,00 €")
                        Button("Créer un article", systemImage: "plus") {}
                    }
                }
                .navigationTitle("Facture libre")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { isPresentingForm = false } }
                    ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { isPresentingForm = false } }
                }
            }
        }
    }
}
