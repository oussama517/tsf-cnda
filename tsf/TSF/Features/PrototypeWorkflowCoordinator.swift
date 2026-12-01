import SwiftUI

struct PrototypeWorkflowCoordinatorView: View {
    @Environment(PrototypeWorkflowStore.self) private var store
    let entry: PrototypeFlowEntry
    @State private var path: [PrototypeWorkflowRoute] = []
    @State private var showsAbandonConfirmation = false

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: PrototypeWorkflowRoute.self) { route in
                    destination(for: route)
                }
        }
        .interactiveDismissDisabled(hasDraft)
        .alert("Voulez-vous abandonner vos modifications ?", isPresented: $showsAbandonConfirmation) {
            Button("Continuer l’édition", role: .cancel) {}
            Button("Abandonner", role: .destructive) { store.closeFlow() }
        }
    }

    @ViewBuilder
    private var root: some View {
        switch entry {
        case .transport:
            PrototypeTransportStartView(path: $path, onClose: requestClose)
        case let .prescription(id):
            PrototypePrescriptionReviewView(prescriptionID: id, path: $path, onClose: requestClose)
        case let .invoice(id):
            if let id {
                PrototypeInvoiceDetailView(invoiceID: id, path: $path, onClose: requestClose)
            } else {
                PrototypeInvoicePreparationView(transportID: nil, path: $path, onClose: requestClose)
            }
        case let .action(route):
            destination(for: route)
        }
    }

    @ViewBuilder
    private func destination(for route: PrototypeWorkflowRoute) -> some View {
        switch route {
        case .prescriptionPicker:
            PrototypePrescriptionPickerView(path: $path)
        case .quickPrescription:
            PrototypeQuickPrescriptionView(path: $path)
        case .transportDetails:
            PrototypeTransportDetailsView(path: $path, onClose: requestClose)
        case .conflicts:
            PrototypeConflictsView(path: $path)
        case let .confirmation(id):
            PrototypeTransportConfirmationView(transportID: id, path: $path, onClose: { store.closeFlow() })
        case let .signature(id):
            PrototypeSignatureView(transportID: id)
        case let .prescriptionReview(id):
            PrototypePrescriptionReviewView(prescriptionID: id, path: $path, onClose: requestClose)
        case let .pecLogin(id):
            PrototypePECLoginView(prescriptionID: id, path: $path)
        case let .pecResult(id):
            PrototypePECResultView(prescriptionID: id, path: $path)
        case let .invoicePreparation(transportID):
            PrototypeInvoicePreparationView(transportID: transportID, path: $path, onClose: requestClose)
        case let .invoiceDetail(id):
            PrototypeInvoiceDetailView(invoiceID: id, path: $path, onClose: requestClose)
        case .companyB2:
            PrototypeCompanyB2SettingsView()
        case let .patientB2(id):
            PrototypePatientB2SourceView(patientID: id)
        case let .transportB2(id):
            PrototypeTransportB2SourceView(transportID: id)
        case let .invoicePricing(id):
            PrototypeInvoicePricingSourceView(invoiceID: id)
        case let .carrierSignature(id):
            PrototypeCarrierSignatureView(invoiceID: id)
        case let .pdf(id):
            PrototypeInvoicePDFView(invoiceID: id, onClose: { store.closeFlow() })
        }
    }

    private var hasDraft: Bool {
        switch entry {
        case .transport: store.transportDraft.hasEdits
        case .prescription: !store.prescriptionDraft.label.isEmpty
        case .invoice: !store.invoiceDraft.selectedTransportIDs.isEmpty
        case .action: false
        }
    }

    private func requestClose() {
        if hasDraft { showsAbandonConfirmation = true } else { store.closeFlow() }
    }
}

struct PrototypeWorkflowToolbar: ToolbarContent {
    let title: String
    let actionTitle: String?
    let actionEnabled: Bool
    let onAction: (() -> Void)?
    let onClose: () -> Void

    init(title: String, actionTitle: String? = nil, actionEnabled: Bool = true, onAction: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.title = title
        self.actionTitle = actionTitle
        self.actionEnabled = actionEnabled
        self.onAction = onAction
        self.onClose = onClose
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(title)
                .font(.headline)
                .foregroundStyle(TSFTheme.ink)
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Fermer", action: onClose)
        }
        if let actionTitle, let onAction {
            ToolbarItem(placement: .confirmationAction) {
                Button(actionTitle, action: onAction)
                    .fontWeight(.bold)
                    .disabled(!actionEnabled)
            }
        }
    }
}

struct PrototypeSectionTitle: View {
    let title: String
    var systemImage: String?

    var body: some View {
        HStack(spacing: 9) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(TSFTheme.forest)
            }
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(TSFTheme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 5)
    }
}

struct PrototypeFieldError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.caption)
            .foregroundStyle(TSFTheme.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
