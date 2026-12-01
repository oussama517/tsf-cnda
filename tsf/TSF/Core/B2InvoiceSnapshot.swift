import Foundation

/// L'instantané figé d'une facture 606b, tel que le serveur le rend.
///
/// C'est le SEUL objet que le moteur de rendu reçoit. Il ne lit ni les vues, ni
/// `PrototypeWorkflowStore`, ni SwiftData : le cahier des charges consolidé
/// range les montants et la complétude parmi les données non forçables, et un
/// moteur qui irait les chercher ailleurs rouvrirait cette porte.
///
/// Les montants sont des entiers de centimes, jamais des flottants : la facture
/// imprime « dépense réelle = part organisme + part assuré », identité qu'un
/// arrondi binaire romprait au centime près.
struct B2InvoiceSnapshot: Codable, Equatable, Sendable {
    let formVersion: String
    let generatedAt: Date
    let company: Company
    let invoice: Invoice
    let beneficiary: Beneficiary
    let insured: Insured?
    let prescription: Prescription?
    let transports: [Transport]
    let lines: [Line]
    let totals: Totals
    /// Signature MANUELLE du transporteur, propre à cette facture.
    let companySignature: CompanySignature?
    /// Attestation de l'assuré : lieu, date, et impossibilité de signer.
    let insuredAttestation: InsuredAttestation?

    enum CodingKeys: String, CodingKey {
        case company, invoice, beneficiary, insured, prescription
        case transports, lines, totals
        case formVersion = "form_version"
        case generatedAt = "generated_at"
        case companySignature = "company_signature"
        case insuredAttestation = "insured_attestation"
    }

    // MARK: - Société

    struct Company: Codable, Equatable, Sendable {
        let id: UUID
        let name: String
        let address: String?
        let postalCode: String?
        let city: String?
        let siret: String?
        let amNumber: String?
        let signatureCity: String?
        let b2AgreementNumber: String?
        let b2TestMode: Bool

        enum CodingKeys: String, CodingKey {
            case id, name, address, city, siret
            case postalCode = "postal_code"
            case amNumber = "am_number"
            case signatureCity = "signature_city"
            case b2AgreementNumber = "b2_agreement_number"
            case b2TestMode = "b2_test_mode"
        }

        /// L'adresse imprimée sur une seule ligne du formulaire.
        var postalLine: String {
            let locality = [postalCode, city]
                .compactMap { $0?.trimmed }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return [address?.trimmed, locality]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " — ")
        }
    }

    // MARK: - Facture

    struct Invoice: Codable, Equatable, Sendable {
        let id: UUID
        let number: String
        let issuedOn: String
        let copy: String
        let tripCount: Int
        let forfaitKind: String?
        let coverageRate: Int?
        let advanceWaiver: String
        let directPayment: Bool
        let sharedTransportRefused: Bool
        let subrogation: Bool
        let hasAnnex: Bool
        let annexSheetCount: Int
        let localSupplementDetail: String?

        enum CodingKeys: String, CodingKey {
            case id, number, copy, subrogation
            case issuedOn = "issued_on"
            case tripCount = "trip_count"
            case forfaitKind = "forfait_kind"
            case coverageRate = "coverage_rate"
            case advanceWaiver = "advance_waiver"
            case directPayment = "direct_payment"
            case sharedTransportRefused = "shared_transport_refused"
            case hasAnnex = "has_annex"
            case annexSheetCount = "annex_sheet_count"
            case localSupplementDetail = "local_supplement_detail"
        }
    }

    // MARK: - Signatures

    /// Le bloc « Fait à … le … » de l'entreprise, en bas du formulaire.
    ///
    /// Distinct de l'attestation du patient ET du cachet permanent de la
    /// société : le transporteur trace sa signature pour CHAQUE facture, et
    /// une signature automatique du profil ne la remplace jamais.
    ///
    /// Seule l'EMPREINTE du tracé circule, jamais son contenu ni une URL
    /// publique : `B2_BACKEND_CONTRACT.md` l'impose.
    struct CompanySignature: Codable, Equatable, Sendable {
        let place: String?
        let signedOn: String?
        let signedAt: Date?
        let signatureSHA256: String?

        enum CodingKeys: String, CodingKey {
            case place
            case signedOn = "signed_on"
            case signedAt = "signed_at"
            case signatureSHA256 = "signature_sha256"
        }

        var isSigned: Bool { signatureSHA256 != nil }
    }

    /// Le bloc d'attestation de l'assuré, au-dessus du précédent.
    struct InsuredAttestation: Codable, Equatable, Sendable {
        let place: String?
        let attestedOn: String?
        let signatureImpossible: Bool
        let signatureSHA256: String?

        enum CodingKeys: String, CodingKey {
            case place
            case attestedOn = "attested_on"
            case signatureImpossible = "signature_impossible"
            case signatureSHA256 = "signature_sha256"
        }
    }

    // MARK: - Personnes

    struct Beneficiary: Codable, Equatable, Sendable {
        let id: UUID
        let firstName: String
        let lastName: String
        let birthName: String?
        let nir: String?
        let birthDate: String?
        let birthRank: Int?
        let address: String?
        let postalCode: String?
        let city: String?
        let paymentCenter: String?
        let mutualSection: String?
        let thirdPartyAccident: Bool
        let thirdPartyAccidentOn: String?

        enum CodingKeys: String, CodingKey {
            case id, nir, address, city
            case firstName = "first_name"
            case lastName = "last_name"
            case birthName = "birth_name"
            case birthDate = "birth_date"
            case birthRank = "birth_rank"
            case postalCode = "postal_code"
            case paymentCenter = "payment_center"
            case mutualSection = "mutual_section"
            case thirdPartyAccident = "third_party_accident"
            case thirdPartyAccidentOn = "third_party_accident_on"
        }
    }

    struct Insured: Codable, Equatable, Sendable {
        let id: UUID
        let firstName: String
        let lastName: String
        let birthName: String?
        let nir: String?
        let birthDate: String?

        enum CodingKeys: String, CodingKey {
            case id, nir
            case firstName = "first_name"
            case lastName = "last_name"
            case birthName = "birth_name"
            case birthDate = "birth_date"
        }
    }

    struct Prescriber: Codable, Equatable, Sendable {
        let id: UUID
        let firstName: String
        let lastName: String
        let amNumber: String?
        let rpps: String?
        let structureName: String?
        let structureIdentifier: String?
        let structureIdentifierKind: String?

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

    struct Prescription: Codable, Equatable, Sendable {
        let id: UUID
        let number: String?
        let issuedOn: String?
        let onlineNumber: String?
        let coverageRate: Int?
        let exemptionCode: String?
        let fund: String?
        let mutual: String?
        let prescriber: Prescriber?

        enum CodingKeys: String, CodingKey {
            case id, number, fund, mutual, prescriber
            case issuedOn = "issued_on"
            case onlineNumber = "online_number"
            case coverageRate = "coverage_rate"
            case exemptionCode = "exemption_code"
        }
    }

    // MARK: - Transport

    struct Driver: Codable, Equatable, Sendable {
        let lastName: String
        let firstName: String

        enum CodingKeys: String, CodingKey {
            case lastName = "last_name"
            case firstName = "first_name"
        }

        var printedName: String { "\(lastName.uppercased()) \(firstName)".trimmed }
    }

    struct Vehicle: Codable, Equatable, Sendable {
        let registration: String?
        let adsNumber: String?
        let adsInsee: String?
        let adsDepartment: String?
        let adsLocalOrganisme: String?

        enum CodingKeys: String, CodingKey {
            case registration
            case adsNumber = "ads_number"
            case adsInsee = "ads_insee"
            case adsDepartment = "ads_department"
            case adsLocalOrganisme = "ads_local_organisme"
        }
    }

    struct Attestation: Codable, Equatable, Sendable {
        let place: String?
        let attestedOn: String?
        let signatureImpossible: Bool
        let sharedTransportRefused: Bool

        enum CodingKeys: String, CodingKey {
            case place
            case attestedOn = "attested_on"
            case signatureImpossible = "signature_impossible"
            case sharedTransportRefused = "shared_transport_refused"
        }
    }

    struct Transport: Codable, Equatable, Sendable {
        let id: UUID
        let legPosition: Int
        let direction: String?
        let departureAt: Date?
        let arrivalAt: Date?
        let originAddress: String?
        let destinationAddress: String?
        let originInsee: String?
        let destinationInsee: String?
        let originFiness: String?
        let destinationFiness: String?
        let surchargeKind: String?
        let passengerCount: Int
        let isSoloLongDistance: Bool
        let sharedDiscountPercent: Int
        let distanceKm: Double?
        let emptyLegHospitalisation: Bool
        let kmRateCents: Int?
        let localSupplementCode: String?
        let localSupplementCents: Int?
        let tollBadgeNumber: String?
        let tollCents: Int
        let isTpmr: Bool
        let driver: Driver?
        let vehicle: Vehicle?
        let attestation: Attestation?

        enum CodingKeys: String, CodingKey {
            case id, direction, driver, vehicle, attestation
            case legPosition = "leg_position"
            case departureAt = "departure_at"
            case arrivalAt = "arrival_at"
            case originAddress = "origin_address"
            case destinationAddress = "destination_address"
            case originInsee = "origin_insee"
            case destinationInsee = "destination_insee"
            case originFiness = "origin_finess"
            case destinationFiness = "destination_finess"
            case surchargeKind = "surcharge_kind"
            case passengerCount = "passenger_count"
            case isSoloLongDistance = "is_solo_long_distance"
            case sharedDiscountPercent = "shared_discount_percent"
            case distanceKm = "distance_km"
            case emptyLegHospitalisation = "empty_leg_hospitalisation"
            case kmRateCents = "km_rate_cents"
            case localSupplementCode = "local_supplement_code"
            case localSupplementCents = "local_supplement_cents"
            case tollBadgeNumber = "toll_badge_number"
            case tollCents = "toll_cents"
            case isTpmr = "is_tpmr"
        }
    }

    // MARK: - Tarification

    struct Line: Codable, Equatable, Sendable {
        let code: String
        let baseCents: Int
        let organismeCents: Int
        let insuredCents: Int

        enum CodingKeys: String, CodingKey {
            case code
            case baseCents = "base_cents"
            case organismeCents = "organisme_cents"
            case insuredCents = "insured_cents"
        }

        var isBalanced: Bool { baseCents == organismeCents + insuredCents }
    }

    struct Totals: Codable, Equatable, Sendable {
        let baseCents: Int
        let organismeCents: Int
        let insuredCents: Int

        enum CodingKeys: String, CodingKey {
            case baseCents = "base_cents"
            case organismeCents = "organisme_cents"
            case insuredCents = "insured_cents"
        }

        var isBalanced: Bool { baseCents == organismeCents + insuredCents }
    }

    // MARK: - Dérivés

    /// Les transports ordonnés de façon stable.
    ///
    /// L'ordre décide de ce qui s'imprime sur la page principale et de ce qui
    /// part en annexe : le laisser au hasard changerait le document d'une
    /// génération à l'autre, alors que son empreinte doit être reproductible.
    var orderedTransports: [Transport] {
        transports.sorted {
            if $0.legPosition != $1.legPosition { return $0.legPosition < $1.legPosition }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// Zéro annexe jusqu'à deux trajets ; au-delà, TOUS les trajets vont en
    /// annexe, par feuillets de dix (CDC § 10.1 : « plus de 2 trajets : utiliser
    /// l'annexe et ne pas renseigner la zone Transport effectué »). Le nombre de
    /// feuillets est DÉRIVÉ, jamais saisi.
    var annexSheetCount: Int {
        let count = orderedTransports.count
        return count > 2 ? (count + 9) / 10 : 0
    }

    var documentPageCount: Int { 1 + annexSheetCount }
}
