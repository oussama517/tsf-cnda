import SwiftUI

/// Rubrique Télétransmission, branchée sur le serveur.
///
/// C'est l'écran qui rend le pré-examen CNDA possible : préparer un lot,
/// produire le fichier B2, l'inspecter, l'exporter et le marquer envoyé, puis
/// enregistrer le retour reçu.
///
/// La vue ne connaît pas Supabase. Elle ne voit que `BillingRepository`, et
/// n'effectue aucun calcul : les montants et la structure du fichier
/// appartiennent au serveur, que le cahier des charges consolidé rend seul
/// responsable des données non forçables.
struct TransmissionModuleView: View {
    @Environment(AppStore.self) private var store

    @State private var batches: [TransmissionBatchDTO] = []
    @State private var files: [UUID: TransmissionFileDTO] = [:]
    @State private var gaps: [B2LayoutGap] = []
    @State private var state: AsyncActionState = .idle
    @State private var inspected: TransmissionFileDTO?
    @State private var showsReturnImport = false

    // Pièces du dossier de conformité : test technique, retours relevés,
    // traçabilité du barème et plan de tests.
    @State private var returns: [ReturnFileDTO] = []
    @State private var awaiting: [BatchAwaitingReturnDTO] = []
    @State private var technicalFile: TechnicalTestFileDTO?
    @State private var preflight: PreflightReport?
    @State private var showsSecuredData = false
    @State private var showsCaseLibrary = false
    @State private var showsCndaBilling = false
    @State private var showsTestPlan = false
    @State private var repackageTarget: TransmissionBatchDTO?
    @State private var repackageReason = ""

    var body: some View {
        List {
            GuideModuleHeader(
                title: "Télétransmission",
                subtitle: "Lots B2, fichier de facturation et retours NOEMIE.",
                icon: "antenna.radiowaves.left.and.right",
                primaryTitle: "Actualiser",
                primaryAction: { Task { await reload() } }
            )
            .transmissionListHeader()

            // Les deux pièces que le dossier réclame en plus des flux : la
            // preuve de traçabilité du barème (§ 2.7) et le plan de tests à
            // recopier dans le classeur du CNDA.
            HStack(spacing: 10) {
                Button {
                    showsSecuredData = true
                } label: {
                    Label("Sécurisation des données", systemImage: "lock.doc")
                }
                .buttonStyle(.bordered)

                Button {
                    showsTestPlan = true
                } label: {
                    Label("Plan de tests", systemImage: "tablecells")
                }
                .buttonStyle(.bordered)

                Button {
                    showsCaseLibrary = true
                } label: {
                    Label("Cas de test", systemImage: "books.vertical")
                }
                .buttonStyle(.bordered)

                // Préparation d'une facture réelle : attestation, signature,
                // validation, lot et fichier. La rubrique Factures, elle, reste
                // une vue de prototype et ne montre aucune donnée du serveur.
                Button {
                    showsCndaBilling = true
                } label: {
                    Label("Préparation CNDA", systemImage: "doc.badge.gearshape")
                }
                .buttonStyle(.bordered)
            }
            .font(.caption.bold())
            .transmissionListRow()

            switch state {
            case let .failure(message):
                FeedbackBanner(message: message, kind: .error).transmissionListRow()
            case let .success(message):
                FeedbackBanner(message: message, kind: .success).transmissionListRow()
            default:
                EmptyView()
            }

            if !gaps.isEmpty {
                // Le pré-examen se prépare en connaissance de cause : ces
                // positions viennent d'une déduction, faute de la norme B2 de
                // juin 2007. Les taire ferait passer une supposition pour un
                // acquis.
                FeedbackBanner(
                    message: "\(gaps.count) position\(gaps.count > 1 ? "s" : "") du plan B2 reste\(gaps.count > 1 ? "nt" : "") à confirmer contre la norme de juin 2007.",
                    kind: .info
                )
                .transmissionListRow()
            }

            if state.isLoading && batches.isEmpty {
                HStack { Spacer(); ProgressView("Chargement des lots…"); Spacer() }
                    .transmissionListRow()
            } else if batches.isEmpty {
                ContentUnavailableView(
                    "Aucun lot",
                    systemImage: "tray",
                    description: Text("Validez une facture, puis préparez un lot depuis la rubrique Factures.")
                )
                .transmissionListRow()
            }

            // Le volet technique interdit de déposer la demande de conformité
            // tant qu'un flux transmis n'a pas reçu son RSP, et donne 48 heures
            // ouvrées comme délai normal.
            if !awaiting.isEmpty {
                let late = awaiting.filter(\.isOverdue).count
                FeedbackBanner(
                    message: late > 0
                        ? "\(awaiting.count) lot\(awaiting.count > 1 ? "s" : "") sans retour, dont \(late) au-delà de 48 h. Le dossier de conformité ne peut pas être déposé."
                        : "\(awaiting.count) lot\(awaiting.count > 1 ? "s" : "") transmis attend\(awaiting.count > 1 ? "ent" : "") son RSP. Délai normal : 48 h ouvrées.",
                    kind: late > 0 ? .error : .info
                )
                .transmissionListRow()
            }

            ForEach(batches) { batch in
                BatchCard(
                    batch: batch,
                    file: files[batch.id],
                    onBuild: { Task { await buildFile(batch) } },
                    onInspect: { if let file = files[batch.id] { inspected = file } },
                    onSend: { Task { await send(batch) } },
                    onReturn: { showsReturnImport = true },
                    onTechnicalTest: { Task { await produceTechnicalFile(batch) } },
                    onPreflight: { Task { await runPreflight(batch) } },
                    onRepackage: { repackageTarget = batch; repackageReason = "" }
                )
                .transmissionListRow(vertical: 6)
            }

            // --- Retours relevés dans la boîte aux lettres -----------------
            //
            // « Fournir la copie écran montrant la récupération de ce message et
            //   son intégration dans le logiciel. » C'est cette liste, et le
            //   bouton de prise en compte, que le CNDA veut voir.
            if !returns.isEmpty {
                Text("Retours reçus")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.ink)
                    .transmissionListHeader()

                ForEach(returns) { item in
                    ReturnFileCard(
                        item: item,
                        batchNumber: batches.first { $0.id == item.batchID }?.number
                    ) {
                        Task { await acknowledge(item) }
                    }
                    .transmissionListRow(vertical: 6)
                }
            }
        }
        .transmissionListStyle()
        .refreshable { await reload() }
        .task { await reload() }
        .sheet(item: $inspected) { file in
            B2FileInspector(file: file)
        }
        .sheet(item: $technicalFile) { file in
            TechnicalTestSheet(file: file)
        }
        .sheet(item: $preflight) { rapport in
            PreflightSheet(rapport: rapport)
        }
        .sheet(isPresented: $showsTestPlan) {
            TestPlanSheet()
        }
        .sheet(isPresented: $showsSecuredData) {
            SecuredDataSheet()
        }
        .sheet(isPresented: $showsCaseLibrary) {
            CaseLibrarySheet()
        }
        .sheet(isPresented: $showsCndaBilling) {
            CndaBillingView()
        }
        .alert("Reprendre le lot", isPresented: Binding(
            get: { repackageTarget != nil },
            set: { if !$0 { repackageTarget = nil } }
        )) {
            TextField("Motif de la reprise", text: $repackageReason)
            Button("Reprendre") { Task { await repackage() } }
            Button("Annuler", role: .cancel) { repackageTarget = nil }
        } message: {
            // Le Frontal refuse un rang de lot déjà reçu pendant ses 160 jours
            // de rétention : la reprise en fabrique un neuf, avec les mêmes
            // factures.
            Text("Le lot \(repackageTarget?.number ?? "") sera clos et ses factures reprises dans un lot neuf. Le fichier déjà transmis n’est pas modifié.")
        }
        .sheet(isPresented: $showsReturnImport) {
            ReturnImportSheet { await reload() }
        }
    }

    // MARK: - Actions

    private func runPreflight(_ batch: TransmissionBatchDTO) async {
        state = .loading
        do {
            preflight = PreflightReport(
                batchNumber: batch.number,
                issues: try await store.billing.preflight(batchID: batch.id)
            )
            state = .idle
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func repackage() async {
        guard let batch = repackageTarget else { return }
        repackageTarget = nil
        state = .loading
        do {
            let neuf = try await store.billing.repackage(
                batchID: batch.id,
                reason: repackageReason.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            await reload()
            state = .success("Lot \(batch.number) repris dans le lot \(neuf.number).")
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func produceTechnicalFile(_ batch: TransmissionBatchDTO) async {
        state = .loading
        do {
            technicalFile = try await store.billing.technicalTestFile(batchID: batch.id)
            state = .idle
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func acknowledge(_ item: ReturnFileDTO) async {
        do {
            try await store.billing.acknowledgeReturnFile(id: item.id)
            returns = (try? await store.billing.returnFiles()) ?? returns
            state = .success("Retour \(item.outcomeLabel) pris en compte.")
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func reload() async {
        state = .loading
        do {
            batches = try await store.billing.batches()
            gaps = (try? await store.billing.layoutGaps()) ?? []
            returns = (try? await store.billing.returnFiles()) ?? []
            awaiting = (try? await store.billing.batchesAwaitingReturn()) ?? []
            var loaded: [UUID: TransmissionFileDTO] = [:]
            for batch in batches {
                if let file = try? await store.billing.file(batchID: batch.id) {
                    loaded[batch.id] = file
                }
            }
            files = loaded
            state = .idle
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func buildFile(_ batch: TransmissionBatchDTO) async {
        state = .loading
        do {
            let file = try await store.billing.buildFile(batchID: batch.id)
            files[batch.id] = file
            guard file.hasValidRecordWidth else {
                // Un enregistrement d'une autre largeur fait rejeter le fichier
                // en bloc, sans message exploitable. Le dire ici évite un
                // aller-retour de deux jours avec le CNDA.
                state = .failure("Le fichier produit contient un enregistrement dont la largeur n’est pas 128 caractères.")
                return
            }
            state = .success("Fichier \(file.filename) produit — \(file.recordCount) enregistrements.")
        } catch {
            state = .failure(message(for: error))
        }
    }

    /// Remet le lot au transport, et JOURNALISE la tentative.
    ///
    /// Le transport est `manuel` : le fichier quitte l'application par un
    /// export et part d'un poste raccordé au Réseau SESAM-Vitale. Ce n'est pas
    /// un bouchon — c'est ainsi que les flux partent aujourd'hui, et le journal
    /// enregistre l'export comme une transmission, avec son empreinte.
    ///
    /// Le contrôle passe d'abord ici, pour ne pas laisser croire à un envoi qui
    /// sera rejeté ; le serveur le rejoue de son côté, et c'est lui qui fait
    /// autorité.
    private func send(_ batch: TransmissionBatchDTO) async {
        state = .loading
        do {
            let anomalies = try await store.billing.preflight(batchID: batch.id)
            if anomalies.contains(where: \.isBlocking) {
                preflight = PreflightReport(batchNumber: batch.number, issues: anomalies)
                state = .failure("Le lot \(batch.number) ne passe pas le contrôle avant envoi.")
                return
            }

            try await store.billing.recordTransmission(
                batchID: batch.id, transport: "manuel", accepted: true,
                remoteMessageID: "export-manuel", errorCode: "", errorMessage: ""
            )
            await reload()
            state = .success("Lot \(batch.number) transmis et journalisé.")
        } catch {
            state = .failure(message(for: error))
        }
    }

    private func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Une erreur inattendue est survenue."
    }
}

// MARK: - Composants

private struct BatchCard: View {
    let batch: TransmissionBatchDTO
    let file: TransmissionFileDTO?
    let onBuild: () -> Void
    let onInspect: () -> Void
    let onSend: () -> Void
    let onReturn: () -> Void
    let onTechnicalTest: () -> Void
    let onPreflight: () -> Void
    let onRepackage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(batch.number).font(.headline)
                    if let prepared = batch.preparedAt {
                        Text("Préparé le \(prepared.prototypeDay)")
                            .font(.caption)
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                }
                Spacer()
                GuideStatusPill(text: batch.statusLabel)
            }

            if let file {
                VStack(alignment: .leading, spacing: 4) {
                    Label(file.filename, systemImage: "doc.text")
                    Text("\(file.recordCount) enregistrements · \(euros(file.totalCents))")
                    // L'empreinte est ce qui prouve que le fichier régénéré est
                    // celui qui a été transmis.
                    // Colonne « ID Fichier B2 — T0 (50-55) » du plan de tests.
                    // Le CNDA la fait recopier à chaque envoi ; l'afficher ici
                    // évite d'ouvrir le fichier et de compter les caractères.
                    Text("ID fichier B2 (T0 50-55) : \(file.b2FileIdentifier)")
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                    Text("SHA-256 \(file.sha256.prefix(16))…")
                        .font(.system(.caption2, design: .monospaced))
                    if file.isTest {
                        Label("Mode test", systemImage: "testtube.2")
                            .foregroundStyle(TSFTheme.forestDark)
                    }
                }
                .font(.caption)
                .foregroundStyle(TSFTheme.secondaryInk)
            } else {
                Text("Aucun fichier B2 produit.")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }

            Divider()

            HStack(spacing: 10) {
                if file == nil {
                    Button("Produire le fichier", action: onBuild)
                        .buttonStyle(.borderedProminent)
                        .tint(TSFTheme.forest)
                } else {
                    Button("Inspecter", action: onInspect).buttonStyle(.bordered)
                    // Le même contrôle que le serveur Frontal fait en premier,
                    // et dont le rejet ne revient qu'en message de service.
                    Button("Contrôler", action: onPreflight).buttonStyle(.bordered)
                    // Test technique du cahier : le même fichier, émetteur
                    // falsifié, pour provoquer le message de service 2111.
                    if file?.isTest == true {
                        Button("Test technique", action: onTechnicalTest)
                            .buttonStyle(.bordered)
                    }
                    if batch.canBeSent {
                        Button("Marquer envoyé", action: onSend)
                            .buttonStyle(.borderedProminent)
                            .tint(TSFTheme.forest)
                    } else {
                        Button("Importer un retour", action: onReturn).buttonStyle(.bordered)
                        // Un lot rejeté ne se renvoie pas à l'identique : le
                        // Frontal refuse un rang déjà reçu pendant 160 jours.
                        Button("Reprendre", action: onRepackage).buttonStyle(.bordered)
                    }
                }
            }
            .font(.caption.bold())
        }
        .tsfCard(padding: 16)
    }

    private func euros(_ cents: Int) -> String {
        String(format: "%.2f €", Double(cents) / 100).replacingOccurrences(of: ".", with: ",")
    }
}

/// Inspection du fichier B2, enregistrement par enregistrement.
///
/// Le CNDA demande, pour chaque cas de test, de fournir le flux et d'expliquer
/// les contrôles mis en place. Pouvoir lire le fichier dans l'application, avec
/// son type et sa largeur, sert exactement à cela.
private struct B2FileInspector: View {
    @Environment(\.dismiss) private var dismiss
    let file: TransmissionFileDTO

    private var records: [(index: Int, type: String, content: String)] {
        file.content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .map { (index: $0.offset + 1,
                    type: String($0.element.prefix(3)).trimmingCharacters(in: .whitespaces),
                    content: String($0.element)) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Fichier", value: file.filename)
                    LabeledContent("Enregistrements", value: "\(file.recordCount)")
                    LabeledContent("Empreinte") {
                        Text(file.sha256)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    LabeledContent("Largeur des enregistrements",
                                   value: file.hasValidRecordWidth ? "128 caractères — conforme" : "NON CONFORME")
                        .foregroundStyle(file.hasValidRecordWidth ? TSFTheme.forestDark : TSFTheme.danger)
                }

                Section("Enregistrements") {
                    ForEach(records, id: \.index) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("#\(record.index)").font(.caption.bold())
                                GuideStatusPill(text: "Type \(record.type)")
                                Spacer()
                                Text("\(record.content.count) car.")
                                    .font(.caption2)
                                    .foregroundStyle(record.content.count == 128 ? TSFTheme.secondaryInk : TSFTheme.danger)
                            }
                            // Police à chasse fixe : les positions de la norme
                            // ne se lisent pas autrement.
                            Text(record.content)
                                .font(.system(size: 9, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("Fichier B2")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    ShareLink(item: file.content,
                              preview: SharePreview(file.filename)) {
                        Label("Exporter", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}


// MARK: - Pièces du dossier de conformité

/// Enregistrer un fichier retour relevé dans la boîte aux lettres.
///
/// L'écran demandait auparavant un NUMÉRO de retour, sans le fichier. Le CNDA
/// attend l'inverse : « fournir la copie écran montrant la récupération de ce
/// message et son intégration dans le logiciel ». Un numéro saisi à la main ne
/// prouve rien, et ne se rattache à rien.
///
/// Le contenu collé ici part vers `import_return_file()`, qui le conserve brut,
/// le classe quand il le peut, et le rattache au lot par l'identification de
/// fichier du type 000 — le seul lien que le format garantisse.
private struct ReturnImportSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let onImport: () async -> Void

    @State private var filename = ""
    @State private var content = ""
    @State private var state: AsyncActionState = .idle

    private var peutImporter: Bool {
        !filename.trimmed.isEmpty && !content.trimmed.isEmpty && !state.isLoading
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Collez le fichier relevé dans la boîte aux lettres. Il est conservé tel quel — c’est lui la pièce du dossier, pas son numéro.")
                        .font(.callout)
                    if case let .failure(message) = state {
                        FeedbackBanner(message: message, kind: .error)
                    } else if case let .success(message) = state {
                        FeedbackBanner(message: message, kind: .success)
                    }
                }

                Section("Nom du fichier") {
                    TextField("NOEMIE-531.txt", text: $filename)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    // Le nom porte souvent la référence — 2111, 531, 900 — dont
                    // le classement se sert. Sans elle, le retour reste « à
                    // classer » plutôt que d'être rangé au jugé.
                    Text("La référence lue dans le nom sert au classement. Sans elle, le retour reste à classer.")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }

                Section("Contenu reçu") {
                    TextEditor(text: $content)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(minHeight: 180)
                }
            }
            .navigationTitle("Importer un retour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Importer") { Task { await importer() } }
                        .disabled(!peutImporter)
                }
            }
        }
    }

    private func importer() async {
        state = .loading
        do {
            // La nature n'est pas affirmée : le classeur du serveur la propose
            // depuis le nom et l'en-tête, et rend « inconnu » quand il ne sait
            // pas. Deviner ici serait pire.
            let retour = try await store.billing.importReturnFile(
                filename: filename.trimmed, content: content,
                kind: nil, reference: ""
            )
            await onImport()
            state = .success("Retour enregistré : \(retour.outcomeLabel).")
            dismiss()
        } catch {
            state = .failure((error as? LocalizedError)?.errorDescription
                             ?? "Une erreur inattendue est survenue.")
        }
    }
}

/// Un fichier retour relevé dans la boîte aux lettres de l'émetteur.
///
/// Le cahier de test demande de montrer « la récupération de ce message ET son
/// intégration dans le logiciel ». La carte porte donc les deux : le contenu
/// reçu, et le bouton qui horodate sa prise en compte.
private struct ReturnFileCard: View {
    let item: ReturnFileDTO
    /// Le lot auquel le serveur a rattaché ce retour — par l'In-Reply-To, qui
    /// cite le sujet du message aller.
    let batchNumber: String?
    let onAcknowledge: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.filename).font(.headline)
                    Text(item.outcomeLabel)
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer()
                GuideStatusPill(text: item.isAcknowledged ? "Pris en compte" : "À traiter")
            }

            if let batchNumber {
                Label("Rattaché au lot \(batchNumber)", systemImage: "link")
                    .font(.caption.bold())
                    .foregroundStyle(TSFTheme.forestDark)
            }

            // Le diagnostic du Frontal, décodé tel qu'il se décrit.
            let diagnostic = item.serviceDiagnostic
            if let code = diagnostic["CODE_REJET"] {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Rejet \(code) — \(diagnostic["LIB_REJET"] ?? "motif non précisé")")
                        .font(.caption.bold())
                        .foregroundStyle(TSFTheme.ink)
                    if let champ = diagnostic["DESC_CHAMP"] {
                        Text("Zone \(champ) (type \(diagnostic["TYPE_ENR"] ?? "?"), offset \(diagnostic["OFFSET"] ?? "?")) : « \(diagnostic["VAL_CHAMP"] ?? "") »")
                            .font(.caption2.monospaced())
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                    if let date = diagnostic["DATE_REJET"] {
                        Text("Rejeté par le Frontal le \(date) à \(diagnostic["HEURE_REJET"] ?? "?")")
                            .font(.caption2)
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                }
            }

            // Le fichier reçu, tel quel : c'est lui la pièce du dossier.
            Text(item.content.prefix(240))
                .font(.system(size: 9, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(4)
                .foregroundStyle(TSFTheme.secondaryInk)

            Divider()

            // Un retour non analysé n'est pas un retour perdu : son brut est là,
            // rattaché à son lot. Le dire évite qu'on se demande, dans six mois,
            // pourquoi les montants ne sont pas décomposés.
            if !item.parsed && item.serviceDiagnostic.isEmpty {
                Label(
                    item.parseErrorMessage.isEmpty
                        ? "Contenu conservé, non analysé."
                        : item.parseErrorMessage,
                    systemImage: "doc.text.magnifyingglass"
                )
                .font(.caption2)
                .foregroundStyle(TSFTheme.secondaryInk)
            }

            HStack(spacing: 10) {
                if item.isAcknowledged {
                    Label("Intégré au logiciel", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(TSFTheme.forestDark)
                } else {
                    Button("Prendre en compte", action: onAcknowledge)
                        .buttonStyle(.borderedProminent)
                        .tint(TSFTheme.forest)
                }
                Spacer()
                ShareLink(item: item.content, preview: SharePreview(item.filename)) {
                    Label("Exporter", systemImage: "square.and.arrow.up")
                }
            }
            .font(.caption.bold())
        }
        .tsfCard(padding: 16)
    }
}

/// Le fichier du test technique, prêt à transmettre.
private struct TechnicalTestSheet: View {
    @Environment(\.dismiss) private var dismiss
    let file: TechnicalTestFileDTO

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // La consigne, rappelée là où elle s'exécute : c'est elle
                    // qu'il faudra expliquer au CNDA.
                    Text("Le numéro d’émetteur du type 0 (positions 6 à 19) a été remplacé par quatorze X, comme l’exige le test technique. Tout le reste du fichier est celui du lot.")
                        .font(.callout)
                    LabeledContent("Numéro remplacé", value: file.alteredFrom)
                    LabeledContent("Remplacé par", value: String(repeating: "X", count: 14))
                    LabeledContent("Enregistrements", value: "\(file.recordCount)")
                }

                Section("Fichier") {
                    Text(file.content)
                        .font(.system(size: 9, design: .monospaced))
                        .textSelection(.enabled)
                }

                Section {
                    Text("Ce fichier n’est pas conservé : le lot garde le sien, dont l’empreinte est celle qui a été transmise.")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
            }
            .navigationTitle("Test technique")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    ShareLink(item: file.content, preview: SharePreview(file.filename)) {
                        Label("Exporter", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}

/// Le résultat du contrôle avant envoi.
struct PreflightReport: Identifiable {
    let batchNumber: String
    let issues: [PreflightIssue]
    var id: String { batchNumber }

    var bloquantes: [PreflightIssue] { issues.filter(\.isBlocking) }
    var avertissements: [PreflightIssue] { issues.filter { !$0.isBlocking } }
}

private struct PreflightSheet: View {
    @Environment(\.dismiss) private var dismiss
    let rapport: PreflightReport

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if rapport.bloquantes.isEmpty {
                        Label("Le fichier passe le contrôle.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(TSFTheme.forestDark)
                    } else {
                        Label(
                            "\(rapport.bloquantes.count) anomalie\(rapport.bloquantes.count > 1 ? "s" : "") bloquante\(rapport.bloquantes.count > 1 ? "s" : "").",
                            systemImage: "xmark.octagon.fill"
                        )
                        .foregroundStyle(TSFTheme.danger)
                    }
                    // Ce que ce contrôle évite : deux jours d'attente pour
                    // apprendre, par message de service, qu'une zone était fausse.
                    Text("Ce sont les contrôles que le serveur Frontal fait en premier. Les rejouer ici évite un rejet qui ne reviendrait qu’en message de service.")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }

                if !rapport.bloquantes.isEmpty {
                    Section("Bloquant") {
                        ForEach(rapport.bloquantes) { PreflightRow(issue: $0) }
                    }
                }
                if !rapport.avertissements.isEmpty {
                    Section("À savoir") {
                        ForEach(rapport.avertissements) { PreflightRow(issue: $0) }
                    }
                }
            }
            .navigationTitle("Lot \(rapport.batchNumber)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
        }
    }
}

private struct PreflightRow: View {
    let issue: PreflightIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(issue.message).font(.callout)
            Text(issue.code)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(TSFTheme.secondaryInk)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

/// Le plan de tests personnalisé, aux colonnes du classeur du CNDA.
struct TestPlanExport: Identifiable {
    let rows: [CndaTestPlanRowDTO]
    var id: Int { rows.count }

    /// Séparateur point-virgule : c'est celui qu'attend un tableur configuré en
    /// français, où la virgule est le séparateur décimal.
    ///
    /// Les colonnes suivent l'onglet « NOUVELLE CONVENTION TAXIS » du classeur,
    /// en-tête compris : ce qui se colle doit se coller sans réordonner.
    var csv: String {
        let header = "N° CAS;Notes;N° Facturation;N° Facture;N° Lot;"
            + "ID Fichier B2 T0 (50-55);Date Envoi du Flux;Pièces à fournir;"
            + "Test retenu pour l'examen;Statut"
        let body = rows.map { row in
            [row.caseCode, row.noteCode, row.psNumber ?? "", row.invoiceNumber ?? "",
             row.batchNumber ?? "", row.b2FileID ?? "", Self.day(row.sentAt),
             row.requiredEvidence, row.selectedForExam ? "OUI" : "NON", row.statusLabel]
                .map { $0.replacingOccurrences(of: ";", with: ",") }
                .joined(separator: ";")
        }
        return ([header] + body).joined(separator: "\n")
    }

    /// Ce qui reste à jouer, mis en avant : c'est la seule question qui compte
    /// avant un dépôt.
    var aJouer: Int { rows.filter { $0.status == "a_jouer" }.count }

    private static func day(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy"
        formatter.locale = Locale(identifier: "fr_FR")
        return formatter.string(from: date)
    }
}

private struct TestPlanSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var rows: [CndaTestPlanRowDTO] = []
    @State private var state: AsyncActionState = .idle

    private var export: TestPlanExport { TestPlanExport(rows: rows) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("À recopier dans l’onglet « NOUVELLE CONVENTION TAXIS » du plan de tests, à chaque dépôt de dossier.")
                        .font(.callout)
                    if export.aJouer > 0 {
                        Label(
                            "\(export.aJouer) cas sur \(export.rows.count) restent à jouer.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption.bold())
                        .foregroundStyle(TSFTheme.danger)
                    }
                }

                if case let .failure(message) = state {
                    FeedbackBanner(message: message, kind: .error)
                }

                if rows.isEmpty {
                    if state.isLoading {
                        HStack { Spacer(); ProgressView("Chargement du plan…"); Spacer() }
                    } else {
                        ContentUnavailableView(
                            "Plan indisponible",
                            systemImage: "tablecells",
                            description: Text("Le plan de tests se lit sur le serveur.")
                        )
                    }
                } else {
                    ForEach(rows) { row in
                      NavigationLink {
                        CaseLinkView(caseCode: row.caseCode, onChange: { Task { await load() } })
                      } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("Cas \(row.caseCode)").font(.headline)
                                if row.selectedForExam {
                                    GuideStatusPill(text: "Examen")
                                }
                                if row.needsPaper {
                                    GuideStatusPill(text: "Papier")
                                }
                                Spacer()
                                Text(row.statusLabel)
                                    .font(.caption.bold())
                                    .foregroundStyle(row.status == "paye"
                                                     ? TSFTheme.forestDark
                                                     : TSFTheme.secondaryInk)
                            }
                            if let facture = row.invoiceNumber {
                                Text("\(facture) · lot \(row.batchNumber ?? "—") · ID fichier \(row.b2FileID ?? "—")")
                                    .font(.system(.caption, design: .monospaced))
                            }
                        }
                        .padding(.vertical, 2)
                      }
                    }
                }
            }
            .navigationTitle("Plan de tests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    ShareLink(item: export.csv,
                              preview: SharePreview("plan-de-tests.csv")) {
                        Label("Exporter", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        state = .loading
        do {
            rows = try await store.billing.cndaTestPlan()
            state = .idle
        } catch {
            state = .failure(error.localizedDescription)
        }
    }
}

/// Rattacher une facture au cas qu'elle joue.
///
/// « Pour faciliter le traitement de votre dossier il serait souhaitable de
///   transmettre les factures, une par une (i.e. une facture, un lot, un
///   fichier). » Sans ce lien, le classeur se remplit de mémoire, trois
///   semaines après coup.
private struct CaseLinkView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let caseCode: String
    let onChange: () -> Void

    @State private var invoices: [InvoiceSummaryDTO] = []
    @State private var state: AsyncActionState = .idle

    var body: some View {
        List {
            Section {
                Text("Choisissez la facture qui joue le cas \(caseCode). Rejouer le cas remplacera ce rattachement : le classeur ne porte qu’un numéro de facture par ligne.")
                    .font(.callout)
                if case let .failure(message) = state {
                    FeedbackBanner(message: message, kind: .error)
                } else if case let .success(message) = state {
                    FeedbackBanner(message: message, kind: .success)
                }
            }

            Section("Factures de transport") {
                if invoices.isEmpty && state.isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                ForEach(invoices) { invoice in
                    Button {
                        Task { await link(invoice) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invoice.number).font(.headline)
                            Text(invoice.title)
                                .font(.caption)
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                    }
                }
            }

            Section {
                Button("Détacher ce cas", role: .destructive) { Task { await unlink() } }
            }
        }
        .navigationTitle("Cas \(caseCode)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            state = .loading
            do {
                invoices = try await store.billing.transportInvoices()
                state = .idle
            } catch {
                state = .failure(error.localizedDescription)
            }
        }
    }

    private func link(_ invoice: InvoiceSummaryDTO) async {
        do {
            try await store.billing.linkTestCase(caseCode: caseCode, invoiceID: invoice.id)
            onChange()
            dismiss()
        } catch {
            state = .failure(error.localizedDescription)
        }
    }

    private func unlink() async {
        do {
            try await store.billing.unlinkTestCase(caseCode: caseCode)
            onChange()
            dismiss()
        } catch {
            state = .failure(error.localizedDescription)
        }
    }
}

/// La bibliothèque des cas de pré-examen.
///
/// Elle fait gagner la RECOPIE des faits — quinze champs par trajet,
/// trente-quatre trajets — et rien du travail que le CNDA vient observer :
/// l'attestation, les signatures, le contrôle de complétude, la validation, la
/// mise en lot et le fichier restent à faire, exactement comme après une saisie
/// partie de zéro.
///
/// En mode examen, la bibliothèque se voit mais ne s'injecte plus. Le cahier
/// l'exige : « les factures doivent être saisies, et non préparées à l'avance,
/// au plus proche des conditions réelles des utilisateurs finaux ».
private struct CaseLibrarySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var cases: [CndaCaseDTO] = []
    @State private var state: AsyncActionState = .idle
    /// Le cas dont le préremplissage vient d'être demandé : son résultat —
    /// brouillon créé, ou saisie refusée — s'affiche sous SA carte. En haut de
    /// la liste, le refus d'un cas non passant resterait hors de l'écran.
    @State private var acted: String?

    private var modeExamen: Bool { !cases.isEmpty && cases.allSatisfy { !$0.available } }
    /// Le plan de tests publié nomme ses cas non passants « NP 01 » à « NP 03 ».
    private var passing: [CndaCaseDTO] { cases.filter { !$0.caseCode.hasPrefix("NP ") } }
    private var nonPassing: [CndaCaseDTO] { cases.filter { $0.caseCode.hasPrefix("NP ") } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if modeExamen {
                        FeedbackBanner(
                            message: "Mode examen de conformité : le préremplissage est refusé. Les factures doivent être saisies dans l’interface, en conditions réelles.",
                            kind: .error
                        )
                    } else {
                        Text("Préremplir crée un BROUILLON. L’attestation, les signatures, la validation, le lot et le fichier restent à faire — le calcul et les contrôles sont les mêmes qu’une saisie partie de zéro.")
                            .font(.callout)
                    }
                    if acted == nil, case let .failure(message) = state {
                        FeedbackBanner(message: message, kind: .error)
                    }
                }

                Section("Cas passants du cahier") {
                    if cases.isEmpty && state.isLoading {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                    ForEach(passing) { cas in caseRow(cas) }
                }

                if !nonPassing.isEmpty {
                    Section {
                        ForEach(nonPassing) { cas in caseRow(cas) }
                    } header: {
                        Text("Cas non passants du cahier")
                    } footer: {
                        Text("Aucun flux n’est attendu : le logiciel doit refuser ces saisies, et dire pourquoi.")
                    }
                }
            }
            .navigationTitle("Cas de test CNDA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
            .task { await load() }
        }
    }

    private func caseRow(_ cas: CndaCaseDTO) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Cas \(cas.caseCode)").font(.headline)
                Spacer()
                GuideStatusPill(
                    text: cas.tripCount > 1 ? "\(cas.tripCount) trajets" : "1 trajet"
                )
            }
            Text(cas.label)
                .font(.callout)
                .foregroundStyle(TSFTheme.ink)
            Text("\(cas.beneficiary) · \(cas.vehicle) · \(cas.tiersPayantLabel)")
                .font(.caption)
                .foregroundStyle(TSFTheme.secondaryInk)
            // Ce que la lecture du cahier laisse ouvert est
            // affiché plutôt que tu dans un commentaire.
            if !cas.note.isEmpty {
                Label(cas.note, systemImage: "questionmark.circle")
                    .font(.caption2)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            if cas.available {
                Button("Préremplir la saisie") {
                    Task { await prepare(cas) }
                }
                .buttonStyle(.bordered)
                .font(.caption.bold())
            }
            if acted == cas.caseCode {
                switch state {
                case .loading:
                    ProgressView()
                case let .failure(message):
                    FeedbackBanner(message: message, kind: .error)
                case let .success(message):
                    FeedbackBanner(message: message, kind: .success)
                case .idle:
                    EmptyView()
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func load() async {
        acted = nil
        state = .loading
        do {
            cases = try await store.billing.cndaCaseCatalog()
            state = .idle
        } catch {
            state = .failure(error.localizedDescription)
        }
    }

    private func prepare(_ cas: CndaCaseDTO) async {
        acted = cas.caseCode
        state = .loading
        do {
            try await store.billing.prepareCase(
                caseCode: cas.caseCode,
                title: "Cas CNDA \(cas.caseCode) — \(cas.label)"
            )
            state = .success("Brouillon du cas \(cas.caseCode) créé. Complétez l’attestation et les signatures dans la rubrique Factures.")
        } catch {
            state = .failure(error.localizedDescription)
        }
    }
}

/// Sécurisation des données de facturation — § 2.7 du cahier de test.
///
/// L'écran ne propose AUCUNE modification, et c'est le propos : le § 9.1 du
/// cahier des charges interdit que ces données soient forçables lors de la
/// facturation. Ce que la copie d'écran doit montrer, c'est la valeur, sa
/// source, sa date d'effet, son historique, et l'absence de tout bouton.
private struct SecuredDataSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var plan: [SecuredDataDTO] = []
    @State private var history: [TariffHistoryDTO] = []
    @State private var state: AsyncActionState = .idle

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Ces données ne se saisissent pas et ne se modifient pas depuis la facturation. Une valeur dont la date d’effet est atteinte est définitive : elle a pu tarifer une facture transmise.")
                        .font(.callout)
                    Text("Historique conservé : 27 mois. Toute valeur en vigueur depuis le \(Self.historyStart.prototypeDay) figure ci-dessous, avec sa période d’application.")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                    Label("Valeur historisée : le serveur refuse d’en changer le montant, la portée ou la date d’effet, et de la supprimer — à tous les comptes, éditeur compris. Une nouvelle valeur s’ajoute, datée ; l’ancienne reste.",
                          systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }

                if case let .failure(message) = state {
                    FeedbackBanner(message: message, kind: .error)
                } else if state.isLoading && plan.isEmpty {
                    HStack { Spacer(); ProgressView("Chargement du référentiel…"); Spacer() }
                }

                ForEach(families, id: \.self) { family in
                    Section(family) {
                        ForEach(plan.filter { $0.family == family }) { entry in
                            SecuredDataRow(entry: entry, values: values(for: entry))
                        }
                    }
                }
            }
            .navigationTitle("Sécurisation des données")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
            .task { await load() }
        }
    }

    /// Le début de la fenêtre que rend `tariff_referential_history` : aujourd'hui
    /// moins 27 mois, comme son paramètre par défaut.
    static var historyStart: Date {
        Calendar(identifier: .gregorian).date(byAdding: .month, value: -27, to: .now) ?? .now
    }

    private var families: [String] {
        var seen: [String] = []
        for entry in plan where !seen.contains(entry.family) { seen.append(entry.family) }
        return seen
    }

    private func values(for entry: SecuredDataDTO) -> [TariffHistoryDTO] {
        history.filter { $0.parameterKey == entry.parameterKey }
    }

    private func load() async {
        state = .loading
        do {
            plan = try await store.billing.securedBillingData()
            history = try await store.billing.tariffHistory()
            state = .idle
        } catch {
            state = .failure(error.localizedDescription)
        }
    }
}

/// Interne, et non privée : ses règles d'affichage se testent.
struct SecuredDataRow: View {
    let entry: SecuredDataDTO
    let values: [TariffHistoryDTO]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.label).font(.subheadline.bold())
            // Le TYPE de forfait est le code d'acte que le flux B2 écrit (4A,
            // « code acte ») : il se lit dans la clé du paramètre, et le § 2.7
            // le demande à côté du tarif.
            if let type = Self.forfaitType(entry.parameterKey) {
                Text("Type de forfait : \(type) — code d’acte du flux B2")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.ink)
            }

            if values.isEmpty {
                Text("Aucune valeur au référentiel.")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.danger)
            }

            ForEach(values) { value in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(scopeLabel(value))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(TSFTheme.secondaryInk)
                        .frame(width: 60, alignment: .leading)
                    Text(display(value))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(value.isCurrent ? TSFTheme.ink : TSFTheme.secondaryInk)
                    Spacer()
                    if value.isCurrent {
                        GuideStatusPill(text: "En vigueur")
                    }
                    // La colonne que le § 2.7 réclame : l'historisé ne se
                    // modifie pas, et l'écran le dit.
                    Image(systemName: value.isEditable ? "pencil" : "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(value.isEditable ? TSFTheme.secondaryInk : TSFTheme.forestDark)
                }
                Text("Effet au \(value.effectiveFrom.prototypeDay) · \(value.source)")
                    .font(.caption2)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
        }
        .padding(.vertical, 4)
    }

    /// Abattements et majorations sont des taux : le référentiel les porte en
    /// fraction (0,23), le cahier les nomme en pourcentage (« % d'abattement »).
    /// Les autres nombres — kilomètres, coefficients — s'affichent tels quels,
    /// avec la virgule française.
    static func numeric(_ value: Double, key: String) -> String {
        let isRate = key.hasPrefix("abattement_") || key.hasPrefix("majoration_")
        let shown = isRate ? (value * 100 * 1000).rounded() / 1000 : value
        let text = String(format: "%g", shown).replacingOccurrences(of: ".", with: ",")
        return isRate ? "\(text) %" : text
    }

    static func forfaitType(_ parameterKey: String) -> String? {
        switch parameterKey {
        case "forfait_fx1": "FX1"
        case "forfait_fx2": "FX2"
        default: nil
        }
    }

    private func scopeLabel(_ value: TariffHistoryDTO) -> String {
        value.scopeValue.isEmpty ? "National" : value.scopeValue
    }

    private func display(_ value: TariffHistoryDTO) -> String {
        if let cents = value.valueCents {
            return String(format: "%.2f €", Double(cents) / 100)
                .replacingOccurrences(of: ".", with: ",")
        }
        if let numeric = value.valueNumeric {
            return Self.numeric(numeric, key: value.parameterKey)
        }
        return "—"
    }
}


// Les mêmes réglages de liste que les modules du prototype, redéclarés ici :
// ceux de `PrototypeModuleViews` sont `fileprivate`, et les rendre internes
// aurait modifié un fichier de la tranche frontend validée.
private extension View {
    func transmissionListRow(vertical: CGFloat = 4) -> some View {
        listRowInsets(EdgeInsets(top: vertical, leading: 20, bottom: vertical, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func transmissionListHeader() -> some View {
        listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 8, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    func transmissionListStyle() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(PageBackground())
    }
}
