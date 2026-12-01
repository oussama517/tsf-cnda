import SwiftUI

struct PatientCardModel: Identifiable, Hashable {
    let id = UUID()
    let civility: String
    let firstName: String
    let lastName: String
    let nir: String
    let phone: String
    let city: String
    let fund: String
    let status: String

    var fullName: String { "\(firstName) \(lastName)" }
}

struct PrescriptionCardModel: Identifiable, Hashable {
    let id = UUID()
    let number: String
    let patientName: String
    let prescriber: String
    let date: Date
    let completedTransports: Int
    let plannedTransports: Int
    let status: String
}

struct TransportCardModel: Identifiable, Hashable {
    let id = UUID()
    let patientName: String
    let date: Date
    let direction: String
    let departure: String
    let destination: String
    let driver: String
    let vehicle: String
    let status: String
    let shared: Bool
}

struct InvoiceCardModel: Identifiable, Hashable {
    let id = UUID()
    let number: String
    let patientName: String
    let date: Date
    let total: Double
    let balance: Double
    let status: String
    let rejected: Bool
}

enum GuidePreviewData {
    static let patients = [
        PatientCardModel(civility: "Mme", firstName: "Claire", lastName: "Martin", nir: "2 86 05 75 123 456", phone: "06 11 22 33 44", city: "Paris 15e", fund: "CPAM Paris", status: "Dossier complet"),
        PatientCardModel(civility: "M.", firstName: "Jean", lastName: "Dupont", nir: "1 74 11 92 321 654", phone: "06 22 33 44 55", city: "Boulogne-Billancourt", fund: "CPAM 92", status: "À vérifier"),
        PatientCardModel(civility: "Mme", firstName: "Sofia", lastName: "Bernard", nir: "2 91 08 94 567 891", phone: "06 33 44 55 66", city: "Issy-les-Moulineaux", fund: "CPAM 94", status: "ALD")
    ]

    static let prescriptions = [
        PrescriptionCardModel(number: "P-1052", patientName: "Claire Martin", prescriber: "Dr Élodie Garnier", date: .now, completedTransports: 3, plannedTransports: 10, status: "Valide"),
        PrescriptionCardModel(number: "P-1051", patientName: "Jean Dupont", prescriber: "Hôpital Saint-Joseph", date: Calendar.current.date(byAdding: .day, value: -4, to: .now)!, completedTransports: 7, plannedTransports: 8, status: "Expire bientôt"),
        PrescriptionCardModel(number: "P-1050", patientName: "Sofia Bernard", prescriber: "Dr Marc Rivière", date: Calendar.current.date(byAdding: .day, value: -8, to: .now)!, completedTransports: 1, plannedTransports: 6, status: "À compléter")
    ]

    static let transports: [TransportCardModel] = {
        let start = Calendar.current.startOfDay(for: .now)
        let names = ["Claire Martin", "Jean Dupont", "Sofia Bernard", "Alain Robert", "Nina Petit", "Marc Leroy", "Julie Moreau", "Paul Simon"]
        let destinations = ["Hôpital Saint-Joseph", "Clinique du Parc", "Centre médical Pasteur", "Hôpital Cochin"]
        return names.enumerated().map { index, name in
            TransportCardModel(
                patientName: name,
                date: Calendar.current.date(byAdding: .minute, value: 480 + index * 65, to: start)!,
                direction: index.isMultiple(of: 2) ? "Aller" : "Retour",
                departure: index.isMultiple(of: 2) ? "Domicile patient" : destinations[index % destinations.count],
                destination: index.isMultiple(of: 2) ? destinations[index % destinations.count] : "Domicile patient",
                driver: index < 4 ? "Camille Martin" : "Nora Petit",
                vehicle: index < 5 ? "AB-123-TS" : "VSL-208-TS",
                status: index < 3 ? "Terminé" : "À venir",
                shared: index == 5 || index == 6
            )
        }
    }()

    static let invoices = [
        InvoiceCardModel(number: "F-2026-094", patientName: "Claire Martin", date: .now, total: 128.40, balance: 0, status: "Télétransmise", rejected: false),
        InvoiceCardModel(number: "F-2026-093", patientName: "Jean Dupont", date: .now, total: 257.47, balance: 114.80, status: "À valider", rejected: true),
        InvoiceCardModel(number: "F-2026-092", patientName: "Sofia Bernard", date: Calendar.current.date(byAdding: .day, value: -1, to: .now)!, total: 74.20, balance: 74.20, status: "Définitive", rejected: false),
        InvoiceCardModel(number: "F-2026-091", patientName: "Alain Robert", date: Calendar.current.date(byAdding: .day, value: -2, to: .now)!, total: 96.80, balance: 96.80, status: "Rejetée", rejected: true)
    ]
}

struct GuideModuleHeader: View {
    let title: String
    let subtitle: String
    let icon: String
    var primaryTitle: String? = nil
    var secondaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(TSFTheme.forest)
                    .frame(width: 50, height: 50)
                    .background(TSFTheme.mint, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .foregroundStyle(TSFTheme.ink)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(TSFTheme.secondaryInk)
                }
                Spacer(minLength: 0)
            }

            if primaryTitle != nil || secondaryTitle != nil {
                HStack(spacing: 10) {
                    if let secondaryTitle, let secondaryAction {
                        Button(action: secondaryAction) {
                            Label(secondaryTitle, systemImage: "camera.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(TSFTheme.forest)
                        .controlSize(.large)
                    }
                    if let primaryTitle, let primaryAction {
                        Button(action: primaryAction) {
                            Label(primaryTitle, systemImage: "plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TSFTheme.forest)
                        .controlSize(.large)
                    }
                }
            }
        }
    }
}

struct GuideSearchField: View {
    let placeholder: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(TSFTheme.secondaryInk)
            TextField(placeholder, text: $query)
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
        .frame(minHeight: 50)
        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(TSFTheme.line, lineWidth: 1)
        }
    }
}

struct GuideStatusPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(color.opacity(0.11), in: Capsule())
            .accessibilityLabel("Statut : \(text)")
    }

    private var color: Color {
        let value = text.lowercased()
        if value.contains("rejet") || value.contains("expir") { return TSFTheme.danger }
        if value.contains("valider") || value.contains("compléter") || value.contains("vérifier") { return TSFTheme.warning }
        if value.contains("télétransmise") || value.contains("valide") || value.contains("complet") || value.contains("terminé") { return TSFTheme.forest }
        return .blue
    }
}

extension Date {
    var guideDayText: String {
        formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "fr_FR")))
    }

    var guideTimeText: String {
        formatted(.dateTime.hour().minute().locale(Locale(identifier: "fr_FR")))
    }
}
