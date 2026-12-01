import SwiftUI

struct AuthenticatedShellView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var prototype = PrototypeWorkflowStore()
    @State private var drawerDrag: CGFloat = 0
    @State private var showsContextHelp = false

    var body: some View {
        @Bindable var prototype = prototype
        GeometryReader { geometry in
            let drawerWidth = min(330, geometry.size.width * 0.86)

            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    AuthenticatedTopBar(
                        title: store.selectedDestination.title,
                        onMenu: store.toggleMenu,
                        onHelp: { showsContextHelp = true }
                    )

                    Group {
                        if let subsection = store.selectedSubsection {
                            AkosSubsectionModuleView(subsection: subsection)
                        } else if let section = store.selectedSection {
                            moduleView(for: section)
                        } else {
                            DashboardView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(TSFTheme.cream.opacity(0.48))
                .accessibilityHidden(store.isMenuOpen)

                if store.isMenuOpen {
                    Color.black.opacity(0.34)
                        .ignoresSafeArea()
                        .onTapGesture { closeMenu() }
                        .transition(.opacity)
                        .accessibilityLabel("Fermer le menu")
                        .accessibilityAddTraits(.isButton)

                    SideDrawerView(onClose: closeMenu)
                        .frame(width: drawerWidth)
                        .offset(x: min(0, drawerDrag))
                        .transition(.move(edge: .leading))
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { value in drawerDrag = min(0, value.translation.width) }
                                .onEnded { value in
                                    if value.translation.width < -70 { closeMenu() }
                                    drawerDrag = 0
                                }
                        )
                        .accessibilitySortPriority(10)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: store.isMenuOpen)
        }
        .environment(prototype)
        // Le store reçoit un PROTOCOLE, jamais le client Supabase : c'est ce
        // qui satisfait « brancher les rubriques sans accès direct à Supabase
        // depuis les vues ». La tâche est indexée sur la société : changer de
        // compte recharge, et rien ne fuit d'une session à l'autre.
        .task(id: store.currentAccount?.companyID) {
            guard let companyID = store.currentAccount?.companyID else { return }
            prototype.connect(patients: store.patients, companyID: companyID)
            // La facture 606b se matérialise sur le serveur avant d'être
            // remplie : sans ces deux dépôts, l'aperçu n'aurait aucun
            // instantané à rendre et afficherait le fond vierge.
            prototype.connect(drafts: store.drafts, documents: store.documents,
                              signatures: store.signatures)
            await prototype.loadPatients()
        }
        .fullScreenCover(item: $prototype.activeFlow) { entry in
            PrototypeWorkflowCoordinatorView(entry: entry)
                .environment(prototype)
        }
        .navigationBarBackButtonHidden()
        .toolbar(.hidden, for: .navigationBar)
        .alert("Aide — \(store.selectedDestination.title)", isPresented: $showsContextHelp) {
            Button("Compris", role: .cancel) {}
        } message: {
            Text("Cette aide contextuelle est simulée. Le guide définitif sera relié par le backend d’assistance.")
        }
    }

    private func closeMenu() {
        store.isMenuOpen = false
        drawerDrag = 0
    }

    @ViewBuilder
    private func moduleView(for section: AppSection) -> some View {
        switch section {
        case .patients:
            PrototypePatientsModuleView()
        case .transports:
            PrototypeTransportsModuleView()
        case .agenda:
            PrototypeAgendaModuleView()
        case .prescriptions:
            PrototypePrescriptionsModuleView()
        case .invoices:
            PrototypeInvoicesModuleView()
        case .freeInvoices:
            AkosFreeInvoicesModuleView()
        case .transmissions:
            // Deuxième rubrique branchée sur le serveur : c'est elle qui rend
            // le pré-examen CNDA possible.
            TransmissionModuleView()
        case .noemieReturns:
            AkosNoemieModuleView()
        case .financialTracking:
            AkosFinancialModuleView()
        case .reports:
            AkosReportsModuleView()
        case .sharedTransports:
            AkosSharedTransportsModuleView()
        default:
            SupportingModuleView(section: section)
        }
    }
}

private struct AuthenticatedTopBar: View {
    let title: String
    let onMenu: () -> Void
    let onHelp: () -> Void

    var body: some View {
        HStack {
            Button(action: onMenu) {
                Image(systemName: "line.3.horizontal")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Ouvrir le menu")

            Spacer()

            Text(title)
                .font(.system(.headline, design: .rounded, weight: .bold))
                .foregroundStyle(TSFTheme.ink)
                .lineLimit(1)

            Spacer()

            Button(action: onHelp) {
                Image(systemName: "questionmark")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.forest)
                    .frame(width: 38, height: 38)
                    .background(.white, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 11).stroke(TSFTheme.line) }
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Aide contextuelle")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }
}

private struct DashboardView: View {
    @Environment(AppStore.self) private var store
    @Environment(PrototypeWorkflowStore.self) private var prototype

    private var cards: [(String, String, String, Color)] {
        return [
            ("Transports aujourd’hui", String(prototype.transportsToday), "car.side.fill", TSFTheme.forest),
            ("À venir", String(prototype.upcomingTransports), "clock.fill", TSFTheme.gold),
            ("À facturer", String(prototype.toInvoiceCount), "doc.text.fill", Color.blue),
            ("Factures rejetées", String(prototype.rejectedInvoiceCount), "exclamationmark.triangle.fill", TSFTheme.danger)
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if case let .success(message) = store.loginAction {
                    FeedbackBanner(message: message, kind: .success)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Bonjour \(store.currentAccount?.firstName ?? "")")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(TSFTheme.ink)
                    Text("Voici l’essentiel de votre journée.")
                        .foregroundStyle(TSFTheme.secondaryInk)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                    ForEach(cards, id: \.0) { card in
                        DashboardCard(title: card.0, value: card.1, icon: card.2, color: card.3)
                    }
                }

                DashboardBusinessSummary(
                    todayRevenue: prototype.todayRevenue,
                    weekRevenue: prototype.weekRevenue,
                    invoiced: prototype.invoicedThisPeriod
                )

                Label("Ces données sont fictives et servent uniquement à valider le parcours.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .task {
            guard case .success = store.loginAction else { return }
            try? await Task.sleep(for: .seconds(2))
            if case .success = store.loginAction { store.loginAction = .idle }
        }
    }
}

private struct DashboardBusinessSummary: View {
    let todayRevenue: Double
    let weekRevenue: Double
    let invoiced: Double

    var body: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Transports effectués", systemImage: "car.side.fill")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.forest)
                HStack(spacing: 12) {
                    DashboardMoneyMetric(title: "Total jour", value: todayRevenue)
                    DashboardMoneyMetric(title: "Total semaine", value: weekRevenue)
                }
            }
            .tsfCard(padding: 16)

            VStack(alignment: .leading, spacing: 12) {
                Label("Facturation de la période", systemImage: "doc.plaintext.fill")
                    .font(.headline)
                    .foregroundStyle(TSFTheme.forest)
                LabeledContent("Période analysée", value: "01/08/2026 – 28/08/2026")
                LabeledContent("Période précédente", value: "01/07/2026 – 28/07/2026")
                Divider()
                LabeledContent("Montant facturé", value: invoiced.formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR"))))
                    .fontWeight(.semibold)
            }
            .tsfCard(padding: 16)
        }
    }
}

private struct DashboardMoneyMetric: View {
    let title: String
    let value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(TSFTheme.secondaryInk)
            Text(value, format: .currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
                .font(.title2.bold())
                .foregroundStyle(.blue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(TSFTheme.mint.opacity(0.45), in: RoundedRectangle(cornerRadius: 15))
    }
}

private struct DashboardCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 42, height: 42)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(value)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(TSFTheme.ink)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TSFTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .leading)
        .tsfCard(padding: 17)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(value)")
    }
}

private struct SideDrawerView: View {
    @Environment(AppStore.self) private var store
    let onClose: () -> Void
    @State private var presentedPopup: DrawerPopup?
    @State private var expandedSections: Set<AppSection> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    store.showDashboard()
                } label: {
                    TSFLogoView(size: 52, showsWordmark: true, light: true)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Retourne au tableau de bord")

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .accessibilityLabel("Fermer le menu")
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider().overlay(Color.white.opacity(0.22))

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(AppSection.allCases) { section in
                        drawerRow(section)
                        if expandedSections.contains(section) {
                            ForEach(subsections(for: section)) { subsection in
                                Button {
                                    store.select(subsection)
                                } label: {
                                    HStack(spacing: 11) {
                                        Circle().fill(Color.white.opacity(0.46)).frame(width: 5, height: 5)
                                        Image(systemName: subsection.icon).frame(width: 20)
                                        Text(subsection.title)
                                            .font(.caption.weight(store.selectedSubsection == subsection ? .bold : .medium))
                                        Spacer()
                                        if store.selectedSubsection == subsection {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(TSFTheme.gold)
                                        }
                                    }
                                    .foregroundStyle(.white.opacity(0.92))
                                    .padding(.leading, 30)
                                    .padding(.trailing, 14)
                                    .frame(minHeight: 44)
                                    .background(store.selectedSubsection == subsection ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(store.selectedSubsection == subsection ? "Sélectionné" : "")
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .padding(12)
            }

            Divider().overlay(Color.white.opacity(0.22))

            HStack(spacing: 8) {
                ForEach(DrawerPopup.allCases) { popup in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            presentedPopup = presentedPopup == popup ? nil : popup
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: popup.icon)
                                .font(.headline)
                            Text(popup.title)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .background {
            TSFTheme.forestDark.ignoresSafeArea()
        }
        .shadow(color: .black.opacity(0.24), radius: 24, x: 8)
        .overlay(alignment: .bottom) {
            if let presentedPopup {
                DrawerAnchoredPopupView(popup: presentedPopup, onClose: { self.presentedPopup = nil })
                    .padding(.horizontal, 12)
                    .padding(.bottom, 82)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            if let parent = store.selectedSubsection?.parent { expandedSections.insert(parent) }
        }
    }

    @ViewBuilder
    private func drawerRow(_ section: AppSection) -> some View {
        let expandable = section == .structure || section == .administration
        Button {
            if expandable {
                withAnimation(.easeInOut(duration: 0.22)) {
                    if expandedSections.contains(section) { expandedSections.remove(section) } else { expandedSections.insert(section) }
                }
            } else {
                store.select(section)
            }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: section.icon).frame(width: 24)
                Text(section.title)
                    .font(.subheadline.weight(store.selectedSection == section ? .bold : .medium))
                    .multilineTextAlignment(.leading)
                Spacer()
                if expandable {
                    Image(systemName: expandedSections.contains(section) ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                } else if store.selectedSection == section {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(TSFTheme.gold)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(store.selectedSection == section ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityValue(store.selectedSection == section ? "Sélectionné" : "")
        .accessibilityHint(expandable ? "Déplie les sous-modules" : "Ouvre le module")
    }

    private func subsections(for section: AppSection) -> [AppSubsection] {
        switch section {
        case .structure: AppSubsection.structureItems
        case .administration: AppSubsection.administrationItems
        default: []
        }
    }
}

private enum DrawerPopup: String, CaseIterable, Identifiable {
    case help
    case profile
    case messages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .help: "Aide"
        case .profile: "Profil"
        case .messages: "Messages"
        }
    }

    var icon: String {
        switch self {
        case .help: "questionmark.circle.fill"
        case .profile: "person.crop.circle.fill"
        case .messages: "envelope.fill"
        }
    }
}

private struct DrawerAnchoredPopupView: View {
    @Environment(AppStore.self) private var store
    let popup: DrawerPopup
    let onClose: () -> Void
    @State private var showsLogoutConfirmation = false
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(popup.title, systemImage: popup.icon)
                    .font(.headline)
                    .foregroundStyle(TSFTheme.forest)
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(TSFTheme.secondaryInk)
                    .accessibilityLabel("Fermer")
            }

            switch popup {
            case .profile:
                Text(store.currentAccount?.email ?? "demo@tsf.fr")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, alignment: .center)
                Text("Payé jusqu’au : 28/08/2027")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(10)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 10))
                Button(role: .destructive) { showsLogoutConfirmation = true } label: {
                    Label("Déconnexion", systemImage: "power")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.danger)
            case .help:
                Text("Aide contextuelle TSF")
                    .font(.subheadline.bold())
                Button("Consulter le guide") { feedback = "Guide simulé ouvert." }
                    .buttonStyle(.bordered)
            case .messages:
                Label("Aucun nouveau message", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(TSFTheme.forest)
            }

            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(TSFTheme.secondaryInk)
            }
        }
        .padding(16)
        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(TSFTheme.line) }
        .shadow(color: .black.opacity(0.22), radius: 18, y: 7)
        .alert("Se déconnecter de TSF ?", isPresented: $showsLogoutConfirmation) {
            Button("Annuler", role: .cancel) {}
            Button("Se déconnecter", role: .destructive) {
                onClose()
                store.logout()
            }
        } message: {
            Text("Vous reviendrez à l’écran de connexion.")
        }
    }
}

private struct DrawerPopupView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let popup: DrawerPopup
    @State private var showsLogoutConfirmation = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Label(popup.title, systemImage: popup.icon)
                    .font(.title2.bold())
                    .foregroundStyle(TSFTheme.forest)

                switch popup {
                case .help:
                    FeedbackBanner(message: "Centre d’aide TSF — Patients, Transports, Facturation et Télétransmission.", kind: .info)
                    Button("Consulter le guide de prise en main") {}
                        .buttonStyle(.bordered)
                    Button("Contacter l’assistance") {}
                        .buttonStyle(.bordered)
                case .messages:
                    VStack(spacing: 12) {
                        Label("Aucun nouveau message", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(TSFTheme.forest)
                        Text("Les notifications de votre structure apparaîtront ici.")
                            .font(.subheadline)
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                    .frame(maxWidth: .infinity)
                    .tsfCard()
                case .profile:
                    VStack(spacing: 0) {
                        DrawerProfileRow(label: "Compte", value: store.currentAccount?.email ?? "demo@tsf.fr")
                        DrawerProfileRow(label: "Utilisateur", value: "\(store.currentAccount?.firstName ?? "Camille") \(store.currentAccount?.lastName ?? "Martin")")
                        DrawerProfileRow(label: "Payé jusqu’au", value: "28/08/2027")
                    }
                    .tsfCard(padding: 0)
                    Button(role: .destructive) { showsLogoutConfirmation = true } label: {
                        Label("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.danger)
                }
                Spacer()
            }
            .padding(20)
            .background(PageBackground())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
            .alert("Se déconnecter de TSF ?", isPresented: $showsLogoutConfirmation) {
                Button("Annuler", role: .cancel) {}
                Button("Se déconnecter", role: .destructive) {
                    dismiss()
                    store.logout()
                }
            } message: {
                Text("Vous reviendrez à l’écran de connexion.")
            }
        }
    }
}

private struct DrawerProfileRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(TSFTheme.secondaryInk)
            Spacer()
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }
        .padding(16)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private enum SectionPreviewState: String, CaseIterable, Identifiable {
    case content = "Données"
    case empty = "Vide"
    case error = "Erreur"
    var id: String { rawValue }
}

private struct SectionDetailView: View {
    @Environment(AppStore.self) private var store
    let section: AppSection
    @State private var query = ""
    @State private var previewState: SectionPreviewState = .content
    @State private var showsResetConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: section.icon)
                        .font(.title2)
                        .foregroundStyle(TSFTheme.forest)
                        .frame(width: 50, height: 50)
                        .background(TSFTheme.mint, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(section.title)
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .foregroundStyle(TSFTheme.ink)
                        Text(section.summary)
                            .font(.subheadline)
                            .foregroundStyle(TSFTheme.secondaryInk)
                    }
                }

                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(TSFTheme.secondaryInk)
                    TextField("Rechercher", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(TSFTheme.secondaryInk)
                        }
                        .accessibilityLabel("Effacer la recherche")
                    }
                }
                .padding(.horizontal, 15)
                .frame(height: 50)
                .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(TSFTheme.line, lineWidth: 1)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("État de démonstration")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TSFTheme.secondaryInk)
                    Picker("État de démonstration", selection: $previewState) {
                        ForEach(SectionPreviewState.allCases) { state in
                            Text(state.rawValue).tag(state)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                content

                if section == .administration {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Données de démonstration")
                            .font(.headline)
                            .foregroundStyle(TSFTheme.ink)
                        Text("Supprime les comptes créés localement, restaure le compte demo et recrée toutes les données fictives.")
                            .font(.subheadline)
                            .foregroundStyle(TSFTheme.secondaryInk)
                        Button(role: .destructive) {
                            showsResetConfirmation = true
                        } label: {
                            Label("Réinitialiser les données de démonstration", systemImage: "arrow.counterclockwise.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 48)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.databaseResetAction.isLoading)
                    }
                    .tsfCard()
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PageBackground())
        .id(section)
        .onChange(of: section) { _, _ in
            query = ""
            previewState = .content
        }
        .alert("Réinitialiser toutes les données locales ?", isPresented: $showsResetConfirmation) {
            Button("Annuler", role: .cancel) {}
            Button("Réinitialiser", role: .destructive) {
                Task { _ = await store.resetDemoDatabase() }
            }
        } message: {
            Text("Les comptes créés sur ce simulateur seront supprimés. Cette action est irréversible.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch previewState {
        case .content:
            let rows = store.sectionRows.filter {
                query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query)
            }
            if rows.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "Aucun résultat",
                    message: "Modifiez votre recherche pour afficher d’autres éléments.",
                    actionTitle: "Effacer la recherche",
                    action: { query = "" }
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(rows) { row in
                        SectionRowView(title: row.title, detail: row.detail, status: row.status)
                    }
                }
            }
        case .empty:
            EmptyStateView(
                icon: section.icon,
                title: "Rien à afficher",
                message: "Les nouveaux éléments apparaîtront ici dès qu’ils seront disponibles.",
                actionTitle: "Actualiser",
                action: { previewState = .content }
            )
        case .error:
            EmptyStateView(
                icon: "wifi.exclamationmark",
                title: "Impossible de charger les données",
                message: "Une erreur de démonstration s’est produite. Vos informations n’ont pas été modifiées.",
                actionTitle: "Réessayer",
                isError: true,
                action: { previewState = .content }
            )
        }
    }
}

private struct SectionRowView: View {
    let title: String
    let detail: String
    let status: String

    var body: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(TSFTheme.mint)
                .frame(width: 42, height: 42)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(TSFTheme.forest)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(TSFTheme.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(TSFTheme.secondaryInk)
            }
            Spacer(minLength: 4)
            Text(status)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TSFTheme.forest)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(TSFTheme.mint, in: Capsule())
                .multilineTextAlignment(.trailing)
        }
        .tsfCard(padding: 15)
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    let actionTitle: String
    var isError = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 15) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(isError ? TSFTheme.danger : TSFTheme.forest)
                .frame(width: 72, height: 72)
                .background((isError ? TSFTheme.danger : TSFTheme.forest).opacity(0.09), in: Circle())
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(TSFTheme.ink)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(TSFTheme.secondaryInk)
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(TSFTheme.forest, in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .tsfCard(padding: 28)
    }
}
