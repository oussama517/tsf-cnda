import Foundation

/// État du dossier d'un bénéficiaire.
///
/// Les codes sont ceux de l'énumération PostgreSQL `patient_record_status` : un
/// contrat stable, sans libellé d'interface. La traduction française appartient
/// à l'application, exactement comme pour les autres énumérations du schéma.
///
/// « ALD » a disparu des états proposés par le prototype, et c'est délibéré :
/// une affection de longue durée n'est pas un état de dossier mais un motif
/// d'exonération, qui appartient à la prescription et se reporte sur le 606b
/// depuis la zone prescripteur. La laisser ici aurait figé une erreur de modèle
/// dans une colonne.
enum PatientRecordStatus: String, CaseIterable, Codable, Sendable {
    case complet
    case aVerifier = "a_verifier"
    case incomplet

    var label: String {
        switch self {
        case .complet: "Dossier complet"
        case .aVerifier: "À vérifier"
        case .incomplet: "Incomplet"
        }
    }

    /// Tolérant par construction : un libellé inconnu vaut « incomplet »,
    /// jamais un plantage. Les fiches du prototype portaient des libellés
    /// français ; elles restent lisibles après bascule.
    static func fromStoredValue(_ raw: String) -> PatientRecordStatus {
        if let exact = PatientRecordStatus(rawValue: raw) { return exact }
        switch raw {
        case "Dossier complet", "complet": return .complet
        case "À vérifier", "A vérifier", "ALD": return .aVerifier
        default: return .incomplet
        }
    }
}

/// Numéro d'immatriculation au répertoire national.
///
/// Ces règles DOUBLENT celles de `app.guard_nir()` côté serveur ; elles ne les
/// remplacent pas. Le serveur reste l'autorité — une validation locale peut
/// toujours être contournée. Elle existe pour que l'utilisateur voie sa faute de
/// frappe pendant qu'il saisit, et non après un aller-retour réseau.
///
/// Aucune fonction de ce type ne journalise sa valeur d'entrée.
enum NIR {
    /// 13 caractères : sexe, année, mois, département (2A/2B pour la Corse),
    /// commune et ordre. Les deux derniers, facultatifs, forment la clé.
    private static let pattern = "^[1-8][0-9]{4}(2[AB]|[0-9]{2})[0-9]{6}([0-9]{2})?$"

    /// Retire les séparateurs de saisie et met en capitales. Le formulaire
    /// présente le numéro par groupes ; refuser ces espaces obligerait à une
    /// ressaisie collée, sans rien apporter.
    static func normalized(_ raw: String) -> String? {
        let stripped = raw.uppercased().filter { !" \t.-".contains($0) }
        return stripped.isEmpty ? nil : stripped
    }

    static func hasValidShape(_ normalized: String) -> Bool {
        normalized.range(of: pattern, options: .regularExpression) != nil
    }

    /// Clé de contrôle : `97 - (numéro mod 97)`.
    ///
    /// La Corse impose une substitution officielle — 2A devient 19 et l'on
    /// retranche 1 000 000, 2B devient 18 et l'on retranche 2 000 000 — parce
    /// que son département ne s'écrit pas en chiffres.
    static func controlKey(forBody body: String) -> Int? {
        guard body.count == 13 else { return nil }
        let value: Int

        if body.range(of: "^[0-9]{5}2A[0-9]{6}$", options: .regularExpression) != nil {
            guard let n = Int(body.replacingOccurrences(of: "2A", with: "19")) else { return nil }
            value = n - 1_000_000
        } else if body.range(of: "^[0-9]{5}2B[0-9]{6}$", options: .regularExpression) != nil {
            guard let n = Int(body.replacingOccurrences(of: "2B", with: "18")) else { return nil }
            value = n - 2_000_000
        } else if let n = Int(body) {
            value = n
        } else {
            return nil
        }

        return 97 - (value % 97)
    }

    /// Valide la forme, puis la clé si elle est fournie.
    ///
    /// Un NIR de 13 caractères est accepté : le formulaire 606b réserve deux
    /// cases distinctes, et les fiches déjà saisies ne portent que le numéro.
    static func validate(_ raw: String) throws -> String? {
        guard let value = normalized(raw) else { return nil }
        guard hasValidShape(value) else { throw PatientValidationError.malformedNIR }
        guard value.count == 15 else { return value }

        let body = String(value.prefix(13))
        let supplied = Int(value.suffix(2))
        guard let expected = controlKey(forBody: body), expected == supplied else {
            throw PatientValidationError.invalidNIRKey
        }
        return value
    }

    /// Présentation par groupes, comme sur le formulaire. Sans effet sur la
    /// valeur stockée, qui reste normalisée.
    static func formatted(_ value: String) -> String {
        let groups = [1, 2, 2, 2, 3, 3, 2]
        var remaining = Substring(value)
        var parts: [String] = []
        for size in groups where !remaining.isEmpty {
            parts.append(String(remaining.prefix(size)))
            remaining = remaining.dropFirst(size)
        }
        if !remaining.isEmpty { parts.append(String(remaining)) }
        return parts.joined(separator: " ")
    }
}

enum PatientValidationError: LocalizedError, Equatable {
    case missingLastName
    case missingFirstName
    case malformedNIR
    case invalidNIRKey
    case birthDateInFuture

    var errorDescription: String? {
        switch self {
        case .missingLastName: "Le nom est obligatoire."
        case .missingFirstName: "Le prénom est obligatoire."
        case .malformedNIR: "Le numéro d’immatriculation doit comporter 13 caractères, ou 15 avec sa clé."
        case .invalidNIRKey: "La clé du numéro d’immatriculation ne correspond pas au numéro saisi."
        case .birthDateInFuture: "La date de naissance ne peut pas être dans le futur."
        }
    }

    var field: FieldKey? {
        switch self {
        case .missingLastName: .lastName
        case .missingFirstName: .firstName
        case .malformedNIR, .invalidNIRKey: .nir
        case .birthDateInFuture: .birthDate
        }
    }
}

/// Le bénéficiaire du transport, tel que le 606b l'attend.
///
/// Remplace `PrototypePatient`, qui ne portait ni société, ni nom de naissance,
/// ni lien vers un assuré distinct — trois informations que le formulaire exige.
struct PatientRecord: Identifiable, Hashable, Sendable {
    let id: UUID
    var companyID: UUID
    var firstName: String
    var lastName: String
    var birthName: String
    /// Normalisé, sans séparateur. `nil` tant que la fiche n'est pas complétée :
    /// c'est `b2_invoice_readiness()` qui refusera la facturation, pas le
    /// schéma, afin de ne jamais perdre un brouillon.
    var nir: String?
    var birthDate: Date?
    var phone: String
    var city: String
    var paymentCenter: String
    var mutualSection: String
    var status: PatientRecordStatus
    /// `nil` signifie que le bénéficiaire est lui-même l'assuré : le cas
    /// courant, qui ne coûte alors aucune ligne dans `insureds`.
    var insuredID: UUID?
    var thirdPartyAccident: Bool
    var thirdPartyAccidentOn: Date?

    init(id: UUID = UUID(),
         companyID: UUID,
         firstName: String,
         lastName: String,
         birthName: String = "",
         nir: String? = nil,
         birthDate: Date? = nil,
         phone: String = "",
         city: String = "",
         paymentCenter: String = "",
         mutualSection: String = "",
         status: PatientRecordStatus = .incomplet,
         insuredID: UUID? = nil,
         thirdPartyAccident: Bool = false,
         thirdPartyAccidentOn: Date? = nil) {
        self.id = id
        self.companyID = companyID
        self.firstName = firstName
        self.lastName = lastName
        self.birthName = birthName
        self.nir = nir
        self.birthDate = birthDate
        self.phone = phone
        self.city = city
        self.paymentCenter = paymentCenter
        self.mutualSection = mutualSection
        self.status = status
        self.insuredID = insuredID
        self.thirdPartyAccident = thirdPartyAccident
        self.thirdPartyAccidentOn = thirdPartyAccidentOn
    }

    var displayName: String { "\(lastName.uppercased()) \(firstName)" }

    var age: Int? {
        guard let birthDate else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: .now).year
    }

    /// Ce que la recherche du module Patients interroge. Le NIR y figure parce
    /// que c'est ainsi qu'un régulateur retrouve un dossier au téléphone.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let needle = query.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        let digitsOnly = query.filter(\.isNumber)
        let haystack = [displayName, birthName, city, phone, paymentCenter]
            .joined(separator: " ")
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
        if haystack.contains(needle) { return true }
        if !digitsOnly.isEmpty, let nir, nir.contains(digitsOnly) { return true }
        return false
    }

    /// Normalise et contrôle avant tout enregistrement.
    ///
    /// Renvoie une fiche corrigée plutôt que de muter la saisie : l'appelant
    /// garde son brouillon intact si la validation échoue.
    func validated() throws -> PatientRecord {
        var copy = self
        copy.firstName = firstName.trimmed
        copy.lastName = lastName.trimmed
        copy.birthName = birthName.trimmed
        copy.phone = phone.trimmed
        copy.city = city.trimmed
        copy.paymentCenter = paymentCenter.trimmed
        copy.mutualSection = mutualSection.trimmed

        guard !copy.lastName.isEmpty else { throw PatientValidationError.missingLastName }
        guard !copy.firstName.isEmpty else { throw PatientValidationError.missingFirstName }
        copy.nir = try NIR.validate(nir ?? "")
        if let birthDate, birthDate > .now { throw PatientValidationError.birthDateInFuture }
        if !copy.thirdPartyAccident { copy.thirdPartyAccidentOn = nil }
        return copy
    }
}
