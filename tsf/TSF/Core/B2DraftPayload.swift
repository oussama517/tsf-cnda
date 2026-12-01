import Foundation

/// Ce que l'application envoie au serveur pour matérialiser une facture 606b.
///
/// Structures PLATES et `Encodable`, sans aucune dépendance à un type
/// `Prototype*` : `FRONTEND_606B_CONTRACT.md` l'exige, et la frontière n'a de
/// valeur que si elle tient aussi dans le sens montant.
///
/// Aucun MONTANT n'y figure, et c'est délibéré. Le § 9.2 du cahier des charges
/// consolidé range les montants calculés parmi les données non forçables : le
/// serveur les dérive du barème conventionnel. Les seuls chiffres transmis sont
/// des données d'observation — distance, nombre de passagers, péage réellement
/// acquitté — que seul le conducteur peut constater.
struct B2DraftPayload: Encodable, Equatable, Sendable {
    /// Facture existante à mettre à jour. `nil` en crée une, numérotée par le
    /// serveur : un numéro choisi par l'appareil pourrait entrer en collision
    /// avec celui d'un autre poste de la même société.
    var invoiceID: UUID?
    var beneficiary: Beneficiary
    var insured: Insured?
    var prescriber: Prescriber?
    var prescription: Prescription?
    var driver: Driver?
    var vehicle: Vehicle?
    var transports: [Transport]
    var invoice: Invoice

    enum CodingKeys: String, CodingKey {
        case beneficiary, insured, prescriber, prescription
        case driver, vehicle, transports, invoice
        case invoiceID = "invoice_id"
    }

    // MARK: - Personnes

    /// Le bénéficiaire est TOUJOURS identifié : il vient de la rubrique
    /// Patients, seule habilitée à le créer. Le parcours de facturation
    /// complète sa fiche, il ne fabrique pas une identité.
    struct Beneficiary: Encodable, Equatable, Sendable {
        var id: UUID
        var birthName: String?
        var nir: String?
        var birthDate: String?
        var birthRank: Int?
        var address: String?
        var postalCode: String?
        var paymentCenter: String?
        var mutualSection: String?
        var amGrandRegime: String?
        var amCaisse: String?
        var amCentre: String?
        var thirdPartyAccident: Bool?
        var thirdPartyAccidentOn: String?

        enum CodingKeys: String, CodingKey {
            case id, nir, address
            case birthName = "birth_name"
            case birthDate = "birth_date"
            case birthRank = "birth_rank"
            case postalCode = "postal_code"
            case paymentCenter = "payment_center"
            case mutualSection = "mutual_section"
            case amGrandRegime = "am_grand_regime"
            case amCaisse = "am_caisse"
            case amCentre = "am_centre"
            case thirdPartyAccident = "third_party_accident"
            case thirdPartyAccidentOn = "third_party_accident_on"
        }
    }

    struct Insured: Encodable, Equatable, Sendable {
        var id: UUID?
        var firstName: String
        var lastName: String
        var birthName: String?
        var nir: String?
        var birthDate: String?

        enum CodingKeys: String, CodingKey {
            case id, nir
            case firstName = "first_name"
            case lastName = "last_name"
            case birthName = "birth_name"
            case birthDate = "birth_date"
        }
    }

    struct Prescriber: Encodable, Equatable, Sendable {
        var id: UUID?
        var firstName: String
        var lastName: String
        var amNumber: String?
        var rpps: String?
        var structureName: String?
        var structureIdentifier: String?
        /// `am`, `finess` ou `siret`. Le formulaire attend la valeur ET son
        /// type : un numéro seul ne dit pas ce qu'il identifie.
        var structureIdentifierKind: String?

        enum CodingKeys: String, CodingKey {
            case id, rpps
            case firstName = "first_name"
            case lastName = "last_name"
            case amNumber = "am_number"
            case structureName = "structure_name"
            case structureIdentifier = "structure_identifier"
            case structureIdentifierKind = "structure_identifier_kind"
        }
    }

    struct Prescription: Encodable, Equatable, Sendable {
        var number: String?
        var issuedOn: String?
        var validUntil: String?
        var onlineNumber: String?
        var fund: String?
        var mutual: String?
        var exemptionCode: String?
        var coverageRate: Int?

        enum CodingKeys: String, CodingKey {
            case number, fund, mutual
            case issuedOn = "issued_on"
            case validUntil = "valid_until"
            case onlineNumber = "online_number"
            case exemptionCode = "exemption_code"
            case coverageRate = "coverage_rate"
        }
    }

    // MARK: - Moyens

    struct Driver: Encodable, Equatable, Sendable {
        var id: UUID?
        var firstName: String
        var lastName: String
        var licenceNumber: String?

        enum CodingKeys: String, CodingKey {
            case id
            case firstName = "first_name"
            case lastName = "last_name"
            case licenceNumber = "licence_number"
        }
    }

    struct Vehicle: Encodable, Equatable, Sendable {
        var id: UUID?
        var registration: String
        var adsNumber: String?
        var isTpmr: Bool?
        var adsInsee: String?
        var adsDepartment: String?
        var adsLocalOrganisme: String?

        enum CodingKeys: String, CodingKey {
            case id, registration
            case adsNumber = "ads_number"
            case isTpmr = "is_tpmr"
            case adsInsee = "ads_insee"
            case adsDepartment = "ads_department"
            case adsLocalOrganisme = "ads_local_organisme"
        }
    }

    // MARK: - Trajets

    struct Attestation: Encodable, Equatable, Sendable {
        var place: String?
        var attestedOn: String?
        /// Le patient n'a pas pu signer. Exclusif d'un tracé : le serveur
        /// refuse les deux ensemble.
        var signatureImpossible: Bool
        var sharedTransportRefused: Bool

        enum CodingKeys: String, CodingKey {
            case place
            case attestedOn = "attested_on"
            case signatureImpossible = "signature_impossible"
            case sharedTransportRefused = "shared_transport_refused"
        }
    }

    struct Transport: Encodable, Equatable, Sendable {
        var id: UUID?
        var originAddress: String?
        var destinationAddress: String?
        /// ISO 8601 avec fuseau explicite : une heure sans fuseau se déplacerait
        /// d'une heure deux fois par an, et la majoration de nuit avec elle.
        var departureAt: String?
        var arrivalAt: String?
        var direction: String?
        var originInsee: String?
        var destinationInsee: String?
        var originFiness: String?
        var destinationFiness: String?
        var passengerCount: Int?
        var isSoloLongDistance: Bool?
        var distanceKm: Double?
        var emptyLegHospitalisation: Bool?
        var kmRateCents: Int?
        /// Un NUMÉRO de barème — 01, 02 ou 03 — jamais un montant : le tarif se
        /// déduit de la caisse de rattachement de l'ADS.
        var localSupplementCode: String?
        var tollBadgeNumber: String?
        var tollCents: Int?
        var isTpmr: Bool?
        var attestation: Attestation?

        enum CodingKeys: String, CodingKey {
            case id, direction, attestation
            case originAddress = "origin_address"
            case destinationAddress = "destination_address"
            case departureAt = "departure_at"
            case arrivalAt = "arrival_at"
            case originInsee = "origin_insee"
            case destinationInsee = "destination_insee"
            case originFiness = "origin_finess"
            case destinationFiness = "destination_finess"
            case passengerCount = "passenger_count"
            case isSoloLongDistance = "is_solo_long_distance"
            case distanceKm = "distance_km"
            case emptyLegHospitalisation = "empty_leg_hospitalisation"
            case kmRateCents = "km_rate_cents"
            case localSupplementCode = "local_supplement_code"
            case tollBadgeNumber = "toll_badge_number"
            case tollCents = "toll_cents"
            case isTpmr = "is_tpmr"
        }
    }

    // MARK: - Facture

    struct Invoice: Encodable, Equatable, Sendable {
        var title: String?
        var copy: String?
        var forfaitKind: String?
        var coverageRate: Int?
        var advanceWaiver: String?
        var directPayment: Bool?
        var sharedTransportRefused: Bool?
        var subrogation: Bool?
        var localSupplementDetail: String?
        var attestationCity: String?
        var attestationOn: String?
        var issuedOn: String?

        enum CodingKeys: String, CodingKey {
            case title, copy, subrogation
            case forfaitKind = "forfait_kind"
            case coverageRate = "coverage_rate"
            case advanceWaiver = "advance_waiver"
            case directPayment = "direct_payment"
            case sharedTransportRefused = "shared_transport_refused"
            case localSupplementDetail = "local_supplement_detail"
            case attestationCity = "attestation_city"
            case attestationOn = "attestation_on"
            case issuedOn = "issued_on"
        }
    }
}

/// Le format de date attendu par le serveur, isolé pour n'exister qu'une fois.
enum B2DraftDate {
    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let instant: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        return formatter
    }()

    static func day(_ date: Date?) -> String? { date.map { day.string(from: $0) } }
    static func instant(_ date: Date?) -> String? { date.map { instant.string(from: $0) } }
}
