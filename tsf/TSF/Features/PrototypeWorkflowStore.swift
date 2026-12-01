import Foundation
import Observation

enum PrototypeFlowEntry: Identifiable, Equatable {
    case transport(patientID: UUID?)
    case prescription(id: UUID?)
    case invoice(id: UUID?)
    case action(PrototypeWorkflowRoute)

    var id: String {
        switch self {
        case let .transport(patientID): "transport-\(patientID?.uuidString ?? "new")"
        case let .prescription(id): "prescription-\(id?.uuidString ?? "new")"
        case let .invoice(id): "invoice-\(id?.uuidString ?? "new")"
        case let .action(route): "action-\(String(describing: route))"
        }
    }
}

enum PrototypeWorkflowRoute: Hashable {
    case prescriptionPicker
    case quickPrescription
    case transportDetails
    case conflicts
    case confirmation(UUID)
    case signature(UUID)
    case prescriptionReview(UUID)
    case pecLogin(UUID)
    case pecResult(UUID)
    case invoicePreparation(UUID?)
    case invoiceDetail(UUID)
    case companyB2
    case patientB2(UUID)
    case transportB2(UUID)
    case invoicePricing(UUID)
    case carrierSignature(UUID)
    case pdf(UUID)
}

enum PrototypeAdvanceMode: String, CaseIterable, Hashable {
    case none = "Aucune"
    case total = "Totale"
    case partial = "Partielle"
}

enum PrototypeInvoiceCopy: String, CaseIterable, Hashable {
    case insurer = "Organisme"
    case insured = "Assuré"
    case taxi = "Taxi"
}

/// Description immuable du formulaire réglementaire présenté par l'interface.
///
/// Le SHA-256 et le remplissage de l'AcroForm restent sous la responsabilité du
/// moteur documentaire. L'iPhone n'utilise ce descripteur que pour afficher la
/// bonne version du fond officiel et calculer le nombre de feuillets attendus.
struct B2FormTemplateDescriptor: Equatable {
    let identifier: String
    let version: String
    let resourceName: String
    let canonicalFieldCount: Int

    static let current = B2FormTemplateDescriptor(
        identifier: "facture-taxi-conventionne",
        version: "606b-09/2025",
        resourceName: "606b-09-2025",
        canonicalFieldCount: 278
    )
}

enum PrototypeB2PricingCode: String, CaseIterable, Hashable, Identifiable {
    case forfait = "FX"
    case kilometer = "KXN"
    case supplement = "SX1"
    case toll = "PEA"
    case tpmr = "TMR"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forfait: "Forfait"
        case .kilometer: "Tarif kilométrique"
        case .supplement: "Supplément local"
        case .toll: "Péage"
        case .tpmr: "TPMR"
        }
    }
}

/// Ligne de présentation alignée sur la grille du 606b.
/// Tous les montants restent en centimes afin d'éviter les divergences
/// d'arrondi avant le branchement du moteur tarifaire de Claude.
struct PrototypeB2PricingLine: Identifiable, Hashable {
    var id: PrototypeB2PricingCode { code }
    let code: PrototypeB2PricingCode
    var baseCents: Int
    var organismeCents: Int
    var insuredCents: Int

    var isBalanced: Bool { baseCents == organismeCents + insuredCents }
}

struct PrototypeSignaturePoint: Hashable {
    let x: Double
    let y: Double

    init(_ point: CGPoint) {
        x = point.x
        y = point.y
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

/// Tracé temporaire de signature conservé pendant toute la session SwiftUI.
/// Il ne constitue pas l'actif signé définitif, qui sera stocké par le backend.
struct PrototypeSignatureCapture: Hashable {
    var strokes: [[PrototypeSignaturePoint]] = []

    init(strokes: [[CGPoint]] = []) {
        self.strokes = strokes.map { $0.map(PrototypeSignaturePoint.init) }
    }

    var points: [[CGPoint]] { strokes.map { $0.map(\.cgPoint) } }
    var isEmpty: Bool { strokes.allSatisfy(\.isEmpty) }
}

enum PrototypeB2IssueModule: String, CaseIterable, Hashable, Identifiable {
    case company = "Structure"
    case patient = "Patient / Assuré"
    case prescription = "Prescription"
    case transport = "Transport"
    case pricing = "Tarification"
    case signatures = "Signatures"

    var id: String { rawValue }
}

struct PrototypeB2CompanyProfile: Equatable {
    var companyName = "TSF Mobilité Santé"
    var address = "12 avenue des Soins, 75015 Paris"
    var billingIdentifier = "AM-750000001"
    var transmissionMode = "B2"
    var defaultSignaturePlace = "Paris"
    var nextInvoiceNumber = "F-2026-000181"
    var fx1Amount = "13,00"
    var fx2Amount = "15,00"
    var localSupplementAmount = "2,00"
    var hasConfiguredStamp = true
    var stampLabel = "Cachet TSF Mobilité Santé"
}

struct PrototypeB2PatientDetails: Equatable {
    var beneficiaryNIR = ""
    var beneficiaryBirthDate: Date?
    var paymentCenterName = ""
    var paymentCenterNumber = ""
    var hasDifferentInsured = false
    var insuredLastName = ""
    var insuredFirstName = ""
    var insuredBirthName = ""
    var insuredNIR = ""
}

struct PrototypeTransportB2Draft: Equatable {
    var transportID: UUID?
    var departureDate = Date.now
    var arrivalDate = Date.now
    var departureAddress = ""
    var arrivalAddress = ""
    var departureINSEE = ""
    var departureFINESS = ""
    var arrivalINSEE = ""
    var arrivalFINESS = ""
    var majoration = "Aucune"
    var soloOver30KM = false
    var sharedDiscountPercent = 0
    var driver = ""
    var vehicleRegistration = ""
    var adsNumber = ""
    var emptyHospitalReturn = false
    var kilometerRate = ""
    var distance = ""
    var passengerCount = 1
    var supplementDetails = ""
    var localSupplementCode = "Aucun"
    var supplementAmount = ""
    var tollBadgeNumber = ""
    var tollAmount = ""
    var isTPMR = false
    var patientAttestationPlace = ""
    var patientAttestationDate = Date.now
    var unableToSign = false
}

enum PrototypeB2IssueTarget: Hashable {
    case company
    case patient(UUID)
    case prescription(UUID)
    case transport(UUID)
    case invoicePricing(UUID)
    case patientSignature(UUID)
    case carrierSignature(UUID)
}

struct PrototypeB2Issue: Identifiable, Hashable {
    let id: String
    let module: PrototypeB2IssueModule
    let fieldKey: String
    let title: String
    let detail: String
    let target: PrototypeB2IssueTarget
}

struct PrototypePrescription: Identifiable, Hashable {
    let id: UUID
    var patientID: UUID
    var label: String
    var date: Date
    var prescriber: String
    var doctor: String
    var fund: String
    var plannedTransports: Int
    var completedTransports: Int
    var validityEnd: Date?
    var mutual: String
    var mutualMemberNumber: String
    var insuranceNature: String
    var proofNature: String
    var exemptionCode: String
    var fundShare: Int
    var mutualShare: Int
    var oldConvention: Bool
    var prescriberAMNumber = "AM-750000123"
    var prescriberRPPSNumber = "10009999999"
    var prescriberStructure = "Centre hospitalier de démonstration"
    var prescriberStructureIdentifierType = "FINESS"
    var prescriberStructureIdentifier = "750000999"
    var onlinePrescriptionNumber = "PRES-DEMO-2026-001"
    var prescriberLastName = "AIT LHACHMI"
    var prescriberFirstName = "Nadia"
    var prescriberID: UUID?
    var fundID: UUID?
    var mutualID: UUID?
}

struct PrototypeTransport: Identifiable, Hashable {
    let id: UUID
    var patientID: UUID
    var prescriptionID: UUID
    var label: String
    var direction: String
    var departureDate: Date
    var arrivalDate: Date
    var driver: String
    var vehicle: String
    var departureTitle: String
    var departureAddress: String
    var departurePostalCity: String
    var arrivalTitle: String
    var arrivalAddress: String
    var arrivalPostalCity: String
    var forfait: String
    var distance: Double
    var passengerCount: Int
    var toll: Double
    var isTPMR: Bool
    var isSolo: Bool
    var refusesShared: Bool
    var isSigned: Bool
    var amount: Double
    var departureINSEE = "78617"
    var departureFINESS = ""
    var arrivalINSEE = "78617"
    var arrivalFINESS = "780000999"
    var majoration = "Aucune"
    var soloOver30KM = false
    var sharedDiscountPercent = 0
    var vehicleRegistration = "GM-894-LH"
    var adsNumber = "ADS-078-001"
    var emptyHospitalReturn = false
    var kilometerRate = 1.12
    var supplementDetails = ""
    var localSupplementCode = "Aucun"
    var supplementAmount = 0.0
    var tollBadgeNumber = ""
    var patientAttestationPlace = "Rambouillet"
    var patientAttestationDate = Date.now
    var unableToSign = false
    var attestationConfirmed = false
    var subrogationAuthorized = false
    var patientSignature = PrototypeSignatureCapture()
    var driverID: UUID?
    var vehicleID: UUID?
    var tariffID: UUID?
}

struct PrototypeInvoice: Identifiable, Hashable {
    let id: UUID
    var number: String
    var patientID: UUID
    var prescriptionID: UUID
    var transportIDs: [UUID]
    var date: Date
    var total: Double
    var balance: Double
    var status: String
    var rejected: Bool
    var pecIntegrated: Bool
    var copy = PrototypeInvoiceCopy.insurer
    var transmissionMode = "B2"
    var forfaitCode = "FX1"
    var coverageRate = 100
    var insurerShare = 0.0
    var patientShare = 0.0
    var advanceMode = PrototypeAdvanceMode.total
    var directPayment = true
    var subrogationAuthorized = true
    var carrierSigned = false
    var carrierSignaturePlace = ""
    var carrierSignatureDate = Date.now
    var carrierSignature = PrototypeSignatureCapture()
    var pricingLines: [PrototypeB2PricingLine] = []

    var annexSheetCount: Int {
        let overflow = max(0, transportIDs.count - 2)
        return overflow == 0 ? 0 : Int(ceil(Double(overflow) / 10.0))
    }

    var documentPageCount: Int { 1 + annexSheetCount }
}

struct PrototypeTransportDraft: Equatable {
    var editingID: UUID?
    var patientID: UUID?
    var prescriptionID: UUID?
    var createNewPrescription = false
    var oldConvention = false
    var label = ""
    var direction = "Aller"
    var departureDate = Date.now
    var arrivalDate = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now
    var driver = "HABBANI SOULEIMANE"
    var vehicle = "TESLA Y GM894LH"
    var departureTitle = "Domicile"
    var departureAddress = "17a rue du muguet"
    var departurePostalCity = "78120 - RAMBOUILLET"
    var arrivalTitle = "Hôpital de Rambouillet"
    var arrivalAddress = "5 rue Pierre et Marie Curie"
    var arrivalPostalCity = "78120 - RAMBOUILLET"
    var forfait = "FX1 - Prise en charge et accompagnement"
    var distance = "3"
    var passengerCount = 1
    var toll = "0"
    var isTPMR = false
    var isSolo = false
    var hasSupplement = false
    var emptyHospitalReturn = false
    var refusesShared = false
    var departureINSEE = "78617"
    var departureFINESS = ""
    var arrivalINSEE = "78617"
    var arrivalFINESS = "780000999"
    var majoration = "Aucune"
    var soloOver30KM = false
    var sharedDiscountPercent = 0
    var vehicleRegistration = "GM-894-LH"
    var adsNumber = "ADS-078-001"
    var kilometerRate = "1,12"
    var supplementDetails = ""
    var localSupplementCode = "Aucun"
    var supplementAmount = "0"
    var tollBadgeNumber = ""
    var driverID: UUID?
    var vehicleID: UUID?
    var tariffID: UUID?

    var hasEdits: Bool {
        patientID != nil || prescriptionID != nil || editingID != nil || label.isEmpty == false
    }
}

struct PrototypePrescriptionDraft: Equatable {
    var editingID: UUID?
    var patientID: UUID?
    var label = ""
    var date = Date.now
    var prescriber = "CENTRE HOSPITALIER"
    var doctor = "AIT LHACHMI Nadia"
    var fund = "CPAM 78 VERSAILLES"
    var plannedTransports = 20
    var validityEnd: Date?
    var mutual = ""
    var mutualMemberNumber = ""
    var insuranceNature = "10 - Maladie"
    var proofNature = "2 - Carte d’assuré social"
    var exemptionCode = "4 - Soins conformes au protocole"
    var fundShare = 100
    var mutualShare = 0
    var oldConvention = false
    var prescriberAMNumber = "AM-750000123"
    var prescriberRPPSNumber = "10009999999"
    var prescriberStructure = "Centre hospitalier de démonstration"
    var prescriberStructureIdentifierType = "FINESS"
    var prescriberStructureIdentifier = "750000999"
    var onlinePrescriptionNumber = "PRES-DEMO-2026-001"
    var prescriberLastName = "AIT LHACHMI"
    var prescriberFirstName = "Nadia"
    var prescriberID: UUID?
    var fundID: UUID?
    var mutualID: UUID?
}

struct PrototypeCoverageDraft: Equatable {
    var particularSituation = ""
    var thirdPartyAMO = false
    var thirdPartyAMC = false
    var insuranceNatureCode = "10"
    var maternityDate: Date?
    var exemptionProof = "4"
    var mainScheme = "01"
    var organization = "781"
    var managementEntity = "8121"
    var coverageRate = 100
    var isIntegrated = false
}

struct PrototypeInvoiceDraft: Equatable {
    var date = Date.now
    var prescriptionID: UUID?
    var selectedTransportIDs: Set<UUID> = []
    var pecIntegrated = false
    var copy = PrototypeInvoiceCopy.insurer
    var transmissionMode = "B2"
    var forfaitCode = "FX1"
    var coverageRate = 100
    var advanceMode = PrototypeAdvanceMode.total
    var directPayment = true
    var subrogationAuthorized = true
}

struct PrototypeScheduleConflict: Identifiable, Hashable {
    let id = UUID()
    let transportID: UUID
    let title: String
    let detail: String
}

@MainActor
@Observable
final class PrototypeWorkflowStore {
    let referenceCatalog = PrototypeReferenceCatalog()
    /// Fiches patients servies par le dépôt : Supabase quand il répond, le
    /// cache SwiftData sinon. C'est la première des treize rubriques à ne plus
    /// vivre en mémoire.
    private(set) var patients: [PatientRecord] = []
    private(set) var patientsSource: PatientListSource = .cache
    var patientsState: AsyncActionState = .idle

    /// Patients du graphe de démonstration encore en mémoire.
    ///
    /// Les transports, prescriptions et factures du prototype les référencent
    /// par identifiant. Tant que leurs rubriques ne sont pas branchées, les
    /// effacer afficherait « Patient » partout. Ils ne sont PAS proposés à la
    /// saisie : seules les fiches persistées le sont.
    private(set) var demoPatients: [PatientRecord]

    var prescriptions: [PrototypePrescription]
    var transports: [PrototypeTransport]
    var invoices: [PrototypeInvoice]
    var activeFlow: PrototypeFlowEntry?
    var transportDraft = PrototypeTransportDraft()
    var prescriptionDraft = PrototypePrescriptionDraft()
    var coverageDraft = PrototypeCoverageDraft()
    var invoiceDraft = PrototypeInvoiceDraft()
    var companyB2Profile = PrototypeB2CompanyProfile()
    var transportB2Draft = PrototypeTransportB2Draft()
    private(set) var patientB2Details: [UUID: PrototypeB2PatientDetails] = [:]
    var conflicts: [PrototypeScheduleConflict] = []
    var pecAction: AsyncActionState = .idle
    var feedback: String?
    private(set) var temporaryInvoiceID: UUID?

    // MARK: - Document 606b

    /// Le PDF réellement rempli par le moteur, à partir de l'instantané serveur.
    ///
    /// Tant qu'il est `nil`, l'aperçu montre le fond officiel vierge : c'est le
    /// comportement d'origine, conservé comme repli plutôt que remplacé par une
    /// page muette.
    private(set) var renderedInvoicePDF: Data?
    /// La facture serveur correspondant à la facture affichée. Les deux ne
    /// portent pas le même identifiant : celle du parcours est locale.
    private(set) var serverInvoiceIDs: [UUID: UUID] = [:]
    private(set) var documentState: AsyncActionState = .idle

    private var nextInvoiceNumber = 181

    private var patientRepository: PatientRepository?
    private var draftRepository: B2DraftRepository?
    private var documentRepository: B2DocumentRepository?
    private var signatureRepository: SignatureAssetRepository?
    private var companyID: UUID?

    init() {
        let seed = Self.seedData()
        demoPatients = seed.patients
        prescriptions = seed.prescriptions
        transports = seed.transports
        invoices = seed.invoices
        patientB2Details = Dictionary(uniqueKeysWithValues: seed.patients.map {
            ($0.id, PrototypeB2PatientDetails(
                beneficiaryNIR: $0.nir ?? "",
                beneficiaryBirthDate: $0.birthDate,
                paymentCenterName: $0.paymentCenter,
                paymentCenterNumber: "0101"
            ))
        })
    }

    // MARK: - Patients

    /// Rattache le store au dépôt choisi par `AppDependencies`.
    ///
    /// La vue ne voit qu'un protocole : elle ignore si les fiches viennent de
    /// Supabase ou de SwiftData, ce qu'exige la passation.
    func connect(patients repository: PatientRepository, companyID: UUID) {
        guard self.companyID != companyID || patientRepository == nil else { return }
        patientRepository = repository
        self.companyID = companyID
        patients = []
        patientsState = .idle
    }

    /// Rattache le parcours aux dépôts qui matérialisent puis rendent la facture.
    ///
    /// Séparé de `connect(patients:companyID:)` pour que la bascule reste
    /// progressive : une rubrique branchée n'oblige pas les autres à l'être.
    func connect(drafts: B2DraftRepository,
                 documents: B2DocumentRepository,
                 signatures: SignatureAssetRepository) {
        draftRepository = drafts
        documentRepository = documents
        signatureRepository = signatures
    }

    func loadPatients() async {
        guard let patientRepository, let companyID else { return }
        patientsState = .loading
        do {
            let list = try await patientRepository.patients(companyID: companyID)
            patients = list.records
            patientsSource = list.source
            patientsState = .idle
        } catch {
            // On conserve la liste précédente : la vider ferait croire à un
            // fichier patients vide, ce qui est plus trompeur qu'une erreur.
            patientsSource = .cache
            patientsState = .failure(message(for: error))
        }
    }

    /// Enregistre puis recharge. Renvoie `true` si la fiche est partie.
    @discardableResult
    func savePatient(_ patient: PatientRecord) async -> Bool {
        guard let patientRepository, let companyID else {
            patientsState = .failure("Aucune société active : reconnectez-vous.")
            return false
        }
        patientsState = .loading
        do {
            var record = patient
            record.companyID = companyID
            let saved = try await patientRepository.save(record)
            await loadPatients()
            feedback = "Fiche de \(saved.displayName) enregistrée."
            return true
        } catch {
            patientsState = .failure(message(for: error))
            return false
        }
    }

    @discardableResult
    func deletePatient(_ id: UUID) async -> Bool {
        guard let patientRepository, let companyID else { return false }
        patientsState = .loading
        do {
            try await patientRepository.delete(id: id, companyID: companyID)
            await loadPatients()
            feedback = "Fiche supprimée."
            return true
        } catch {
            patientsState = .failure(message(for: error))
            return false
        }
    }

    private func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription
            ?? "Une erreur inattendue est survenue."
    }

    // MARK: - Présentation B2 (session uniquement)

    func b2PatientDetails(for patientID: UUID) -> PrototypeB2PatientDetails {
        patientB2Details[patientID]
            ?? PrototypeB2PatientDetails(
                beneficiaryNIR: patient(patientID)?.nir ?? "",
                beneficiaryBirthDate: patient(patientID)?.birthDate,
                paymentCenterName: patient(patientID)?.paymentCenter ?? ""
            )
    }

    func saveB2PatientDetails(_ details: PrototypeB2PatientDetails, for patientID: UUID) {
        patientB2Details[patientID] = details
        feedback = "Informations assuré et centre payeur enregistrées dans la session."
    }

    var transportsToday: Int {
        transports.filter { Calendar.current.isDateInToday($0.departureDate) }.count
    }

    var upcomingTransports: Int {
        transports.filter { $0.departureDate > Date.now }.count
    }

    var toInvoiceCount: Int {
        transports.filter { transport in
            transport.isSigned && !invoices.contains(where: { $0.transportIDs.contains(transport.id) })
        }.count
    }

    var rejectedInvoiceCount: Int { invoices.filter(\.rejected).count }
    var todayRevenue: Double { transports.filter { Calendar.current.isDateInToday($0.departureDate) && $0.isSigned }.reduce(0) { $0 + $1.amount } }
    var weekRevenue: Double { 268.12 + todayRevenue }
    var invoicedThisPeriod: Double { invoices.reduce(0) { $0 + $1.total } }

    /// Cherche d'abord parmi les fiches persistées, puis dans le graphe de
    /// démonstration encore en mémoire. Les deux coexistent le temps que les
    /// autres rubriques soient branchées.
    func patient(_ id: UUID?) -> PatientRecord? {
        patients.first { $0.id == id } ?? demoPatients.first { $0.id == id }
    }
    func prescription(_ id: UUID?) -> PrototypePrescription? { prescriptions.first { $0.id == id } }
    func transport(_ id: UUID?) -> PrototypeTransport? { transports.first { $0.id == id } }
    func invoice(_ id: UUID?) -> PrototypeInvoice? { invoices.first { $0.id == id } }

    func startTransport(patientID: UUID? = nil) {
        var draft = PrototypeTransportDraft()
        let startOfDay = Calendar.current.startOfDay(for: .now)
        draft.departureDate = Calendar.current.date(byAdding: .minute, value: 14 * 60 + 30, to: startOfDay) ?? .now
        draft.arrivalDate = Calendar.current.date(byAdding: .minute, value: 15 * 60, to: startOfDay) ?? .now
        draft.patientID = patientID ?? patients.first?.id ?? demoPatients.first?.id
        draft.prescriptionID = prescriptions.first(where: { $0.patientID == draft.patientID })?.id
        if let driver = referenceCatalog.drivers.first(where: { $0.isActive }) {
            draft.driverID = driver.id
            draft.driver = driver.displayName
        }
        if let vehicle = referenceCatalog.vehicles.first(where: { $0.isActive }) {
            draft.vehicleID = vehicle.id
            draft.vehicle = "\(vehicle.designation) \(vehicle.registration)"
            draft.vehicleRegistration = vehicle.registration
            draft.adsNumber = vehicle.adsNumber
            draft.tollBadgeNumber = vehicle.tollBadge
            draft.isTPMR = vehicle.isTPMR
            draft.tariffID = referenceCatalog.tariffs.first(where: { $0.department == vehicle.adsDepartment })?.id
        }
        transportDraft = draft
        conflicts = []
        activeFlow = .transport(patientID: draft.patientID)
    }

    func editTransport(_ id: UUID) {
        guard let item = transport(id) else { return }
        transportDraft = PrototypeTransportDraft(
            editingID: item.id,
            patientID: item.patientID,
            prescriptionID: item.prescriptionID,
            label: item.label,
            direction: item.direction,
            departureDate: item.departureDate,
            arrivalDate: item.arrivalDate,
            driver: item.driver,
            vehicle: item.vehicle,
            departureTitle: item.departureTitle,
            departureAddress: item.departureAddress,
            departurePostalCity: item.departurePostalCity,
            arrivalTitle: item.arrivalTitle,
            arrivalAddress: item.arrivalAddress,
            arrivalPostalCity: item.arrivalPostalCity,
            forfait: item.forfait,
            distance: String(format: "%.0f", item.distance),
            passengerCount: item.passengerCount,
            toll: String(format: "%.0f", item.toll),
            isTPMR: item.isTPMR,
            isSolo: item.isSolo,
            hasSupplement: item.localSupplementCode != "Aucun" || item.supplementAmount > 0,
            emptyHospitalReturn: item.emptyHospitalReturn,
            refusesShared: item.refusesShared,
            departureINSEE: item.departureINSEE,
            departureFINESS: item.departureFINESS,
            arrivalINSEE: item.arrivalINSEE,
            arrivalFINESS: item.arrivalFINESS,
            majoration: item.majoration,
            soloOver30KM: item.soloOver30KM,
            sharedDiscountPercent: item.sharedDiscountPercent,
            vehicleRegistration: item.vehicleRegistration,
            adsNumber: item.adsNumber,
            kilometerRate: String(format: "%.2f", item.kilometerRate),
            supplementDetails: item.supplementDetails,
            localSupplementCode: item.localSupplementCode,
            supplementAmount: String(format: "%.2f", item.supplementAmount),
            tollBadgeNumber: item.tollBadgeNumber,
            driverID: item.driverID,
            vehicleID: item.vehicleID,
            tariffID: item.tariffID
        )
        activeFlow = .transport(patientID: item.patientID)
    }

    func prepareQuickPrescription() {
        prescriptionDraft = PrototypePrescriptionDraft(patientID: transportDraft.patientID, oldConvention: transportDraft.oldConvention)
        if let prescriber = referenceCatalog.prescribers.first {
            prescriptionDraft.prescriberID = prescriber.id
            prescriptionDraft.doctor = prescriber.title
            prescriptionDraft.prescriber = prescriber.detail
        }
        if let fund = referenceCatalog.funds.first {
            prescriptionDraft.fundID = fund.id
            prescriptionDraft.fund = fund.title
        }
        if let mutual = referenceCatalog.mutuals.first {
            prescriptionDraft.mutualID = mutual.id
            prescriptionDraft.mutual = mutual.title
        }
    }

    func selectPrescriber(_ id: UUID?) {
        prescriptionDraft.prescriberID = id
        guard let item = referenceCatalog.prescribers.first(where: { $0.id == id }) else { return }
        prescriptionDraft.doctor = item.title
        prescriptionDraft.prescriber = item.detail
        let names = item.title.split(separator: " ").map(String.init)
        prescriptionDraft.prescriberLastName = names.first ?? item.title
        prescriptionDraft.prescriberFirstName = names.dropFirst().joined(separator: " ")
        prescriptionDraft.prescriberRPPSNumber = item.code.filter(\.isNumber)
        prescriptionDraft.prescriberStructure = item.detail
    }

    func selectFund(_ id: UUID?) {
        prescriptionDraft.fundID = id
        if let item = referenceCatalog.funds.first(where: { $0.id == id }) { prescriptionDraft.fund = item.title }
    }

    func selectMutual(_ id: UUID?) {
        prescriptionDraft.mutualID = id
        prescriptionDraft.mutual = referenceCatalog.mutuals.first(where: { $0.id == id })?.title ?? ""
    }

    func selectDriver(_ id: UUID?) {
        transportDraft.driverID = id
        if let item = referenceCatalog.drivers.first(where: { $0.id == id }) { transportDraft.driver = item.displayName }
    }

    func selectVehicle(_ id: UUID?) {
        transportDraft.vehicleID = id
        guard let item = referenceCatalog.vehicles.first(where: { $0.id == id }) else { return }
        transportDraft.vehicle = "\(item.designation) \(item.registration)"
        transportDraft.vehicleRegistration = item.registration
        transportDraft.adsNumber = item.adsNumber
        transportDraft.tollBadgeNumber = item.tollBadge
        transportDraft.isTPMR = item.isTPMR
        transportDraft.tariffID = referenceCatalog.tariffs.first(where: { $0.department == item.adsDepartment })?.id
    }

    @discardableResult
    func saveQuickPrescription() -> UUID? {
        guard let patientID = prescriptionDraft.patientID, !prescriptionDraft.label.trimmed.isEmpty else { return nil }
        let id = prescriptionDraft.editingID ?? UUID()
        let item = PrototypePrescription(
            id: id,
            patientID: patientID,
            label: prescriptionDraft.label,
            date: prescriptionDraft.date,
            prescriber: prescriptionDraft.prescriber,
            doctor: [prescriptionDraft.prescriberFirstName.trimmed, prescriptionDraft.prescriberLastName.trimmed]
                .filter { !$0.isEmpty }
                .joined(separator: " "),
            fund: prescriptionDraft.fund,
            plannedTransports: prescriptionDraft.plannedTransports,
            completedTransports: prescription(id)?.completedTransports ?? 0,
            validityEnd: prescriptionDraft.validityEnd,
            mutual: prescriptionDraft.mutual,
            mutualMemberNumber: prescriptionDraft.mutualMemberNumber,
            insuranceNature: prescriptionDraft.insuranceNature,
            proofNature: prescriptionDraft.proofNature,
            exemptionCode: prescriptionDraft.exemptionCode,
            fundShare: prescriptionDraft.fundShare,
            mutualShare: prescriptionDraft.mutualShare,
            oldConvention: prescriptionDraft.oldConvention,
            prescriberAMNumber: prescriptionDraft.prescriberAMNumber,
            prescriberRPPSNumber: prescriptionDraft.prescriberRPPSNumber,
            prescriberStructure: prescriptionDraft.prescriberStructure,
            prescriberStructureIdentifierType: prescriptionDraft.prescriberStructureIdentifierType,
            prescriberStructureIdentifier: prescriptionDraft.prescriberStructureIdentifier,
            onlinePrescriptionNumber: prescriptionDraft.onlinePrescriptionNumber,
            prescriberLastName: prescriptionDraft.prescriberLastName,
            prescriberFirstName: prescriptionDraft.prescriberFirstName,
            prescriberID: prescriptionDraft.prescriberID,
            fundID: prescriptionDraft.fundID,
            mutualID: prescriptionDraft.mutualID
        )
        if let index = prescriptions.firstIndex(where: { $0.id == id }) { prescriptions[index] = item } else { prescriptions.insert(item, at: 0) }
        transportDraft.prescriptionID = id
        transportDraft.createNewPrescription = false
        return id
    }

    func evaluateConflicts() -> [PrototypeScheduleConflict] {
        conflicts = transports.compactMap { existing in
            guard existing.id != transportDraft.editingID,
                  existing.driver == transportDraft.driver || existing.vehicle == transportDraft.vehicle,
                  existing.departureDate < transportDraft.arrivalDate,
                  existing.arrivalDate > transportDraft.departureDate else { return nil }
            let patientName = patient(existing.patientID)?.displayName ?? "Patient"
            return PrototypeScheduleConflict(
                transportID: existing.id,
                title: "\(patientName) · \(existing.direction)",
                detail: "\(existing.departureDate.prototypeTime)–\(existing.arrivalDate.prototypeTime) · \(existing.driver) · \(existing.vehicle)"
            )
        }
        return conflicts
    }

    @discardableResult
    func saveTransport() -> UUID? {
        guard let patientID = transportDraft.patientID,
              let prescriptionID = transportDraft.prescriptionID else { return nil }
        let id = transportDraft.editingID ?? UUID()
        let item = PrototypeTransport(
            id: id,
            patientID: patientID,
            prescriptionID: prescriptionID,
            label: transportDraft.label.trimmed.isEmpty ? (prescription(prescriptionID)?.label ?? "Transport") : transportDraft.label,
            direction: transportDraft.direction,
            departureDate: transportDraft.departureDate,
            arrivalDate: transportDraft.arrivalDate,
            driver: transportDraft.driver,
            vehicle: transportDraft.vehicle,
            departureTitle: transportDraft.departureTitle,
            departureAddress: transportDraft.departureAddress,
            departurePostalCity: transportDraft.departurePostalCity,
            arrivalTitle: transportDraft.arrivalTitle,
            arrivalAddress: transportDraft.arrivalAddress,
            arrivalPostalCity: transportDraft.arrivalPostalCity,
            forfait: transportDraft.forfait,
            distance: Double(transportDraft.distance.replacingOccurrences(of: ",", with: ".")) ?? 0,
            passengerCount: transportDraft.passengerCount,
            toll: Double(transportDraft.toll.replacingOccurrences(of: ",", with: ".")) ?? 0,
            isTPMR: transportDraft.isTPMR,
            isSolo: transportDraft.isSolo,
            refusesShared: transportDraft.refusesShared,
            isSigned: transportDraft.editingID.flatMap { transport($0)?.isSigned } ?? false,
            amount: 15,
            departureINSEE: transportDraft.departureINSEE,
            departureFINESS: transportDraft.departureFINESS,
            arrivalINSEE: transportDraft.arrivalINSEE,
            arrivalFINESS: transportDraft.arrivalFINESS,
            majoration: transportDraft.majoration,
            soloOver30KM: transportDraft.soloOver30KM,
            sharedDiscountPercent: transportDraft.sharedDiscountPercent,
            vehicleRegistration: transportDraft.vehicleRegistration,
            adsNumber: transportDraft.adsNumber,
            emptyHospitalReturn: transportDraft.emptyHospitalReturn,
            kilometerRate: Double(transportDraft.kilometerRate.replacingOccurrences(of: ",", with: ".")) ?? 0,
            supplementDetails: transportDraft.hasSupplement ? transportDraft.supplementDetails : "",
            localSupplementCode: transportDraft.hasSupplement ? transportDraft.localSupplementCode : "Aucun",
            supplementAmount: transportDraft.hasSupplement
                ? Double(transportDraft.supplementAmount.replacingOccurrences(of: ",", with: ".")) ?? 0
                : 0,
            tollBadgeNumber: transportDraft.tollBadgeNumber,
            driverID: transportDraft.driverID,
            vehicleID: transportDraft.vehicleID,
            tariffID: transportDraft.tariffID
        )
        if let index = transports.firstIndex(where: { $0.id == id }) { transports[index] = item } else { transports.insert(item, at: 0) }
        feedback = "Transport enregistré pour \(patient(patientID)?.displayName ?? "le patient")."
        return id
    }

    func duplicateTransport(_ id: UUID) {
        guard var item = transport(id) else { return }
        item = PrototypeTransport(
            id: UUID(), patientID: item.patientID, prescriptionID: item.prescriptionID,
            label: item.label, direction: item.direction,
            departureDate: Calendar.current.date(byAdding: .day, value: 1, to: item.departureDate) ?? item.departureDate,
            arrivalDate: Calendar.current.date(byAdding: .day, value: 1, to: item.arrivalDate) ?? item.arrivalDate,
            driver: item.driver, vehicle: item.vehicle,
            departureTitle: item.departureTitle, departureAddress: item.departureAddress, departurePostalCity: item.departurePostalCity,
            arrivalTitle: item.arrivalTitle, arrivalAddress: item.arrivalAddress, arrivalPostalCity: item.arrivalPostalCity,
            forfait: item.forfait, distance: item.distance, passengerCount: item.passengerCount, toll: item.toll,
            isTPMR: item.isTPMR, isSolo: item.isSolo, refusesShared: item.refusesShared,
            isSigned: false, amount: item.amount,
            departureINSEE: item.departureINSEE, departureFINESS: item.departureFINESS,
            arrivalINSEE: item.arrivalINSEE, arrivalFINESS: item.arrivalFINESS,
            majoration: item.majoration, soloOver30KM: item.soloOver30KM,
            sharedDiscountPercent: item.sharedDiscountPercent,
            vehicleRegistration: item.vehicleRegistration, adsNumber: item.adsNumber,
            emptyHospitalReturn: item.emptyHospitalReturn, kilometerRate: item.kilometerRate,
            supplementDetails: item.supplementDetails, localSupplementCode: item.localSupplementCode,
            supplementAmount: item.supplementAmount,
            tollBadgeNumber: item.tollBadgeNumber,
            patientAttestationPlace: item.patientAttestationPlace,
            patientAttestationDate: item.patientAttestationDate,
            unableToSign: item.unableToSign,
            driverID: item.driverID,
            vehicleID: item.vehicleID,
            tariffID: item.tariffID
        )
        transports.insert(item, at: 0)
        feedback = "Transport dupliqué au lendemain."
    }

    func deleteTransport(_ id: UUID) {
        transports.removeAll { $0.id == id }
        feedback = "Transport supprimé de la démonstration."
    }

    func signTransport(
        _ id: UUID,
        place: String? = nil,
        date: Date = .now,
        unableToSign: Bool = false,
        refusesShared: Bool? = nil,
        attestationConfirmed: Bool = true,
        subrogationAuthorized: Bool = false,
        strokes: [[CGPoint]] = []
    ) {
        guard let index = transports.firstIndex(where: { $0.id == id }) else { return }
        transports[index].isSigned = true
        if let place { transports[index].patientAttestationPlace = place.trimmed }
        transports[index].patientAttestationDate = date
        transports[index].unableToSign = unableToSign
        if let refusesShared { transports[index].refusesShared = refusesShared }
        transports[index].attestationConfirmed = attestationConfirmed
        transports[index].subrogationAuthorized = subrogationAuthorized
        transports[index].patientSignature = PrototypeSignatureCapture(strokes: strokes)
        feedback = "Signature enregistrée."
    }

    func startPrescription(_ id: UUID? = nil) {
        loadPrescriptionDraft(id)
        activeFlow = .prescription(id: id)
    }

    func loadPrescriptionDraft(_ id: UUID?) {
        if let item = prescription(id) {
            prescriptionDraft = PrototypePrescriptionDraft(
                editingID: item.id, patientID: item.patientID, label: item.label, date: item.date,
                prescriber: item.prescriber, doctor: item.doctor, fund: item.fund,
                plannedTransports: item.plannedTransports, validityEnd: item.validityEnd,
                mutual: item.mutual, mutualMemberNumber: item.mutualMemberNumber,
                insuranceNature: item.insuranceNature, proofNature: item.proofNature,
                exemptionCode: item.exemptionCode, fundShare: item.fundShare,
                mutualShare: item.mutualShare, oldConvention: item.oldConvention,
                prescriberAMNumber: item.prescriberAMNumber,
                prescriberRPPSNumber: item.prescriberRPPSNumber,
                prescriberStructure: item.prescriberStructure,
                prescriberStructureIdentifierType: item.prescriberStructureIdentifierType,
                prescriberStructureIdentifier: item.prescriberStructureIdentifier,
                onlinePrescriptionNumber: item.onlinePrescriptionNumber,
                prescriberLastName: item.prescriberLastName,
                prescriberFirstName: item.prescriberFirstName,
                prescriberID: item.prescriberID,
                fundID: item.fundID,
                mutualID: item.mutualID
            )
        } else {
            prescriptionDraft = PrototypePrescriptionDraft(patientID: patients.first?.id ?? demoPatients.first?.id)
            selectPrescriber(referenceCatalog.prescribers.first?.id)
            selectFund(referenceCatalog.funds.first?.id)
        }
    }

    func prepareInvoice(for transportID: UUID? = nil) {
        let selectedTransport = transport(transportID)
        let prescriptionID = selectedTransport?.prescriptionID ?? prescriptions.first?.id
        let eligible = transports.filter { $0.prescriptionID == prescriptionID }
        invoiceDraft = PrototypeInvoiceDraft(
            date: .now,
            prescriptionID: prescriptionID,
            selectedTransportIDs: transportID.map { [$0] } ?? Set(eligible.prefix(1).map(\.id)),
            pecIntegrated: coverageDraft.isIntegrated,
            transmissionMode: companyB2Profile.transmissionMode
        )
        temporaryInvoiceID = nil
    }

    /// Ventilation strictement démonstrative destinée à valider l'interface.
    /// Le moteur réglementaire côté serveur remplacera cette fonction sans
    /// modifier la grille SwiftUI ni son contrat en centimes.
    func pricingPreview() -> [PrototypeB2PricingLine] {
        let selected = transports.filter { invoiceDraft.selectedTransportIDs.contains($0.id) }
        let totalCents = selected.reduce(0) {
            $0 + Int((($1.amount + $1.toll) * 100).rounded())
        }
        let tollCents = min(totalCents, selected.reduce(0) {
            $0 + Int(($1.toll * 100).rounded())
        })
        let supplementCents = min(max(0, totalCents - tollCents), selected.reduce(0) {
            $0 + Int(($1.supplementAmount * 100).rounded())
        })
        let configuredForfait = invoiceDraft.forfaitCode == "FX2"
            ? companyB2Profile.fx2Amount
            : companyB2Profile.fx1Amount
        let requestedForfaitCents = Self.decimalCents(configuredForfait) * selected.count
        let forfaitCents = min(max(0, totalCents - tollCents - supplementCents), requestedForfaitCents)
        let tpmrCents = 0 // Le barème officiel sera injecté par le backend.
        let kilometerCents = max(0, totalCents - forfaitCents - supplementCents - tollCents - tpmrCents)

        let bases: [PrototypeB2PricingCode: Int] = [
            .forfait: forfaitCents,
            .kilometer: kilometerCents,
            .supplement: supplementCents,
            .toll: tollCents,
            .tpmr: tpmrCents
        ]

        return PrototypeB2PricingCode.allCases.map { code in
            let base = bases[code, default: 0]
            let organisme = Int((Double(base) * Double(invoiceDraft.coverageRate) / 100).rounded())
            return PrototypeB2PricingLine(
                code: code,
                baseCents: base,
                organismeCents: organisme,
                insuredCents: base - organisme
            )
        }
    }

    private static func decimalCents(_ value: String) -> Int {
        let normalized = value.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
        return Int(((Double(normalized) ?? 0) * 100).rounded())
    }

    @discardableResult
    func createInvoice() -> UUID? {
        if let temporaryInvoiceID { return temporaryInvoiceID }
        guard let prescriptionID = invoiceDraft.prescriptionID,
              let prescription = prescription(prescriptionID),
              !invoiceDraft.selectedTransportIDs.isEmpty else { return nil }
        let selected = transports
            .filter { invoiceDraft.selectedTransportIDs.contains($0.id) }
            .sorted { $0.departureDate < $1.departureDate }
        let pricingLines = pricingPreview()
        let totalCents = pricingLines.reduce(0) { $0 + $1.baseCents }
        let insurerCents = pricingLines.reduce(0) { $0 + $1.organismeCents }
        let patientCents = pricingLines.reduce(0) { $0 + $1.insuredCents }
        let total = Double(totalCents) / 100
        let insurerShare = Double(insurerCents) / 100
        let patientShare = Double(patientCents) / 100
        let id = UUID()
        let invoice = PrototypeInvoice(
            id: id,
            number: String(format: "F-2026-%06d", nextInvoiceNumber),
            patientID: prescription.patientID,
            prescriptionID: prescriptionID,
            transportIDs: selected.map(\.id),
            date: invoiceDraft.date,
            total: total,
            balance: total,
            status: "À valider",
            rejected: false,
            pecIntegrated: invoiceDraft.pecIntegrated,
            copy: invoiceDraft.copy,
            transmissionMode: invoiceDraft.transmissionMode,
            forfaitCode: invoiceDraft.forfaitCode,
            coverageRate: invoiceDraft.coverageRate,
            insurerShare: insurerShare,
            patientShare: patientShare,
            advanceMode: invoiceDraft.advanceMode,
            directPayment: invoiceDraft.directPayment,
            subrogationAuthorized: invoiceDraft.subrogationAuthorized,
            carrierSignaturePlace: companyB2Profile.defaultSignaturePlace,
            pricingLines: pricingLines
        )
        nextInvoiceNumber += 1
        invoices.insert(invoice, at: 0)
        temporaryInvoiceID = id
        feedback = "Facture temporaire créée."
        return id
    }

    func startInvoice(_ id: UUID? = nil) {
        if id == nil { prepareInvoice() }
        activeFlow = .invoice(id: id)
    }

    func closeFlow() {
        activeFlow = nil
        conflicts = []
        pecAction = .idle
    }

    func clearPECCredentials() {
        pecAction = .idle
    }

    func loadTransportB2Draft(_ id: UUID) {
        guard let item = transport(id) else { return }
        transportB2Draft = PrototypeTransportB2Draft(
            transportID: item.id,
            departureDate: item.departureDate,
            arrivalDate: item.arrivalDate,
            departureAddress: item.departureAddress,
            arrivalAddress: item.arrivalAddress,
            departureINSEE: item.departureINSEE,
            departureFINESS: item.departureFINESS,
            arrivalINSEE: item.arrivalINSEE,
            arrivalFINESS: item.arrivalFINESS,
            majoration: item.majoration,
            soloOver30KM: item.soloOver30KM,
            sharedDiscountPercent: item.sharedDiscountPercent,
            driver: item.driver,
            vehicleRegistration: item.vehicleRegistration,
            adsNumber: item.adsNumber,
            emptyHospitalReturn: item.emptyHospitalReturn,
            kilometerRate: String(format: "%.2f", item.kilometerRate),
            distance: String(format: "%.1f", item.distance),
            passengerCount: item.passengerCount,
            supplementDetails: item.supplementDetails,
            localSupplementCode: item.localSupplementCode,
            supplementAmount: String(format: "%.2f", item.supplementAmount),
            tollBadgeNumber: item.tollBadgeNumber,
            tollAmount: String(format: "%.2f", item.toll),
            isTPMR: item.isTPMR,
            patientAttestationPlace: item.patientAttestationPlace,
            patientAttestationDate: item.patientAttestationDate,
            unableToSign: item.unableToSign
        )
    }

    @discardableResult
    func saveTransportB2Draft() -> Bool {
        guard let id = transportB2Draft.transportID,
              let index = transports.firstIndex(where: { $0.id == id }) else { return false }
        transports[index].departureDate = transportB2Draft.departureDate
        transports[index].arrivalDate = transportB2Draft.arrivalDate
        transports[index].departureAddress = transportB2Draft.departureAddress.trimmed
        transports[index].arrivalAddress = transportB2Draft.arrivalAddress.trimmed
        transports[index].departureINSEE = transportB2Draft.departureINSEE.trimmed
        transports[index].departureFINESS = transportB2Draft.departureFINESS.trimmed
        transports[index].arrivalINSEE = transportB2Draft.arrivalINSEE.trimmed
        transports[index].arrivalFINESS = transportB2Draft.arrivalFINESS.trimmed
        transports[index].majoration = transportB2Draft.majoration
        transports[index].soloOver30KM = transportB2Draft.soloOver30KM
        transports[index].sharedDiscountPercent = transportB2Draft.sharedDiscountPercent
        transports[index].driver = transportB2Draft.driver.trimmed
        transports[index].vehicleRegistration = transportB2Draft.vehicleRegistration.trimmed
        transports[index].adsNumber = transportB2Draft.adsNumber.trimmed
        transports[index].emptyHospitalReturn = transportB2Draft.emptyHospitalReturn
        transports[index].kilometerRate = Double(transportB2Draft.kilometerRate.replacingOccurrences(of: ",", with: ".")) ?? 0
        transports[index].distance = Double(transportB2Draft.distance.replacingOccurrences(of: ",", with: ".")) ?? 0
        transports[index].passengerCount = transportB2Draft.passengerCount
        transports[index].supplementDetails = transportB2Draft.supplementDetails.trimmed
        transports[index].localSupplementCode = transportB2Draft.localSupplementCode
        transports[index].supplementAmount = Double(transportB2Draft.supplementAmount.replacingOccurrences(of: ",", with: ".")) ?? 0
        transports[index].tollBadgeNumber = transportB2Draft.tollBadgeNumber.trimmed
        transports[index].toll = Double(transportB2Draft.tollAmount.replacingOccurrences(of: ",", with: ".")) ?? 0
        transports[index].isTPMR = transportB2Draft.isTPMR
        transports[index].patientAttestationPlace = transportB2Draft.patientAttestationPlace.trimmed
        transports[index].patientAttestationDate = transportB2Draft.patientAttestationDate
        transports[index].unableToSign = transportB2Draft.unableToSign
        feedback = "Données B2 du transport enregistrées dans la session."
        return true
    }

    func signCarrierInvoice(_ id: UUID, place: String, date: Date, strokes: [[CGPoint]]) {
        guard let index = invoices.firstIndex(where: { $0.id == id }) else { return }
        invoices[index].carrierSigned = true
        invoices[index].carrierSignaturePlace = place.trimmed
        invoices[index].carrierSignatureDate = date
        invoices[index].carrierSignature = PrototypeSignatureCapture(strokes: strokes)
        feedback = "Signature du transporteur enregistrée."
    }

    func b2Issues(for invoiceID: UUID) -> [PrototypeB2Issue] {
        guard let invoice = invoice(invoiceID) else { return [] }
        var issues: [PrototypeB2Issue] = []

        func add(
            _ id: String,
            module: PrototypeB2IssueModule,
            fieldKey: String,
            title: String,
            detail: String,
            target: PrototypeB2IssueTarget
        ) {
            issues.append(.init(
                id: id,
                module: module,
                fieldKey: fieldKey,
                title: title,
                detail: detail,
                target: target
            ))
        }

        if companyB2Profile.companyName.trimmed.isEmpty || companyB2Profile.address.trimmed.isEmpty {
            add("company.identity", module: .company, fieldKey: "company.identity", title: "Identité du transporteur incomplète", detail: "Renseignez la raison sociale et l’adresse de facturation.", target: .company)
        }
        if companyB2Profile.billingIdentifier.trimmed.isEmpty {
            add("company.am_number", module: .company, fieldKey: "company.am_number", title: "Numéro AM manquant", detail: "Ajoutez l’identifiant de facturation repris sur la facture et l’annexe.", target: .company)
        }
        if companyB2Profile.defaultSignaturePlace.trimmed.isEmpty {
            add("company.signature_place", module: .company, fieldKey: "company.signature_place", title: "Lieu de signature manquant", detail: "Définissez le lieu proposé lors de la signature de chaque facture.", target: .company)
        }
        if invoice.annexSheetCount > 0 && !companyB2Profile.hasConfiguredStamp {
            add("company.stamp", module: .company, fieldKey: "company.stamp", title: "Cachet de société manquant", detail: "L’annexe 606b réserve une zone au cachet de l’entreprise.", target: .company)
        }

        if let patient = patient(invoice.patientID) {
            let details = b2PatientDetails(for: patient.id)
            let paymentCenter = details.paymentCenterName.trimmed.isEmpty ? patient.paymentCenter : details.paymentCenterName
            let effectiveNIR = details.beneficiaryNIR.trimmed.isEmpty ? patient.nir : details.beneficiaryNIR
            let effectiveBirthDate = details.beneficiaryBirthDate ?? patient.birthDate
            if effectiveNIR == nil {
                add("patient.nir", module: .patient, fieldKey: "patient.nir", title: "NIR du bénéficiaire manquant", detail: "Complétez le numéro d’immatriculation de la personne transportée.", target: .patient(patient.id))
            }
            if effectiveBirthDate == nil {
                add("patient.birth_date", module: .patient, fieldKey: "patient.birth_date", title: "Date de naissance manquante", detail: "La date de naissance du bénéficiaire est obligatoire sur le 606b.", target: .patient(patient.id))
            }
            if paymentCenter.trimmed.isEmpty || details.paymentCenterNumber.trimmed.isEmpty {
                add("patient.payment_center", module: .patient, fieldKey: "patient.payment_center", title: "Centre payeur incomplet", detail: "Renseignez le nom et le numéro du centre de paiement ou de la section mutualiste.", target: .patient(patient.id))
            }
            if details.hasDifferentInsured && details.insuredLastName.trimmed.isEmpty {
                add("insured.identity", module: .patient, fieldKey: "insured.identity", title: "Identité de l’assuré manquante", detail: "Renseignez le nom de l’assuré lorsque le bénéficiaire est une autre personne.", target: .patient(patient.id))
            }
            if details.hasDifferentInsured && details.insuredNIR.trimmed.isEmpty {
                add("insured.nir", module: .patient, fieldKey: "insured.nir", title: "NIR de l’assuré manquant", detail: "Complétez le numéro d’immatriculation de l’assuré.", target: .patient(patient.id))
            }
        }

        if let prescription = prescription(invoice.prescriptionID) {
            if prescription.prescriberLastName.trimmed.isEmpty || prescription.prescriberFirstName.trimmed.isEmpty {
                add("prescription.prescriber", module: .prescription, fieldKey: "prescription.prescriber", title: "Identité du prescripteur incomplète", detail: "Renseignez séparément le nom et le prénom du prescripteur.", target: .prescription(invoice.prescriptionID))
            }
            if prescription.prescriberAMNumber.trimmed.isEmpty || prescription.prescriberRPPSNumber.trimmed.isEmpty {
                add("prescription.identifiers", module: .prescription, fieldKey: "prescription.identifiers", title: "Identifiants du prescripteur manquants", detail: "Les numéros AM et RPPS sont requis.", target: .prescription(invoice.prescriptionID))
            }
            if prescription.prescriberStructure.trimmed.isEmpty || prescription.prescriberStructureIdentifier.trimmed.isEmpty {
                add("prescription.structure", module: .prescription, fieldKey: "prescription.structure", title: "Structure prescriptrice incomplète", detail: "Renseignez sa raison sociale, le type et la valeur de son identifiant.", target: .prescription(invoice.prescriptionID))
            }
        }

        for transportID in invoice.transportIDs {
            guard let item = transport(transportID) else { continue }
            if item.departureDate >= item.arrivalDate {
                add("transport.\(transportID).schedule", module: .transport, fieldKey: "transport.schedule", title: "Horaires incohérents", detail: "L’arrivée doit être postérieure au départ.", target: .transport(transportID))
            }
            if item.departureAddress.trimmed.isEmpty || item.arrivalAddress.trimmed.isEmpty || item.departureINSEE.trimmed.isEmpty || item.arrivalINSEE.trimmed.isEmpty {
                add("transport.\(transportID).places", module: .transport, fieldKey: "transport.places", title: "Lieux du transport incomplets", detail: "Vérifiez les adresses et codes INSEE de départ et d’arrivée.", target: .transport(transportID))
            }
            if item.driver.trimmed.isEmpty || item.vehicleRegistration.trimmed.isEmpty || item.adsNumber.trimmed.isEmpty {
                add("transport.\(transportID).vehicle", module: .transport, fieldKey: "transport.vehicle", title: "Conducteur ou véhicule incomplet", detail: "Renseignez le conducteur, l’immatriculation et le numéro ADS.", target: .transport(transportID))
            }
            if item.distance <= 0 || item.passengerCount <= 0 || item.kilometerRate <= 0 {
                add("transport.\(transportID).pricing", module: .transport, fieldKey: "transport.pricing_inputs", title: "Données tarifaires du trajet incomplètes", detail: "La distance, le nombre de voyageurs et le tarif kilométrique doivent être positifs.", target: .transport(transportID))
            }
            if item.localSupplementCode != "Aucun" && (item.supplementDetails.trimmed.isEmpty || item.supplementAmount <= 0) {
                add("transport.\(transportID).supplement", module: .transport, fieldKey: "transport.local_supplement", title: "Supplément local incomplet", detail: "Complétez le code, le détail et le montant du supplément.", target: .transport(transportID))
            }
            if !item.isSigned || !item.attestationConfirmed || (item.patientSignature.isEmpty && !item.unableToSign) {
                add("signature.\(transportID).patient", module: .signatures, fieldKey: "transport.patient_attestation", title: "Attestation patient manquante", detail: "Confirmez l’attestation et recueillez la signature, ou indiquez l’impossibilité de signer.", target: .patientSignature(transportID))
            }
        }

        if invoice.pricingLines.isEmpty || invoice.pricingLines.contains(where: { !$0.isBalanced }) {
            add("invoice.pricing", module: .pricing, fieldKey: "invoice.pricing_lines", title: "Ventilation tarifaire incomplète", detail: "Les cinq lignes doivent être présentes et chaque base doit égaler la somme des parts.", target: .invoicePricing(invoiceID))
        }

        if !invoice.carrierSigned || invoice.carrierSignature.isEmpty {
            add("invoice.carrier_signature", module: .signatures, fieldKey: "invoice.carrier_signature", title: "Signature du transporteur manquante", detail: "Le transporteur doit signer manuellement cette facture avant validation.", target: .carrierSignature(invoiceID))
        }
        return issues
    }

    func recalculatePricing(for invoiceID: UUID) {
        guard let index = invoices.firstIndex(where: { $0.id == invoiceID }) else { return }
        let invoice = invoices[index]
        invoiceDraft = PrototypeInvoiceDraft(
            date: invoice.date,
            prescriptionID: invoice.prescriptionID,
            selectedTransportIDs: Set(invoice.transportIDs),
            pecIntegrated: invoice.pecIntegrated,
            copy: invoice.copy,
            transmissionMode: invoice.transmissionMode,
            forfaitCode: invoice.forfaitCode,
            coverageRate: invoice.coverageRate,
            advanceMode: invoice.advanceMode,
            directPayment: invoice.directPayment,
            subrogationAuthorized: invoice.subrogationAuthorized
        )
        let lines = pricingPreview()
        invoices[index].pricingLines = lines
        invoices[index].total = Double(lines.reduce(0) { $0 + $1.baseCents }) / 100
        invoices[index].insurerShare = Double(lines.reduce(0) { $0 + $1.organismeCents }) / 100
        invoices[index].patientShare = Double(lines.reduce(0) { $0 + $1.insuredCents }) / 100
        feedback = "Ventilation de démonstration recalculée."
    }

    @discardableResult
    func finalizeInvoice(_ id: UUID) -> Bool {
        guard b2Issues(for: id).isEmpty,
              let index = invoices.firstIndex(where: { $0.id == id }) else { return false }
        invoices[index].status = "Validée"
        invoices[index].balance = invoices[index].patientShare
        feedback = "Facture validée."
        return true
    }

    /// Fige la facture côté serveur et produit le document opposable.
    ///
    /// L'ordre est imposé par ce que le serveur exige : les signatures d'abord,
    /// car `b2_invoice_readiness` refuse de valider sans la signature du
    /// transporteur, et `validate_invoice` refuse tant qu'il reste une erreur.
    /// Le document ne se produit qu'après le figement — c'est ce qui garantit
    /// qu'il porte l'instantané et non les données courantes.
    @discardableResult
    func validateAndProduceDocument(_ id: UUID) async -> Bool {
        guard let documentRepository, let signatureRepository,
              let serverID = serverInvoiceIDs[id], let invoice = invoice(id) else {
            documentState = .failure("Préparez d’abord l’aperçu de la facture.")
            return false
        }

        documentState = .loading
        do {
            // --- Attestation de chaque transport ------------------------------
            // Elle est recueillie à la FIN de chaque transport : l'apposer d'un
            // seul geste pour des trajets effectués des jours différents
            // reviendrait à attester à la place du patient.
            for local in invoice.transportIDs.compactMap({ transport($0) }) {
                var assetID: UUID?
                if !local.patientSignature.isEmpty {
                    assetID = try await signatureRepository.register(
                        kind: .patientAttestation, strokes: local.patientSignature.points).id
                }
                try await signatureRepository.attest(
                    transportID: local.id,
                    place: local.patientAttestationPlace,
                    on: local.patientAttestationDate,
                    assetID: assetID,
                    signatureImpossible: local.unableToSign,
                    sharedTransportRefused: local.refusesShared)
            }

            // --- Signature MANUELLE du transporteur ---------------------------
            // Propre à cette facture. Le cachet permanent de la société ne la
            // remplace jamais : ce sont deux actifs distincts.
            guard !invoice.carrierSignature.isEmpty else {
                documentState = .failure(
                    "La signature du transporteur doit être tracée pour cette facture.")
                return false
            }
            let carrier = try await signatureRepository.register(
                kind: .carrierSignature, strokes: invoice.carrierSignature.points)
            try await signatureRepository.signAsCarrier(
                invoiceID: serverID, assetID: carrier.id,
                place: invoice.carrierSignaturePlace)

            // --- Figement puis document ---------------------------------------
            let document = try await documentRepository.produce(invoiceID: serverID)
            // Le document conservé est celui que `produce` a déposé. On le
            // reconstruit ici pour l'AFFICHER, à partir du même instantané :
            // le rendu étant reproductible, l'aperçu montre bien ce qui a été
            // stocké, sans redescendre le fichier.
            let frozen = try await documentRepository.snapshot(invoiceID: serverID)
            renderedInvoicePDF = try B2FormRenderer().render(frozen).pdf

            if let index = invoices.firstIndex(where: { $0.id == id }) {
                invoices[index].status = "Validée"
                invoices[index].balance = invoices[index].patientShare
            }
            documentState = .idle
            feedback = "Facture validée — document de \(document.pageCount) page(s) conservé."
            return true
        } catch {
            documentState = .failure(message(for: error))
            return false
        }
    }

    // MARK: - Document 606b

    /// Matérialise la facture sur le serveur, puis en rend le PDF rempli.
    ///
    /// C'est le chaînon qui manquait. La saisie restait en mémoire de
    /// l'appareil : le moteur, qui ne lit qu'un instantané SERVEUR, n'avait
    /// rien à remplir et l'aperçu affichait le fond vierge.
    ///
    /// L'ordre compte, et il est imposé par la répartition des responsabilités :
    /// l'appareil envoie ce qu'il a OBSERVÉ — distances, horaires, péage — le
    /// serveur en déduit ce qui se CALCULE — les cinq lignes du barème — et
    /// c'est ce qu'il rend qui remplit le formulaire.
    func prepareDocument(_ id: UUID) async {
        guard let draftRepository, let documentRepository else {
            documentState = .failure("La facturation serveur n’est pas configurée sur cet appareil.")
            return
        }
        guard let invoice = invoice(id) else { return }
        guard let beneficiaryID = serverPatientID(for: invoice.patientID) else {
            documentState = .failure(
                "Le bénéficiaire n’a pas encore de fiche serveur : ouvrez la rubrique Patients et enregistrez-la.")
            return
        }

        documentState = .loading
        do {
            let payload = PrototypeB2DraftAdapter.payload(
                invoiceID: serverInvoiceIDs[id],
                beneficiaryID: beneficiaryID,
                invoice: invoice,
                details: b2PatientDetails(for: invoice.patientID),
                prescription: prescription(invoice.prescriptionID),
                transports: invoice.transportIDs.compactMap { transport($0) },
                company: companyB2Profile
            )

            let serverInvoice = try await draftRepository.materialise(payload)
            serverInvoiceIDs[id] = serverInvoice.id

            let snapshot = try await documentRepository.snapshot(invoiceID: serverInvoice.id)
            renderedInvoicePDF = try B2FormRenderer().render(snapshot).pdf

            // La ventilation affichée cesse d'être la démonstration locale :
            // ce sont les lignes du barème conventionnel, calculées par le
            // serveur, qui s'impriment et qui s'affichent.
            if let index = invoices.firstIndex(where: { $0.id == id }) {
                invoices[index].pricingLines = snapshot.lines.map {
                    PrototypeB2PricingLine(
                        code: PrototypeB2PricingCode(rawValue: $0.code.uppercased())
                            ?? PrototypeB2PricingCode.forfait,
                        baseCents: $0.baseCents,
                        organismeCents: $0.organismeCents,
                        insuredCents: $0.insuredCents)
                }
                invoices[index].total = Double(snapshot.totals.baseCents) / 100
                invoices[index].insurerShare = Double(snapshot.totals.organismeCents) / 100
                invoices[index].patientShare = Double(snapshot.totals.insuredCents) / 100
            }
            documentState = .idle
        } catch {
            // L'échec est DIT. Laisser le fond vierge sans explication ferait
            // croire à un formulaire vide plutôt qu'à une facture non préparée.
            renderedInvoicePDF = nil
            documentState = .failure(message(for: error))
        }
    }

    /// L'identifiant serveur du bénéficiaire, quand sa fiche existe.
    ///
    /// Le parcours travaille sur des patients de démonstration en mémoire ; la
    /// rubrique Patients, elle, est branchée. Le rapprochement se fait sur
    /// l'identifiant lorsque la fiche vient déjà du serveur.
    private func serverPatientID(for localID: UUID) -> UUID? {
        if patients.contains(where: { $0.id == localID }) { return localID }
        guard let local = patient(localID) else { return nil }
        return patients.first {
            $0.lastName.caseInsensitiveCompare(local.lastName) == .orderedSame
                && $0.firstName.caseInsensitiveCompare(local.firstName) == .orderedSame
        }?.id
    }

    /// Graphe de démonstration en mémoire.
    ///
    /// Les identités sont FICTIVES et alignées sur celles de `supabase/seed.sql`,
    /// pour que la démonstration reste cohérente d'une rubrique à l'autre.
    /// `SOURCE_REFERENCES.md` interdit de recopier dans le code les noms et
    /// identifiants figurant dans la vidéo : les fiches d'origine, qui en
    /// venaient, ont été remplacées.
    ///
    /// Les NIR portent un mois de naissance « 99 », qui n'existe pas : ils
    /// passent le contrôle de forme tout en étant impossibles à confondre avec
    /// le numéro d'une personne réelle.
    private static func seedData() -> (patients: [PatientRecord], prescriptions: [PrototypePrescription], transports: [PrototypeTransport], invoices: [PrototypeInvoice]) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let date = calendar.date(byAdding: .day, value: day, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
        }
        let claire = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let jean = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
        let sofia = UUID(uuidString: "10000000-0000-0000-0000-000000000003")!
        let demoCompany = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let patients = [
            PatientRecord(id: claire, companyID: demoCompany, firstName: "Claire", lastName: "Martin",
                          nir: "2999999000000", birthDate: at(-12775, 0),
                          phone: "06 11 22 33 44", city: "Paris 15e",
                          paymentCenter: "CPAM de Paris", status: .complet),
            PatientRecord(id: jean, companyID: demoCompany, firstName: "Jean", lastName: "Dupont",
                          nir: "1999999000000", birthDate: at(-17100, 0),
                          phone: "06 22 33 44 55", city: "Boulogne-Billancourt",
                          paymentCenter: "CPAM des Hauts-de-Seine", status: .aVerifier),
            PatientRecord(id: sofia, companyID: demoCompany, firstName: "Sofia", lastName: "Bernard",
                          nir: nil, birthDate: at(-14600, 0),
                          phone: "06 33 44 55 66", city: "Issy-les-Moulineaux",
                          paymentCenter: "CPAM des Hauts-de-Seine", status: .incomplet)
        ]
        let p1 = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
        let p2 = UUID(uuidString: "20000000-0000-0000-0000-000000000002")!
        let prescriptions = [
            PrototypePrescription(id: p1, patientID: claire, label: "MARTIN — série du mois", date: at(-36, 9), prescriber: "CENTRE HOSPITALIER", doctor: "Dr Hélène Roussel", fund: "CPAM 78 VERSAILLES", plannedTransports: 20, completedTransports: 3, validityEnd: nil, mutual: "", mutualMemberNumber: "", insuranceNature: "10 - Maladie", proofNature: "2 - Carte d’assuré social", exemptionCode: "4 - Soins conformes au protocole", fundShare: 100, mutualShare: 0, oldConvention: false),
            PrototypePrescription(id: p2, patientID: jean, label: "DUPONT — série du mois", date: at(-16, 10), prescriber: "CENTRE DE SANTÉ BASTILLE", doctor: "Dr Antoine Marchand", fund: "CPAM 78 VERSAILLES", plannedTransports: 12, completedTransports: 4, validityEnd: at(30, 0), mutual: "MGEN", mutualMemberNumber: "MGEN-0042", insuranceNature: "10 - Maladie", proofNature: "4 - Carte Vitale", exemptionCode: "0 - Pas d’exonération", fundShare: 100, mutualShare: 0, oldConvention: false)
        ]
        let people = [claire, jean, sofia, jean, claire, sofia, jean, claire]
        let hours = [(8, 0), (9, 10), (10, 20), (11, 30), (13, 15), (14, 21), (15, 0), (16, 15)]
        var transports = zip(people, hours).enumerated().map { index, tuple in
            let (patientID, time) = tuple
            let start = at(0, time.0, time.1)
            return PrototypeTransport(
                id: UUID(), patientID: patientID, prescriptionID: patientID == jean ? p2 : p1,
                label: index.isMultiple(of: 2) ? "Consultation" : "Hospitalisation",
                direction: index.isMultiple(of: 2) ? "Aller" : "Retour",
                departureDate: start, arrivalDate: calendar.date(byAdding: .minute, value: 30, to: start) ?? start,
                driver: index < 5 ? "HABBANI SOULEIMANE" : "MARTIN CAMILLE",
                vehicle: index < 6 ? "TESLA Y GM894LH" : "VSL 208 TS",
                departureTitle: index.isMultiple(of: 2) ? "Domicile" : "Hôpital de Rambouillet",
                departureAddress: index.isMultiple(of: 2) ? "17a rue du muguet" : "5 rue Pierre et Marie Curie",
                departurePostalCity: "78120 - RAMBOUILLET",
                arrivalTitle: index.isMultiple(of: 2) ? "Hôpital de Rambouillet" : "Domicile",
                arrivalAddress: index.isMultiple(of: 2) ? "5 rue Pierre et Marie Curie" : "17a rue du muguet",
                arrivalPostalCity: "78120 - RAMBOUILLET",
                forfait: "FX1 - Prise en charge et accompagnement", distance: 3, passengerCount: 1, toll: 0,
                isTPMR: false, isSolo: true, refusesShared: false,
                isSigned: index < 2, amount: 15
            )
        }
        for offset in 1...3 {
            let start = at(offset, 9 + offset, 0)
            transports.append(PrototypeTransport(
                id: UUID(), patientID: people[offset], prescriptionID: p1, label: "Transport à venir", direction: "Aller",
                departureDate: start, arrivalDate: calendar.date(byAdding: .minute, value: 30, to: start) ?? start,
                driver: "MARTIN CAMILLE", vehicle: "VSL 208 TS", departureTitle: "Domicile", departureAddress: "8 avenue de Paris",
                departurePostalCity: "78000 - VERSAILLES", arrivalTitle: "Centre médical", arrivalAddress: "12 rue Pasteur",
                arrivalPostalCity: "78000 - VERSAILLES", forfait: "FX1 - Prise en charge et accompagnement", distance: 8,
                passengerCount: 1, toll: 0, isTPMR: false, isSolo: true, refusesShared: false, isSigned: false, amount: 24
            ))
        }
        let invoices = [
            PrototypeInvoice(id: UUID(), number: "F-2026-000179", patientID: jean, prescriptionID: p2, transportIDs: [], date: at(-7, 0), total: 621.24, balance: 621.24, status: "Télétransmise", rejected: false, pecIntegrated: true),
            PrototypeInvoice(id: UUID(), number: "F-2026-000178", patientID: sofia, prescriptionID: p1, transportIDs: [], date: at(-7, 0), total: 232.43, balance: 104.59, status: "Télétransmise", rejected: false, pecIntegrated: true),
            PrototypeInvoice(id: UUID(), number: "F-2026-000170", patientID: claire, prescriptionID: p1, transportIDs: [], date: at(-7, 0), total: 182.51, balance: 182.51, status: "Rejetée", rejected: true, pecIntegrated: false)
        ]
        return (patients, prescriptions, transports, invoices)
    }
}

extension Date {
    var prototypeTime: String {
        formatted(.dateTime.hour().minute().locale(Locale(identifier: "fr_FR")))
    }

    var prototypeDay: String {
        formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))
    }
}
