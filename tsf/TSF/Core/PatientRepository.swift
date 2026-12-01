import Foundation
import SwiftData
import Supabase

/// D'où vient la liste affichée.
///
/// L'application doit pouvoir le dire : montrer des fiches périmées sans le
/// signaler est pire que ne rien montrer, parce que l'utilisateur agirait
/// dessus en croyant les données fraîches.
enum PatientListSource: Equatable, Sendable {
    case server
    case cache
}

struct PatientList: Equatable, Sendable {
    var records: [PatientRecord]
    var source: PatientListSource

    static let empty = PatientList(records: [], source: .cache)
}

enum PatientRepositoryError: LocalizedError, Equatable {
    /// Serveur injoignable et aucun cache exploitable.
    case unavailable
    /// Le serveur refuse la suppression : le patient porte des transports.
    /// La contrainte `on delete restrict` est volontaire — supprimer la fiche
    /// rendrait ses factures inexplicables.
    case referencedByTransports

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Les patients n’ont pas pu être chargés et aucune copie locale n’est disponible."
        case .referencedByTransports:
            "Ce patient a des transports enregistrés. Supprimez-les d’abord, ou marquez la fiche comme incomplète."
        }
    }
}

/// Accès aux fiches patients, vu par l'application.
///
/// Aucune vue ne connaît Supabase : elle ne voit que ce protocole. C'est la
/// condition posée par la passation — « brancher les 13 rubriques sans accès
/// direct à Supabase depuis les vues ».
@MainActor
protocol PatientRepository {
    func patients(companyID: UUID) async throws -> PatientList
    func save(_ patient: PatientRecord) async throws -> PatientRecord
    func delete(id: UUID, companyID: UUID) async throws
}

// MARK: - Échange avec Supabase

/// Les dates `date` de PostgreSQL voyagent en `yyyy-MM-dd`.
///
/// Elles sont décodées comme du texte plutôt que confiées à une stratégie de
/// `JSONDecoder` : le SDK partage son décodeur avec les DTO d'authentification,
/// dont les horodatages sont des `timestamptz`. Une stratégie unique ne peut pas
/// convenir aux deux, et la changer casserait la couche existante.
enum PostgresDay {
    static let formatter: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(secondsFromGMT: 0)
        value.dateFormat = "yyyy-MM-dd"
        return value
    }()

    static func date(from text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        return formatter.date(from: text)
    }

    static func text(from date: Date?) -> String? {
        guard let date else { return nil }
        return formatter.string(from: date)
    }
}

struct PatientDTO: Codable, Equatable {
    let id: UUID
    let companyID: UUID
    let firstName: String
    let lastName: String
    let birthName: String
    let nir: String?
    let birthDate: String?
    let phone: String
    let city: String
    let paymentCenter: String
    let mutualSection: String
    let recordStatus: String
    let insuredID: UUID?
    let thirdPartyAccident: Bool
    let thirdPartyAccidentOn: String?

    enum CodingKeys: String, CodingKey {
        case id, nir, phone, city
        case companyID = "company_id"
        case firstName = "first_name"
        case lastName = "last_name"
        case birthName = "birth_name"
        case birthDate = "birth_date"
        case paymentCenter = "payment_center"
        case mutualSection = "mutual_section"
        case recordStatus = "record_status"
        case insuredID = "insured_id"
        case thirdPartyAccident = "third_party_accident"
        case thirdPartyAccidentOn = "third_party_accident_on"
    }

    init(_ record: PatientRecord) {
        id = record.id
        companyID = record.companyID
        firstName = record.firstName
        lastName = record.lastName
        birthName = record.birthName
        nir = record.nir
        birthDate = PostgresDay.text(from: record.birthDate)
        phone = record.phone
        city = record.city
        paymentCenter = record.paymentCenter
        mutualSection = record.mutualSection
        recordStatus = record.status.rawValue
        insuredID = record.insuredID
        thirdPartyAccident = record.thirdPartyAccident
        thirdPartyAccidentOn = PostgresDay.text(from: record.thirdPartyAccidentOn)
    }

    var record: PatientRecord {
        PatientRecord(
            id: id,
            companyID: companyID,
            firstName: firstName,
            lastName: lastName,
            birthName: birthName,
            nir: nir,
            birthDate: PostgresDay.date(from: birthDate),
            phone: phone,
            city: city,
            paymentCenter: paymentCenter,
            mutualSection: mutualSection,
            status: PatientRecordStatus.fromStoredValue(recordStatus),
            insuredID: insuredID,
            thirdPartyAccident: thirdPartyAccident,
            thirdPartyAccidentOn: PostgresDay.date(from: thirdPartyAccidentOn)
        )
    }
}

// MARK: - Implémentation locale

/// SwiftData, seul. Sert trois usages qui ne se recouvrent pas : le mode local
/// hors ligne, le cache du mode distant, et l'injection des tests.
@MainActor
final class SwiftDataPatientRepository: PatientRepository {
    private let context: ModelContext

    init(context: ModelContext) { self.context = context }

    func patients(companyID: UUID) throws -> PatientList {
        PatientList(records: stored(companyID).map(\.record), source: .cache)
    }

    @discardableResult
    func save(_ patient: PatientRecord) throws -> PatientRecord {
        let validated = try patient.validated()
        if let existing = stored(validated.companyID).first(where: { $0.id == validated.id }) {
            existing.apply(validated)
        } else {
            context.insert(Patient(validated))
        }
        try context.save()
        return validated
    }

    func delete(id: UUID, companyID: UUID) throws {
        guard let existing = stored(companyID).first(where: { $0.id == id }) else { return }
        context.delete(existing)
        try context.save()
    }

    /// Aligne le cache sur ce que le serveur vient de renvoyer.
    ///
    /// Les fiches absentes du serveur sont retirées : garder localement un
    /// patient supprimé ailleurs le ferait réapparaître hors ligne, et un
    /// utilisateur agirait sur un dossier qui n'existe plus.
    func replaceAll(_ records: [PatientRecord], companyID: UUID) throws {
        let incoming = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for existing in stored(companyID) {
            if let fresh = incoming[existing.id] {
                existing.apply(fresh)
            } else {
                context.delete(existing)
            }
        }
        let known = Set(stored(companyID).map(\.id))
        for record in records where !known.contains(record.id) {
            context.insert(Patient(record))
        }
        try context.save()
    }

    private func stored(_ companyID: UUID) -> [Patient] {
        ((try? context.fetch(FetchDescriptor<Patient>())) ?? [])
            .filter { $0.companyID == companyID }
            .sorted { ($0.lastName, $0.firstName) < ($1.lastName, $1.firstName) }
    }
}

// MARK: - Implémentation distante

/// Supabase, avec SwiftData en cache de repli.
///
/// La RLS borne déjà chaque requête à la société de l'appelant : `company_id`
/// n'est jamais envoyé comme filtre de lecture, seulement comme valeur écrite —
/// que le serveur compare, sans jamais l'accepter sur parole.
@MainActor
final class SupabasePatientRepository: PatientRepository {
    private let client: SupabaseClient
    private let cache: SwiftDataPatientRepository

    init(client: SupabaseClient, cache: SwiftDataPatientRepository) {
        self.client = client
        self.cache = cache
    }

    func patients(companyID: UUID) async throws -> PatientList {
        do {
            let rows: [PatientDTO] = try await client
                .from("patients")
                .select()
                .order("last_name")
                .order("first_name")
                .execute()
                .value

            let records = rows.map(\.record)
            // Un échec d'écriture du cache ne doit pas priver l'utilisateur de
            // données fraîches qu'on a déjà en main.
            try? cache.replaceAll(records, companyID: companyID)
            return PatientList(records: records, source: .server)
        } catch {
            guard RemoteErrorMapper.isOffline(error),
                  let cached = try? cache.patients(companyID: companyID),
                  !cached.records.isEmpty else {
                throw translate(error)
            }
            return cached
        }
    }

    func save(_ patient: PatientRecord) async throws -> PatientRecord {
        let validated = try patient.validated()
        do {
            let rows: [PatientDTO] = try await client
                .from("patients")
                .upsert(PatientDTO(validated), onConflict: "id")
                .select()
                .execute()
                .value

            let saved = rows.first?.record ?? validated
            try? cache.save(saved)
            return saved
        } catch {
            throw translate(error)
        }
    }

    func delete(id: UUID, companyID: UUID) async throws {
        do {
            try await client
                .from("patients")
                .delete()
                .eq("id", value: id.uuidString.lowercased())
                .execute()
            try? cache.delete(id: id, companyID: companyID)
        } catch {
            throw translate(error)
        }
    }

    private func translate(_ error: Error) -> Error {
        if error is PatientValidationError || error is PatientRepositoryError { return error }
        if RemoteErrorMapper.isOffline(error) { return PatientRepositoryError.unavailable }

        if let postgrest = error as? PostgrestError {
            // 23503 = foreign_key_violation. Seule contrainte de ce type sur
            // `patients` : les transports qui la référencent en `restrict`.
            if postgrest.code == "23503" { return PatientRepositoryError.referencedByTransports }
            switch postgrest.hint {
            case "invalid_nir": return PatientValidationError.malformedNIR
            case "invalid_nir_key": return PatientValidationError.invalidNIRKey
            default: break
            }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message
            )
        }
        return error
    }
}
