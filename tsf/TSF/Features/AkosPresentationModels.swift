import Foundation
import Observation

struct PrototypeReferenceItem: Identifiable, Hashable {
    let id: UUID
    var title: String
    var code: String
    var detail: String
    var status: String
    var department: String = ""
    var isTeletransmissible = false
}

struct PrototypeReferenceDraft: Equatable {
    var editingID: UUID?
    var title = ""
    var code = ""
    var detail = ""
    var status = "Actif"
    var department = ""
    var isTeletransmissible = false

    init() {}

    init(_ item: PrototypeReferenceItem) {
        editingID = item.id
        title = item.title
        code = item.code
        detail = item.detail
        status = item.status
        department = item.department
        isTeletransmissible = item.isTeletransmissible
    }
}

struct PrototypeVehicleReference: Identifiable, Hashable {
    let id: UUID
    var designation: String
    var registration: String
    var adsDepartment: String
    var adsNumber: String
    var adsINSEE: String
    var adsFundCode: String
    var startDate: Date
    var endDate: Date?
    var lastInspection: Date?
    var tollBadge: String
    var isTPMR: Bool
    var isActive: Bool
    var reminders: [String]
}

struct PrototypeDriverReference: Identifiable, Hashable {
    let id: UUID
    var firstName: String
    var lastName: String
    var professionalCard: String
    var department: String
    var assignedVehicleID: UUID?
    var isActive: Bool

    var displayName: String { "\(lastName.uppercased()) \(firstName)" }
}

struct PrototypeTariffReference: Identifiable, Hashable {
    let id: UUID
    var department: String
    var convention: String
    var effectiveDate: Date
    var forfaitDayCents: Int
    var forfaitNightCents: Int
    var kilometerCents: Int
    var waitingCents: Int
    var localSupplementCodes: [String]
}

struct PrototypeVATReference: Identifiable, Hashable {
    let id: UUID
    var label: String
    var rate: Double
    var effectiveDate: Date
}

struct PrototypeFreeInvoiceLine: Identifiable, Hashable {
    let id: UUID
    var label: String
    var quantity: Int
    var unitPriceCents: Int
    var vatRate: Double

    var totalCents: Int { quantity * unitPriceCents }
}

struct PrototypeFreeInvoice: Identifiable, Hashable {
    let id: UUID
    var number: String
    var kind: String
    var date: Date
    var account: String
    var paymentMethod: String
    var status: String
    var lines: [PrototypeFreeInvoiceLine]

    var totalCents: Int { lines.reduce(0) { $0 + $1.totalCents } }
}

enum PrototypeFinancialKind: String, CaseIterable, Identifiable {
    case invoice = "Factures"
    case payment = "Règlements"
    case credit = "Avoirs"
    var id: String { rawValue }
}

struct PrototypeFinancialEntry: Identifiable, Hashable {
    let id: UUID
    var kind: PrototypeFinancialKind
    var reference: String
    var thirdParty: String
    var date: Date
    var amountCents: Int
    var status: String
}

struct PrototypeNoemieReturnItem: Identifiable, Hashable {
    let id: UUID
    var number: String
    var fundName: String
    var importedAt: Date
    var batchNumber: String
    var acceptedActs: Int
    var rejectedActs: Int
    var amountCents: Int
    var reference: String
}

struct PrototypeReportRequest: Identifiable, Hashable {
    let id: UUID
    var kind: String
    var startDate: Date
    var endDate: Date
    var status: String
}

@MainActor
@Observable
final class PrototypeReferenceCatalog {
    var funds: [PrototypeReferenceItem]
    var mutuals: [PrototypeReferenceItem]
    var prescribers: [PrototypeReferenceItem]
    var sites: [PrototypeReferenceItem]
    var articles: [PrototypeReferenceItem]
    var miscellaneousClients: [PrototypeReferenceItem]
    var contacts: [PrototypeReferenceItem]
    var postalCodes: [PrototypeReferenceItem]
    var vehicles: [PrototypeVehicleReference]
    var drivers: [PrototypeDriverReference]
    var tariffs: [PrototypeTariffReference]
    var vatRates: [PrototypeVATReference]
    var paymentMethods: [PrototypeReferenceItem]
    var freeInvoices: [PrototypeFreeInvoice]
    var financialEntries: [PrototypeFinancialEntry]
    var noemieReturns: [PrototypeNoemieReturnItem]
    var reportRequests: [PrototypeReportRequest] = []

    init() {
        let vehicleA = Self.id("00000000-0000-0000-0000-000000000101")
        let vehicleB = Self.id("00000000-0000-0000-0000-000000000102")

        funds = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000001"), title: "CPAM 78 Versailles", code: "781", detail: "Centre 8121", status: "Actif", department: "78", isTeletransmissible: true),
            .init(id: Self.id("00000000-0000-0000-0000-000000000002"), title: "CPAM de Paris", code: "751", detail: "Centre 0101", status: "Actif", department: "75", isTeletransmissible: true)
        ]
        mutuals = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000011"), title: "Mutuelle Santé Démo", code: "MUT-001", detail: "AMC conventionnée", status: "Actif", isTeletransmissible: true)
        ]
        prescribers = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000021"), title: "AIT LHACHMI Nadia", code: "RPPS 10009999999", detail: "Centre hospitalier · FINESS 750000999", status: "Actif", department: "78")
        ]
        sites = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000031"), title: "Hôpital de Rambouillet", code: "FINESS 780000999", detail: "5 rue Pierre et Marie Curie", status: "Actif", department: "78")
        ]
        articles = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000041"), title: "Assistance administrative", code: "ART-001", detail: "65,00 € HT", status: "Actif")
        ]
        miscellaneousClients = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000051"), title: "Clinique du Parc", code: "CLI-001", detail: "Client divers", status: "Actif")
        ]
        contacts = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000061"), title: "Accueil facturation", code: "01 44 55 66 77", detail: "facturation@exemple.fr", status: "Actif")
        ]
        postalCodes = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000071"), title: "Rambouillet", code: "78120", detail: "INSEE 78617", status: "Actif", department: "78"),
            .init(id: Self.id("00000000-0000-0000-0000-000000000072"), title: "Paris", code: "75015", detail: "INSEE 75115", status: "Actif", department: "75")
        ]
        vehicles = [
            .init(id: vehicleA, designation: "TESLA Y", registration: "GM-894-LH", adsDepartment: "78", adsNumber: "ADS-078-001", adsINSEE: "78617", adsFundCode: "781", startDate: .now, tollBadge: "TL-078-01", isTPMR: false, isActive: true, reminders: ["Contrôle technique annuel"]),
            .init(id: vehicleB, designation: "VSL TSF", registration: "VSL-208-TS", adsDepartment: "92", adsNumber: "ADS-092-002", adsINSEE: "92012", adsFundCode: "921", startDate: .now, tollBadge: "TL-092-02", isTPMR: true, isActive: true, reminders: [])
        ]
        drivers = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000111"), firstName: "Souleimane", lastName: "Habbani", professionalCard: "TAXI-DEMO-01", department: "78", assignedVehicleID: vehicleA, isActive: true),
            .init(id: Self.id("00000000-0000-0000-0000-000000000112"), firstName: "Nora", lastName: "Petit", professionalCard: "TAXI-DEMO-02", department: "92", assignedVehicleID: vehicleB, isActive: true)
        ]
        tariffs = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000121"), department: "78", convention: "Convention 2026 V1", effectiveDate: .now, forfaitDayCents: 1300, forfaitNightCents: 1950, kilometerCents: 112, waitingCents: 2800, localSupplementCodes: ["01", "02", "03"]),
            .init(id: Self.id("00000000-0000-0000-0000-000000000122"), department: "92", convention: "Convention 2026 V1", effectiveDate: .now, forfaitDayCents: 1400, forfaitNightCents: 2100, kilometerCents: 118, waitingCents: 3000, localSupplementCodes: ["01", "02", "03"])
        ]
        vatRates = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000131"), label: "Transport TAXI", rate: 10, effectiveDate: .now),
            .init(id: Self.id("00000000-0000-0000-0000-000000000132"), label: "Péages", rate: 20, effectiveDate: .now)
        ]
        paymentMethods = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000141"), title: "Virement", code: "VIR", detail: "Compte bancaire TSF", status: "Actif"),
            .init(id: Self.id("00000000-0000-0000-0000-000000000142"), title: "Carte bancaire", code: "CB", detail: "Encaissement direct", status: "Actif"),
            .init(id: Self.id("00000000-0000-0000-0000-000000000143"), title: "Espèces", code: "ESP", detail: "Encaissement direct", status: "Actif")
        ]
        freeInvoices = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000151"), number: "FL-018", kind: "Facture", date: .now, account: "Clinique du Parc", paymentMethod: "Virement", status: "Brouillon", lines: [.init(id: UUID(), label: "Assistance administrative", quantity: 1, unitPriceCents: 6500, vatRate: 20)])
        ]
        financialEntries = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000161"), kind: .invoice, reference: "F-2026-000180", thirdParty: "CPAM 78 Versailles", date: .now, amountCents: 12840, status: "À rapprocher"),
            .init(id: Self.id("00000000-0000-0000-0000-000000000162"), kind: .payment, reference: "REG-2026-0042", thirdParty: "CPAM 78 Versailles", date: .now, amountCents: 12840, status: "Rapproché"),
            .init(id: Self.id("00000000-0000-0000-0000-000000000163"), kind: .credit, reference: "AV-2026-0004", thirdParty: "Mutuelle Santé Démo", date: .now, amountCents: 1240, status: "Émis")
        ]
        noemieReturns = [
            .init(id: Self.id("00000000-0000-0000-0000-000000000171"), number: "RET-2026-071", fundName: "CPAM 78 Versailles", importedAt: .now, batchNumber: "LOT-2026-045", acceptedActs: 7, rejectedActs: 1, amountCents: 78630, reference: "NOEMIE 900")
        ]
    }

    func items(for subsection: AppSubsection) -> [PrototypeReferenceItem] {
        switch subsection {
        case .funds: funds
        case .mutuals: mutuals
        case .prescribers: prescribers
        case .sites: sites
        case .articles: articles
        case .miscellaneousClients: miscellaneousClients
        case .contacts: contacts
        case .postalCodes: postalCodes
        case .paymentMethods: paymentMethods
        case .vehicles:
            vehicles.map { .init(id: $0.id, title: $0.designation, code: $0.registration, detail: "\($0.adsNumber) · Dép. \($0.adsDepartment)", status: $0.isActive ? "Actif" : "Inactif", department: $0.adsDepartment) }
        case .drivers:
            drivers.map { .init(id: $0.id, title: $0.displayName, code: $0.professionalCard, detail: "Département \($0.department)", status: $0.isActive ? "Actif" : "Inactif", department: $0.department) }
        case .tariffs:
            tariffs.map { .init(id: $0.id, title: "Dép. \($0.department)", code: $0.convention, detail: "Application : \($0.effectiveDate.formatted(date: .abbreviated, time: .omitted))", status: "Applicable", department: $0.department) }
        case .vat:
            vatRates.map { .init(id: $0.id, title: $0.label, code: $0.rate.formatted() + " %", detail: "Application : \($0.effectiveDate.formatted(date: .abbreviated, time: .omitted))", status: "Actif") }
        case .options: []
        }
    }

    func save(_ draft: PrototypeReferenceDraft, in subsection: AppSubsection) {
        var rows = items(for: subsection)
        let value = PrototypeReferenceItem(
            id: draft.editingID ?? UUID(),
            title: draft.title.trimmed,
            code: draft.code.trimmed,
            detail: draft.detail.trimmed,
            status: draft.status,
            department: draft.department.trimmed,
            isTeletransmissible: draft.isTeletransmissible
        )
        if let index = rows.firstIndex(where: { $0.id == value.id }) { rows[index] = value } else { rows.insert(value, at: 0) }
        set(rows, for: subsection)
    }

    func delete(_ id: UUID, from subsection: AppSubsection) {
        var rows = items(for: subsection)
        rows.removeAll { $0.id == id }
        set(rows, for: subsection)
    }

    func addFreeInvoice(kind: String, account: String, paymentMethod: String, lines: [PrototypeFreeInvoiceLine]) {
        let number = String(format: "FL-%03d", freeInvoices.count + 19)
        freeInvoices.insert(.init(id: UUID(), number: number, kind: kind, date: .now, account: account, paymentMethod: paymentMethod, status: "Brouillon", lines: lines), at: 0)
    }

    func registerReport(kind: String, start: Date, end: Date) {
        reportRequests.insert(.init(id: UUID(), kind: kind, startDate: start, endDate: end, status: "Aperçu prêt"), at: 0)
    }

    private func set(_ rows: [PrototypeReferenceItem], for subsection: AppSubsection) {
        switch subsection {
        case .funds: funds = rows
        case .mutuals: mutuals = rows
        case .prescribers: prescribers = rows
        case .sites: sites = rows
        case .articles: articles = rows
        case .miscellaneousClients: miscellaneousClients = rows
        case .contacts: contacts = rows
        case .postalCodes: postalCodes = rows
        case .paymentMethods: paymentMethods = rows
        case .vehicles, .drivers, .tariffs, .vat, .options: break
        }
    }

    private static func id(_ value: String) -> UUID { UUID(uuidString: value)! }
}
