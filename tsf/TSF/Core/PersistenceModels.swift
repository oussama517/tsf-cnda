import Foundation
import SwiftData

@Model
final class UserAccount {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var normalizedEmail: String
    var username: String?
    var firstName: String
    var lastName: String
    var phone: String
    var credentialKey: String
    var companyID: UUID
    var createdAt: Date

    init(id: UUID = UUID(),
         normalizedEmail: String,
         username: String? = nil,
         firstName: String,
         lastName: String,
         phone: String,
         credentialKey: String = UUID().uuidString,
         companyID: UUID,
         createdAt: Date = .now) {
        self.id = id
        self.normalizedEmail = normalizedEmail
        self.username = username
        self.firstName = firstName
        self.lastName = lastName
        self.phone = phone
        self.credentialKey = credentialKey
        self.companyID = companyID
        self.createdAt = createdAt
    }
}

@Model
final class Company {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var siret: String
    var name: String
    var address: String
    var postalCode: String
    var city: String
    var activitiesCSV: String

    init(id: UUID = UUID(),
         siret: String,
         name: String,
         address: String,
         postalCode: String,
         city: String,
         activities: [String]) {
        self.id = id
        self.siret = siret
        self.name = name
        self.address = address
        self.postalCode = postalCode
        self.city = city
        self.activitiesCSV = activities.sorted().joined(separator: ",")
    }

    var activities: [String] {
        activitiesCSV.split(separator: ",").map(String.init)
    }
}

/// Cache local d'un bénéficiaire, et modèle du mode hors ligne.
///
/// Les colonnes du 606b sont ajoutées avec une valeur par défaut, jamais en
/// remplacement : SwiftData migre alors la base existante sans intervention, et
/// une fiche créée par la version précédente reste lisible. `recordStatus`
/// conserve son type `String` pour la même raison — les fiches déjà
/// enregistrées portent des libellés français, que `PatientRecordStatus` sait
/// relire.
@Model
final class Patient {
    @Attribute(.unique) var id: UUID
    var companyID: UUID
    var firstName: String
    var lastName: String
    var phone: String
    var city: String
    var recordStatus: String
    var birthName: String = ""
    /// Normalisé, sans séparateur. Le contrôle de forme et de clé appartient à
    /// `NIR` ; ce modèle ne fait que conserver ce qui a été validé.
    var nir: String?
    var birthDate: Date?
    var paymentCenter: String = ""
    var mutualSection: String = ""
    var insuredID: UUID?
    var thirdPartyAccident: Bool = false
    var thirdPartyAccidentOn: Date?

    init(id: UUID = UUID(), companyID: UUID, firstName: String, lastName: String,
         phone: String, city: String, recordStatus: String) {
        self.id = id
        self.companyID = companyID
        self.firstName = firstName
        self.lastName = lastName
        self.phone = phone
        self.city = city
        self.recordStatus = recordStatus
    }

    convenience init(_ record: PatientRecord) {
        self.init(id: record.id, companyID: record.companyID,
                  firstName: record.firstName, lastName: record.lastName,
                  phone: record.phone, city: record.city,
                  recordStatus: record.status.rawValue)
        apply(record)
    }

    /// `id` et `companyID` sont volontairement exclus : ils identifient la
    /// ligne, ils ne se mettent pas à jour.
    func apply(_ record: PatientRecord) {
        firstName = record.firstName
        lastName = record.lastName
        phone = record.phone
        city = record.city
        recordStatus = record.status.rawValue
        birthName = record.birthName
        nir = record.nir
        birthDate = record.birthDate
        paymentCenter = record.paymentCenter
        mutualSection = record.mutualSection
        insuredID = record.insuredID
        thirdPartyAccident = record.thirdPartyAccident
        thirdPartyAccidentOn = record.thirdPartyAccidentOn
    }

    var record: PatientRecord {
        PatientRecord(
            id: id, companyID: companyID, firstName: firstName, lastName: lastName,
            birthName: birthName, nir: nir, birthDate: birthDate,
            phone: phone, city: city,
            paymentCenter: paymentCenter, mutualSection: mutualSection,
            status: PatientRecordStatus.fromStoredValue(recordStatus),
            insuredID: insuredID,
            thirdPartyAccident: thirdPartyAccident,
            thirdPartyAccidentOn: thirdPartyAccidentOn
        )
    }
}

@Model
final class TransportJob {
    @Attribute(.unique) var id: UUID
    var companyID: UUID
    var patientName: String
    var destination: String
    var scheduledAt: Date
    var status: String
    var prescriptionNumber: String?
    var prescriptionStatus: String?
    var sharedGroup: String?

    init(id: UUID = UUID(), companyID: UUID, patientName: String, destination: String,
         scheduledAt: Date, status: String, prescriptionNumber: String? = nil,
         prescriptionStatus: String? = nil, sharedGroup: String? = nil) {
        self.id = id
        self.companyID = companyID
        self.patientName = patientName
        self.destination = destination
        self.scheduledAt = scheduledAt
        self.status = status
        self.prescriptionNumber = prescriptionNumber
        self.prescriptionStatus = prescriptionStatus
        self.sharedGroup = sharedGroup
    }
}

@Model
final class Invoice {
    @Attribute(.unique) var id: UUID
    var companyID: UUID
    var number: String
    var title: String
    var amount: Double
    var status: String
    var isFree: Bool
    var issuedAt: Date

    init(id: UUID = UUID(), companyID: UUID, number: String, title: String,
         amount: Double, status: String, isFree: Bool = false, issuedAt: Date = .now) {
        self.id = id
        self.companyID = companyID
        self.number = number
        self.title = title
        self.amount = amount
        self.status = status
        self.isFree = isFree
        self.issuedAt = issuedAt
    }
}

@Model
final class TransmissionBatch {
    @Attribute(.unique) var id: UUID
    var companyID: UUID
    var number: String
    var invoiceCount: Int
    var amount: Double
    var status: String

    init(id: UUID = UUID(), companyID: UUID, number: String, invoiceCount: Int,
         amount: Double, status: String) {
        self.id = id
        self.companyID = companyID
        self.number = number
        self.invoiceCount = invoiceCount
        self.amount = amount
        self.status = status
    }
}

@Model
final class NoemieReturn {
    @Attribute(.unique) var id: UUID
    var companyID: UUID
    var number: String
    var reference: String
    var status: String

    init(id: UUID = UUID(), companyID: UUID, number: String, reference: String, status: String) {
        self.id = id
        self.companyID = companyID
        self.number = number
        self.reference = reference
        self.status = status
    }
}

struct AccountSnapshot: Equatable {
    let id: UUID
    let companyID: UUID
    let email: String
    let firstName: String
    let lastName: String
}

struct DashboardSummary: Equatable {
    var transportsToday = 0
    var upcoming = 0
    var toInvoice = 0
    var rejectedInvoices = 0
}

struct SectionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let status: String
}

