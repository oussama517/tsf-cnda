import CryptoKit
import SwiftUI

/// Préparation d'une facture de la campagne CNDA, branchée sur le serveur.
///
/// POURQUOI CET ÉCRAN EXISTE
///
/// La rubrique Factures est une vue de prototype : ses listes viennent du jeu de
/// démonstration local. Elle ne peut donc ni montrer une facture réelle, ni
/// recueillir une attestation, ni afficher le refus du serveur — or le cahier de
/// test réclame précisément « les copies d'écran des messages d'erreur affichés
/// à l'utilisateur » pour les cas non passants.
///
/// Cet écran fait le strict nécessaire pour la campagne, et rien de plus : les
/// factures de transport de la société, les contrôles que `b2_invoice_readiness`
/// renvoie, l'attestation trajet par trajet, la signature du transporteur, puis
/// la validation, le lot et le fichier. Chaque action est un appel serveur ;
/// aucun état n'est déduit côté application.
struct CndaBillingView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var invoices: [InvoiceSummaryDTO] = []
    @State private var selected: InvoiceSummaryDTO?
    @State private var issues: [InvoiceIssue] = []
    @State private var transports: [InvoiceTransportDTO] = []
    @State private var batch: TransmissionBatchDTO?
    @State private var file: TransmissionFileDTO?
    @State private var banner: (message: String, kind: FeedbackBanner.Kind)?
    @State private var isWorking = false
    @State private var attestationCible: InvoiceTransportDTO?
    @State private var montreSignature = false
    @State private var montreAttestationAssure = false
    @State private var papier: String?

    var body: some View {
        NavigationStack {
            List {
                // Sans facture choisie, le message s'affiche en tête ; avec une
                // facture, il s'affiche sous les boutons qui l'ont provoqué.
                if selected == nil, let banner {
                    FeedbackBanner(message: banner.message, kind: banner.kind)
                        .listRowSeparator(.hidden)
                }

                Section("Factures de transport") {
                    if invoices.isEmpty {
                        Text("Aucune facture. Préremplissez un cas depuis « Cas de test ».")
                            .font(.footnote)
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                    ForEach(invoices) { invoice in
                        Button {
                            Task { await choisir(invoice) }
                        } label: {
                            InvoiceRow(invoice: invoice, isSelected: invoice.id == selected?.id)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let selected {
                    Section("Contrôles du serveur") {
                        if issues.isEmpty {
                            Label("Aucun contrôle bloquant : la facture peut être validée.",
                                  systemImage: "checkmark.seal")
                                .font(.footnote)
                                .foregroundStyle(TSFTheme.ink)
                        }
                        ForEach(issues) { issue in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.message).font(.footnote)
                                    Text(issue.code)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(TSFTheme.secondaryInk)
                                }
                            } icon: {
                                Image(systemName: issue.isBlocking ? "exclamationmark.octagon.fill" : "exclamationmark.triangle")
                                    .foregroundStyle(issue.isBlocking ? .red : TSFTheme.gold)
                            }
                        }
                    }

                    Section("Trajets et attestation") {
                        ForEach(transports) { transport in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Trajet \(transport.legPosition)").font(.footnote.bold())
                                    Text("\(transport.origin) → \(transport.destination)")
                                        .font(.caption)
                                        .foregroundStyle(TSFTheme.secondaryInk)
                                }
                                Spacer()
                                if transport.isAttested {
                                    Label("Attesté", systemImage: "checkmark.circle.fill")
                                        .font(.caption)
                                        .labelStyle(.iconOnly)
                                }
                                // Le bouton reste offert une fois l'attestation
                                // posée : `attest_transport` la remplace, et une
                                // case oubliée doit pouvoir se corriger sans
                                // repartir d'une facture neuve.
                                Button(transport.isAttested ? "Corriger" : "Attester") {
                                    attestationCible = transport
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.bold())
                            }
                        }
                    }

                    Section("Préparation") {
                        Button("Attestation de l'assuré") { montreAttestationAssure = true }
                        Button("Signature du transporteur") { montreSignature = true }
                        Button("Appliquer la tarification") { Task { await tarifer(selected) } }
                        Button("Valider la facture") { Task { await valider(selected) } }
                        Button("Mettre en lot") { Task { await mettreEnLot(selected) } }
                        Button("Produire le fichier") { Task { await produireFichier() } }
                            .disabled(batch == nil)
                        Button("Produire le support papier (606b)") { Task { await produirePapier(selected) } }
                    }
                    .disabled(isWorking)

                    if let banner {
                        Section {
                            FeedbackBanner(message: banner.message, kind: banner.kind)
                                .listRowSeparator(.hidden)
                        }
                    }

                    if let papier {
                        Section("Support papier") {
                            Text(papier)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }

                    if let batch {
                        Section("Lot et fichier") {
                            LabeledContent("Lot", value: batch.number)
                            LabeledContent("Statut", value: batch.status)
                            if let file {
                                LabeledContent("Fichier", value: file.filename)
                                LabeledContent("Enregistrements", value: String(file.recordCount))
                                LabeledContent("Total", value: euros(file.totalCents))
                                Text(file.content)
                                    .font(.caption2.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Préparation CNDA")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Actualiser") { Task { await recharger() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                }
            }
            .sheet(item: $attestationCible) { transport in
                CndaAttestationSheet(transport: transport) { lieu, date, impossible, refusPartage in
                    Task { await attester(transport, lieu: lieu, date: date,
                                          impossible: impossible, refusPartage: refusPartage) }
                }
            }
            .sheet(isPresented: $montreSignature) {
                CndaSignatureSheet { strokes in
                    Task { await signer(strokes: strokes) }
                }
            }
            .sheet(isPresented: $montreAttestationAssure) {
                CndaInsuredAttestationSheet(defaultDate: dateDuPremierTrajet) { lieu, date, impossible, strokes in
                    Task { await attesterAssure(lieu: lieu, date: date,
                                                impossible: impossible, strokes: strokes) }
                }
            }
            .task { await recharger() }
        }
    }

    // MARK: - Appels serveur

    private func recharger() async {
        do {
            // Un ordre STABLE, la plus récente en tête : l'ordre rendu par le
            // serveur changeait à chaque modification, et la facture qu'on
            // venait de traiter se déplaçait dans la liste.
            invoices = try await store.billing.transportInvoices()
                .sorted { $0.number.localizedStandardCompare($1.number) == .orderedDescending }
            // Un échec précédent ne doit pas rester affiché sous une liste qui,
            // elle, vient d'être rechargée sans erreur.
            if banner?.kind == .error { banner = nil }
            if let courante = selected,
               let rafraichie = invoices.first(where: { $0.id == courante.id }) {
                await choisir(rafraichie)
            }
        } catch {
            banner = (error.localizedDescription, .error)
        }
    }

    private func choisir(_ invoice: InvoiceSummaryDTO) async {
        // Le support papier et le dernier message appartiennent à la facture
        // qui les a produits : ils ne suivent pas l'utilisateur sur une autre.
        if invoice.id != selected?.id {
            papier = nil
            banner = nil
            // Le lot affiché est celui de la facture qui l'a créé : le garder
            // ferait produire, depuis une autre facture, le fichier de ce lot.
            batch = nil
            file = nil
        }
        selected = invoice
        do {
            issues = try await store.billing.issues(invoiceID: invoice.id)
            transports = try await store.billing.invoiceTransports(invoiceID: invoice.id)
        } catch {
            banner = (error.localizedDescription, .error)
        }
    }

    private func attester(_ transport: InvoiceTransportDTO, lieu: String, date: Date,
                          impossible: Bool, refusPartage: Bool) async {
        await enchainer("Attestation enregistrée.") {
            try await store.signatures.attest(transportID: transport.id, place: lieu, on: date,
                                              assetID: nil, signatureImpossible: impossible,
                                              sharedTransportRefused: refusPartage)
        }
    }

    /// Le « Fait à / Le » de l'assuré porte la date du transport, pas celle de
    /// la saisie : c'est à la fin de la course qu'il atteste.
    private var dateDuPremierTrajet: Date? {
        CndaAttestationSheet.jour(transports.first?.scheduledAt)
    }

    private func attesterAssure(lieu: String, date: Date, impossible: Bool,
                                strokes: [[CGPoint]]) async {
        guard let selected else { return }
        await enchainer(impossible ? "Impossibilité de signer enregistrée."
                                   : "Attestation de l'assuré enregistrée.") {
            var asset: SignatureAssetDTO?
            if !impossible {
                asset = try await store.signatures.register(kind: .patientAttestation, strokes: strokes)
            }
            try await store.signatures.signAsInsured(invoiceID: selected.id, assetID: asset?.id,
                                                     signatureImpossible: impossible,
                                                     place: lieu, on: date)
        }
    }

    private func signer(strokes: [[CGPoint]]) async {
        guard let selected else { return }
        await enchainer("Signature du transporteur enregistrée.") {
            let asset = try await store.signatures.register(kind: .carrierSignature, strokes: strokes)
            try await store.signatures.signAsCarrier(invoiceID: selected.id, assetID: asset.id, place: nil)
        }
    }

    private func tarifer(_ invoice: InvoiceSummaryDTO) async {
        await enchainer("Tarification appliquée par le serveur.") {
            _ = try await store.billing.applyPricing(invoiceID: invoice.id)
        }
    }

    private func valider(_ invoice: InvoiceSummaryDTO) async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await store.billing.validate(invoiceID: invoice.id)
            banner = ("Facture validée et figée.", .success)
        } catch BillingError.incomplete {
            // Le serveur refuse la validation : l'utilisateur doit lire POURQUOI,
            // avec les messages du serveur, là où il vient d'agir — et non un
            // compte de points à retrouver plus haut dans la liste.
            let bloquants = ((try? await store.billing.issues(invoiceID: invoice.id)) ?? [])
                .filter(\.isBlocking)
            banner = (Self.refusDeValidation(bloquants), .error)
        } catch {
            banner = (error.localizedDescription, .error)
        }
        if let selected { await choisir(selected) }
    }

    static func refusDeValidation(_ bloquants: [InvoiceIssue]) -> String {
        guard !bloquants.isEmpty else {
            return BillingError.incomplete(blocking: 1).localizedDescription
        }
        return (["Validation refusée par le serveur : la facture reste en brouillon."]
                + bloquants.map { "• \($0.message)" })
            .joined(separator: "\n")
    }

    private func mettreEnLot(_ invoice: InvoiceSummaryDTO) async {
        await enchainer("Lot créé.") {
            batch = try await store.billing.createBatch(invoiceIDs: [invoice.id])
            file = nil
        }
    }

    private func produireFichier() async {
        guard let batch else { return }
        await enchainer("Fichier B2 produit. Aucun envoi n'a eu lieu.") {
            file = try await store.billing.buildFile(batchID: batch.id)
        }
    }

    /// Le 606b de la facture validée, volet de l'organisme de paiement.
    ///
    /// Le document est produit par la voie normale — instantané serveur, rendu,
    /// enregistrement de son empreinte, dépôt —, puis RETÉLÉCHARGÉ : ce qui est
    /// rangé dans les Documents de l'application est l'octet près le fichier
    /// conservé par le serveur, et son empreinte est revérifiée.
    private func produirePapier(_ invoice: InvoiceSummaryDTO) async {
        await enchainer("Support papier produit et vérifié.") {
            let document = try await store.documents.produce(invoiceID: invoice.id)
            let url = try await store.documents.signedURL(for: document, expiresIn: 120)
            let (donnees, _) = try await URLSession.shared.data(from: url)
            let empreinte = SHA256.hash(data: donnees).map { String(format: "%02x", $0) }.joined()
            guard empreinte == document.sha256 else { throw DocumentError.digestMismatch }
            let dossier = try FileManager.default
                .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("CNDA", isDirectory: true)
            try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
            let nom = "\(invoice.number)_606b_volet_organisme.pdf"
            try donnees.write(to: dossier.appendingPathComponent(nom), options: .atomic)
            papier = "\(nom)\n\(document.pageCount) page(s), \(donnees.count) octets\nSHA-256 \(empreinte)\nidentique au document conservé par le serveur"
        }
    }

    /// Une action serveur, son message, et le rechargement des contrôles.
    ///
    /// Le refus du serveur est affiché tel quel : c'est lui que le cahier veut
    /// voir en copie d'écran pour les cas non passants.
    private func enchainer(_ succes: String, _ action: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await action()
            banner = (succes, .success)
        } catch {
            banner = (error.localizedDescription, .error)
        }
        if let selected { await choisir(selected) }
    }

    private func euros(_ cents: Int) -> String {
        String(format: "%.2f €", Double(cents) / 100)
    }
}

private struct InvoiceRow: View {
    let invoice: InvoiceSummaryDTO
    let isSelected: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(invoice.number).font(.footnote.bold())
                Text(invoice.title).font(.caption).foregroundStyle(TSFTheme.secondaryInk)
            }
            Spacer()
            Text(invoice.status).font(.caption2.bold())
            if isSelected { Image(systemName: "checkmark").font(.caption.bold()) }
        }
    }
}

/// Attestation de fin de transport : lieu, date, et les deux cases que le
/// formulaire 606b porte mot pour mot.
struct CndaAttestationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transport: InvoiceTransportDTO
    let onValidate: (String, Date, Bool, Bool) -> Void

    @State private var lieu = ""
    @State private var date: Date
    @State private var impossible = false
    @State private var refusPartage = false

    init(transport: InvoiceTransportDTO, onValidate: @escaping (String, Date, Bool, Bool) -> Void) {
        self.transport = transport
        self.onValidate = onValidate
        // L'attestation se recueille à la fin de la course : sa date est celle
        // du trajet, pas celle de la saisie. Partir d'aujourd'hui ferait dater
        // une attestation d'un jour où aucun transport n'a eu lieu.
        _date = State(initialValue: Self.jour(transport.scheduledAt) ?? Date())
    }

    static func jour(_ horodatage: String?) -> Date? {
        guard let horodatage, horodatage.count >= 10 else { return nil }
        let formateur = DateFormatter()
        formateur.calendar = Calendar(identifier: .gregorian)
        formateur.locale = Locale(identifier: "en_US_POSIX")
        formateur.timeZone = TimeZone(identifier: "Europe/Paris")
        formateur.dateFormat = "yyyy-MM-dd"
        return formateur.date(from: String(horodatage.prefix(10)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Trajet \(transport.legPosition)") {
                    Text("\(transport.origin) → \(transport.destination)")
                        .font(.footnote)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Section("Attestation") {
                    TextField("Lieu", text: $lieu)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Toggle("Impossibilité de signer", isOn: $impossible)
                    Toggle("Refus du transport partagé", isOn: $refusPartage)
                }
            }
            .navigationTitle("Attester le transport")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Enregistrer") {
                        onValidate(lieu, date, impossible, refusPartage)
                        dismiss()
                    }
                    .disabled(lieu.trimmed.isEmpty)
                }
            }
        }
    }
}

/// Attestation de l'assuré, portée par la facture : son « Fait à / Le », puis
/// son tracé ou l'impossibilité de signer. Le formulaire 606b imprime ce couple
/// séparément de celui de l'entreprise.
private struct CndaInsuredAttestationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let defaultDate: Date?
    let onValidate: (String, Date, Bool, [[CGPoint]]) -> Void

    @State private var lieu = ""
    @State private var date: Date
    @State private var impossible = false
    @State private var strokes: [[CGPoint]] = []
    @State private var courant: [CGPoint] = []

    init(defaultDate: Date?, onValidate: @escaping (String, Date, Bool, [[CGPoint]]) -> Void) {
        self.defaultDate = defaultDate
        self.onValidate = onValidate
        _date = State(initialValue: defaultDate ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Attestation de l'assuré") {
                    TextField("Lieu", text: $lieu)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Toggle("Impossibilité de signer", isOn: $impossible)
                }

                if !impossible {
                    Section("Signature de l'assuré") {
                        Canvas { context, _ in
                            for trace in strokes + (courant.isEmpty ? [] : [courant]) {
                                guard let debut = trace.first else { continue }
                                var chemin = Path()
                                chemin.move(to: debut)
                                for point in trace.dropFirst() { chemin.addLine(to: point) }
                                context.stroke(chemin, with: .color(TSFTheme.ink),
                                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            }
                        }
                        .frame(minHeight: 220)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { valeur in courant.append(valeur.location) }
                                .onEnded { _ in
                                    if courant.count > 1 { strokes.append(courant) }
                                    courant = []
                                }
                        )
                        Button("Effacer") { strokes = []; courant = [] }
                    }
                }
            }
            .navigationTitle("Attestation de l'assuré")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Enregistrer") {
                        onValidate(lieu, date, impossible, strokes)
                        dismiss()
                    }
                    .disabled(lieu.trimmed.isEmpty || (!impossible && strokes.isEmpty))
                }
            }
        }
    }
}

/// Pavé de signature du transporteur : un tracé réel, enregistré par le serveur.
private struct CndaSignatureSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onValidate: ([[CGPoint]]) -> Void

    @State private var strokes: [[CGPoint]] = []
    @State private var courant: [CGPoint] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Signez dans le cadre.")
                    .font(.footnote)
                    .foregroundStyle(TSFTheme.secondaryInk)

                Canvas { context, _ in
                    for trace in strokes + (courant.isEmpty ? [] : [courant]) {
                        guard let debut = trace.first else { continue }
                        var chemin = Path()
                        chemin.move(to: debut)
                        for point in trace.dropFirst() { chemin.addLine(to: point) }
                        context.stroke(chemin, with: .color(TSFTheme.ink),
                                       style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 300)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(TSFTheme.gold.opacity(0.6), lineWidth: 1) }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { valeur in courant.append(valeur.location) }
                        .onEnded { _ in
                            if courant.count > 1 { strokes.append(courant) }
                            courant = []
                        }
                )

                HStack {
                    Button("Effacer") { strokes = []; courant = [] }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Enregistrer") {
                        onValidate(strokes)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(strokes.isEmpty)
                }
            }
            .padding()
            .navigationTitle("Signature du transporteur")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Annuler") { dismiss() } }
            }
        }
    }
}
