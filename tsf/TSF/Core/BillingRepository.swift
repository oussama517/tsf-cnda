import Foundation
import Supabase

// MARK: - Objets d'échange

/// Un manque qui empêche de valider une facture.
///
/// Le contrat de `B2_BACKEND_CONTRACT.md` : `code` est stable et traduisible,
/// `fieldKey` est une clé métier et jamais un nom de contrôle SwiftUI, et
/// `sourceModule` / `sourceID` désignent la fiche à ouvrir. Aucun de ces champs
/// ne contient de donnée sensible : ils peuvent être affichés et tracés.
struct InvoiceIssue: Codable, Equatable, Identifiable, Sendable {
    enum Severity: String, Codable, Sendable {
        case error
        case warning
    }

    enum Module: String, Codable, Sendable {
        case company, patient, insured, prescription, prescriber
        case transport, vehicle, invoice
    }

    let code: String
    let sourceModule: Module
    let sourceID: UUID?
    let fieldKey: String
    let message: String
    let severity: Severity

    var id: String { "\(code)-\(sourceID?.uuidString ?? "global")" }
    var isBlocking: Bool { severity == .error }

    enum CodingKeys: String, CodingKey {
        case code, message, severity
        case sourceModule = "source_module"
        case sourceID = "source_id"
        case fieldKey = "field_key"
    }
}

/// Une des cinq lignes de la grille de tarification du 606b.
struct InvoiceLineDTO: Codable, Equatable, Identifiable, Sendable {
    let code: String
    let baseCents: Int
    let organismeCents: Int
    /// Part réglée par l'organisme complémentaire. Non nulle en tiers payant
    /// AMO **et** AMC — les cas 15, 15 Bis, 21 et 22 du cahier de test CNDA.
    let amcCents: Int
    let insuredCents: Int

    var id: String { code }

    /// Le recoupement est ternaire depuis que la part complémentaire existe :
    /// dépense = part organisme + part complémentaire + part assuré. Le
    /// vérifier côté client ne remplace pas la contrainte serveur ; il permet
    /// de refuser d'afficher un total incohérent.
    var isBalanced: Bool { baseCents == organismeCents + amcCents + insuredCents }

    /// Ce que la colonne « part assuré » du 606b imprime : le formulaire papier
    /// n'a pas de colonne complémentaire, sa part assuré est la part non
    /// couverte par l'AMO, quel qu'en soit le payeur.
    var paperInsuredCents: Int { amcCents + insuredCents }

    init(code: String, baseCents: Int, organismeCents: Int,
         amcCents: Int = 0, insuredCents: Int) {
        self.code = code
        self.baseCents = baseCents
        self.organismeCents = organismeCents
        self.amcCents = amcCents
        self.insuredCents = insuredCents
    }

    /// Décodage explicite : `amc_cents` est absent des instantanés produits
    /// avant la migration qui l'a introduit, et une facture figée ne se
    /// réécrit pas. Son absence vaut zéro, jamais un échec de décodage.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        baseCents = try c.decode(Int.self, forKey: .baseCents)
        organismeCents = try c.decode(Int.self, forKey: .organismeCents)
        amcCents = try c.decodeIfPresent(Int.self, forKey: .amcCents) ?? 0
        insuredCents = try c.decode(Int.self, forKey: .insuredCents)
    }

    enum CodingKeys: String, CodingKey {
        case code
        case baseCents = "base_cents"
        case organismeCents = "organisme_cents"
        case amcCents = "amc_cents"
        case insuredCents = "insured_cents"
    }
}

struct TransmissionBatchDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let number: String
    let status: String
    let preparedAt: Date?
    let sentAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, number, status
        case preparedAt = "prepared_at"
        case sentAt = "sent_at"
    }

    var statusLabel: String {
        switch status {
        case "prepare": "Préparé"
        case "envoye": "Envoyé"
        case "accepte": "Accepté"
        case "rejete": "Rejeté"
        default: status
        }
    }

    var canBeSent: Bool { status == "prepare" }
}

/// Le fichier B2 produit pour un lot, tel que le serveur l'a figé.
struct TransmissionFileDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let batchID: UUID
    let filename: String
    let content: String
    let sha256: String
    let recordCount: Int
    let totalCents: Int
    let isTest: Bool

    enum CodingKeys: String, CodingKey {
        case id, filename, content, sha256
        case batchID = "batch_id"
        case recordCount = "record_count"
        case totalCents = "total_cents"
        case isTest = "is_test"
    }

    /// Colonne « ID Fichier B2 — T0 (50-55) » du plan de tests personnalisé.
    ///
    /// Le classeur du CNDA la fait recopier pour chaque envoi. La lire ici évite
    /// d'ouvrir le fichier et de compter les caractères à la main, ce qui, sur
    /// trente et une lignes, finit par une erreur.
    var b2FileIdentifier: String {
        guard let head = content.split(separator: "\n", omittingEmptySubsequences: false).first,
              head.count >= 55 else { return "" }
        let start = head.index(head.startIndex, offsetBy: 49)
        let end = head.index(start, offsetBy: 6)
        return String(head[start..<end]).trimmingCharacters(in: .whitespaces)
    }

    /// Les enregistrements de la norme B2 font exactement 128 caractères.
    /// Un fichier qui ne respecte pas cette largeur est rejeté en bloc par le
    /// serveur Frontal, sans message exploitable : le vérifier avant d'exporter
    /// évite un aller-retour de deux jours.
    var hasValidRecordWidth: Bool {
        content.split(separator: "\n", omittingEmptySubsequences: false)
            .allSatisfy { $0.count == 128 }
    }
}

/// Le fichier du test technique CNDA : le fichier du lot, émetteur falsifié.
///
/// Il n'est jamais conservé côté serveur — le lot garde son fichier authentique,
/// dont l'empreinte est celle qui est partie. Celui-ci se produit, s'exporte et
/// s'oublie.
struct TechnicalTestFileDTO: Codable, Equatable, Identifiable, Sendable {
    var id: String { filename }

    let filename: String
    let content: String
    let recordCount: Int
    /// Le numéro d'émetteur remplacé, pour que la copie d'écran montre ce qui
    /// a été falsifié.
    let alteredFrom: String

    enum CodingKeys: String, CodingKey {
        case filename, content
        case recordCount = "record_count"
        case alteredFrom = "altered_from"
    }
}

/// Un fichier relevé dans la boîte aux lettres de l'émetteur.
struct ReturnFileDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: String
    let reference: String
    let filename: String
    let content: String
    let batchID: UUID?
    /// Renseignée quand le lot ne portait qu'une facture — la règle en recette
    /// CNDA : « une facture, un lot, un fichier ».
    let invoiceID: UUID?
    let receivedAt: Date?
    let acknowledgedAt: Date?
    /// Faux tant que la documentation ETS-DT-003 manque. Un retour non analysé
    /// n'est pas un retour perdu : son contenu brut est conservé.
    let parsed: Bool
    let parseErrorCode: String
    let parseErrorMessage: String

    enum CodingKeys: String, CodingKey {
        case id, kind, reference, filename, content, parsed
        case batchID = "batch_id"
        case invoiceID = "invoice_id"
        case receivedAt = "received_at"
        case acknowledgedAt = "acknowledged_at"
        case parseErrorCode = "parse_error_code"
        case parseErrorMessage = "parse_error_message"
    }

    var isServiceMessage: Bool { kind == "message_service" }

    var kindLabel: String {
        isServiceMessage ? "Message de service" : "RSP NOEMIE"
    }

    /// Le volet technique § 1.3 : 531 pour un paiement, 900 pour un rejet ou un
    /// signalement, et le message de service pour un rejet global du fichier.
    var outcomeLabel: String {
        switch reference {
        case "531": "Paiement"
        case "900": "Rejet ou signalement"
        case "": kindLabel
        default: "\(kindLabel) \(reference)"
        }
    }

    var isAcknowledged: Bool { acknowledgedAt != nil }

    /// Le diagnostic d'un message de service, tel qu'il se décrit lui-même.
    ///
    /// Le corps suit les en-têtes, encodé en BASE64 quand l'en-tête
    /// `Content-Transfer-Encoding` le dit ; décodé, c'est un texte « CLÉ=VALEUR »
    /// rangé par sections ([FICHIER], [DIAG]) : CODE_REJET, LIB_REJET, VAL_CHAMP,
    /// OFFSET… Il se lit donc par ses clés — aucune position n'est devinée, et
    /// un corps qui ne se décode pas rend un diagnostic vide plutôt qu'inventé.
    var serviceDiagnostic: [String: String] {
        guard isServiceMessage else { return [:] }
        let texte = content.replacingOccurrences(of: "\r\n", with: "\n")
        guard let separation = texte.range(of: "\n\n") else { return [:] }
        let entetes = texte[..<separation.lowerBound].lowercased()
        var corps = String(texte[separation.upperBound...])
        if entetes.contains("content-transfer-encoding: base64") {
            let compact = corps.filter { !$0.isWhitespace }
            guard let octets = Data(base64Encoded: compact),
                  let clair = String(data: octets, encoding: .utf8)
                    ?? String(data: octets, encoding: .isoLatin1) else { return [:] }
            corps = clair
        }
        var diagnostic: [String: String] = [:]
        for ligne in corps.split(whereSeparator: \.isNewline) where !ligne.hasPrefix("[") {
            guard let egal = ligne.firstIndex(of: "=") else { continue }
            let cle = ligne[..<egal].trimmingCharacters(in: .whitespaces)
            let valeur = ligne[ligne.index(after: egal)...].trimmingCharacters(in: .whitespaces)
            if !cle.isEmpty { diagnostic[cle] = valeur }
        }
        return diagnostic
    }
}

/// Un lot transmis dont aucun RSP n'est revenu.
///
/// Le volet technique interdit de déposer la demande de conformité tant que
/// cette liste n'est pas vide, et donne 48 heures ouvrées comme délai normal.
struct BatchAwaitingReturnDTO: Codable, Equatable, Identifiable, Sendable {
    let batchID: UUID
    let batchNumber: String
    let sentAt: Date?
    let hoursSince: Double
    let hasServiceMessage: Bool

    var id: UUID { batchID }

    /// Au-delà de 48 heures ouvrées, l'absence de retour cesse d'être normale.
    var isOverdue: Bool { hoursSince > 48 }

    enum CodingKeys: String, CodingKey {
        case batchID = "batch_id"
        case batchNumber = "batch_number"
        case sentAt = "sent_at"
        case hoursSince = "hours_since"
        case hasServiceMessage = "has_service_message"
    }
}

/// Une valeur du référentiel tarifaire et sa période d'application.
struct TariffHistoryDTO: Codable, Equatable, Identifiable, Sendable {
    let parameterKey: String
    let scope: String
    let scopeValue: String
    let valueCents: Int?
    let valueNumeric: Double?
    let source: String
    let effectiveFrom: Date
    let effectiveTo: Date?
    let isCurrent: Bool
    /// Faux dès que la date d'effet est atteinte : le paramètre a pu tarifer
    /// une facture transmise, il est définitif. C'est ce que le § 2.7 du cahier
    /// de test nomme « impossibilité de modifier les données historisées ».
    let isEditable: Bool

    var id: String { "\(parameterKey)|\(scope)|\(scopeValue)|\(effectiveFrom.timeIntervalSince1970)" }

    enum CodingKeys: String, CodingKey {
        case parameterKey = "parameter_key"
        case scope
        case scopeValue = "scope_value"
        case valueCents = "value_cents"
        case valueNumeric = "value_numeric"
        case source
        case effectiveFrom = "effective_from"
        case effectiveTo = "effective_to"
        case isCurrent = "is_current"
        case isEditable = "is_editable"
    }

    /// Les dates d'effet sont des `date` PostgreSQL : « 2025-07-01 », sans
    /// heure. Le décodeur du SDK n'accepte que des horodatages complets et
    /// refusait tout l'historique — l'écran de sécurisation n'affichait
    /// « aucune valeur » pour aucune donnée.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parameterKey = try c.decode(String.self, forKey: .parameterKey)
        scope = try c.decode(String.self, forKey: .scope)
        scopeValue = try c.decodeIfPresent(String.self, forKey: .scopeValue) ?? ""
        valueCents = try c.decodeIfPresent(Int.self, forKey: .valueCents)
        valueNumeric = try c.decodeIfPresent(Double.self, forKey: .valueNumeric)
        source = try c.decode(String.self, forKey: .source)
        let from = try c.decode(String.self, forKey: .effectiveFrom)
        guard let effectiveFrom = PostgresDay.date(from: from) else {
            throw DecodingError.dataCorruptedError(
                forKey: .effectiveFrom, in: c, debugDescription: "Date d'effet illisible : \(from)")
        }
        self.effectiveFrom = effectiveFrom
        effectiveTo = PostgresDay.date(from: try c.decodeIfPresent(String.self, forKey: .effectiveTo))
        isCurrent = try c.decode(Bool.self, forKey: .isCurrent)
        isEditable = try c.decode(Bool.self, forKey: .isEditable)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(parameterKey, forKey: .parameterKey)
        try c.encode(scope, forKey: .scope)
        try c.encode(scopeValue, forKey: .scopeValue)
        try c.encodeIfPresent(valueCents, forKey: .valueCents)
        try c.encodeIfPresent(valueNumeric, forKey: .valueNumeric)
        try c.encode(source, forKey: .source)
        try c.encode(PostgresDay.text(from: effectiveFrom), forKey: .effectiveFrom)
        try c.encodeIfPresent(PostgresDay.text(from: effectiveTo), forKey: .effectiveTo)
        try c.encode(isCurrent, forKey: .isCurrent)
        try c.encode(isEditable, forKey: .isEditable)
    }
}

/// Une donnée unitaire de référence énumérée au § 2.7 du cahier de test.
struct SecuredDataDTO: Codable, Equatable, Identifiable, Sendable {
    let family: String
    let dependsOn: String
    let parameterKey: String
    let label: String

    var id: String { parameterKey }

    enum CodingKeys: String, CodingKey {
        case family
        case dependsOn = "depends_on"
        case parameterKey = "parameter_key"
        case label
    }
}

/// Une anomalie relevée sur le fichier avant son envoi.
///
/// Le serveur Frontal fait les mêmes contrôles, mais son rejet revient en
/// message de service deux jours plus tard, sans dire laquelle des causes
/// s'applique. Les rejouer ici transforme cet aller-retour en un message
/// immédiat.
struct PreflightIssue: Codable, Equatable, Identifiable, Sendable {
    let code: String
    let severity: String
    let message: String

    var id: String { code + message }
    var isBlocking: Bool { severity == "error" }
}

/// Une ligne du plan de tests personnalisé, telle que le classeur l'attend.
struct CndaTestPlanRowDTO: Codable, Equatable, Identifiable, Sendable {
    let caseCode: String
    let noteCode: String
    let requiredEvidence: String
    let selectedForExam: Bool
    let psNumber: String?
    let invoiceNumber: String?
    let batchNumber: String?
    let b2FileID: String?
    let sentAt: Date?
    let returnReference: String
    let status: String

    var id: String { caseCode }

    /// Le vocabulaire est celui du serveur : le traduire ici, et là-bas, ferait
    /// deux vérités.
    var statusLabel: String {
        switch status {
        case "a_jouer": "À jouer"
        case "facture_saisie": "Facture saisie"
        case "prepare": "Lot préparé"
        case "fichier_produit": "Fichier produit"
        case "erreur_transport": "Erreur de transport"
        case "attente_rsp": "En attente du RSP"
        case "message_de_service": "Message de service"
        case "paye": "Payé"
        case "rejet_ou_signalement": "Rejet ou signalement"
        case "retour_a_classer": "Retour à classer"
        default: status
        }
    }

    var needsPaper: Bool { requiredEvidence.contains("papier") }

    enum CodingKeys: String, CodingKey {
        case caseCode = "case_code"
        case noteCode = "note_code"
        case requiredEvidence = "required_evidence"
        case selectedForExam = "selected_for_exam"
        case psNumber = "ps_number"
        case invoiceNumber = "invoice_number"
        case batchNumber = "batch_number"
        case b2FileID = "b2_file_id"
        case sentAt = "sent_at"
        case returnReference = "return_reference"
        case status
    }
}

/// Un cas passant du cahier, tel que la bibliothèque de pré-examen le décrit.
struct CndaCaseDTO: Codable, Equatable, Identifiable, Sendable {
    let caseCode: String
    let label: String
    /// Ce que la lecture du cahier laisse ouvert. Vide quand rien ne l'est.
    let note: String
    let tripCount: Int
    let beneficiary: String
    let vehicle: String
    let tiersPayant: String
    /// Faux en mode examen : le cahier y interdit le préremplissage.
    let available: Bool

    var id: String { caseCode }

    var tiersPayantLabel: String {
        switch tiersPayant {
        case "TP_AMO_SEUL": "Tiers payant AMO seul"
        case "TP_AMO_AMC": "Tiers payant AMO et AMC"
        case "HTP": "Hors tiers payant"
        default: tiersPayant
        }
    }

    enum CodingKeys: String, CodingKey {
        case caseCode = "case_code"
        case label, note, beneficiary, vehicle, available
        case tripCount = "trip_count"
        case tiersPayant = "tiers_payant"
    }
}

/// Une position du plan B2 encore déduite faute de la norme de juin 2007.
struct B2LayoutGap: Codable, Equatable, Identifiable, Sendable {
    let recordType: String
    let fieldKey: String
    let startPos: Int
    let length: Int

    var id: String { "\(recordType).\(fieldKey)" }

    enum CodingKeys: String, CodingKey {
        case recordType = "record_type"
        case fieldKey = "field_key"
        case startPos = "start_pos"
        case length
    }
}

enum BillingError: LocalizedError, Equatable {
    case unavailable
    case incomplete(blocking: Int)
    case fileMissing
    case batchTooOld
    case testNumberInProduction
    case sharedRefusalExcludesThirdParty
    case preflightFailed
    case batchNeverSent
    case batchAccepted
    case batchNotRejected
    case unknownTestCase
    case cndaExamMode
    case caseReferentialIncomplete

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Le serveur TSF est injoignable. La facturation exige une connexion : les montants ne se calculent pas hors ligne."
        case let .incomplete(blocking):
            "La facture n’est pas complète : \(blocking) point\(blocking > 1 ? "s" : "") à corriger."
        case .fileMissing:
            "Aucun fichier B2 n’a été produit pour ce lot."
        case .batchTooOld:
            "Ce lot a plus de 90 jours : le serveur du CNDA le refuserait."
        case .testNumberInProduction:
            "Le numéro d’agrément de test ne peut pas être utilisé en production."
        // Cas non passant NP 02 du cahier de test CNDA. Le message est celui
        // que l'examinateur verra en copie d'écran : il doit énoncer la règle,
        // pas le nom d'une contrainte SQL.
        case .preflightFailed:
            "Le fichier ne passe pas le contrôle avant envoi : corrigez les anomalies bloquantes avant de le transmettre."
        case .batchNeverSent:
            "Ce lot n’a jamais été transmis : corrigez-le et reproduisez son fichier, il n’y a rien à reprendre."
        case .batchAccepted:
            "Ce lot a été accepté : le reprendre transmettrait deux fois les mêmes factures."
        case .cndaExamMode:
            "Le mode examen de conformité est armé : les cas préremplis sont refusés. Le cahier exige une saisie en conditions réelles."
        case .caseReferentialIncomplete:
            "Le référentiel CNDA est incomplet : bénéficiaires, véhicules, conducteur, prescripteur ou caisse manquent."
        case .unknownTestCase:
            "Ce numéro de cas ne figure pas au plan de tests du CNDA."
        case .batchNotRejected:
            "Ce lot attend encore son retour. Le reprendre maintenant transmettrait deux fois les mêmes factures."
        case .sharedRefusalExcludesThirdParty:
            "Le transport partagé est refusé : la dispense d’avance des frais n’est plus due. Cette facture doit être en paiement direct."
        }
    }
}

// MARK: - Dépôt

/// Facturation B2 vue par l'application.
///
/// Aucune vue ne connaît Supabase : elle ne voit que ce protocole. Aucun montant
/// n'est calculé ici — le § 9.2 du cahier des charges consolidé range les
/// montants calculés parmi les données non forçables, et les descendre sur
/// l'appareil rouvrirait cette porte.
@MainActor
protocol BillingRepository {
    func issues(invoiceID: UUID) async throws -> [InvoiceIssue]
    func pricing(invoiceID: UUID) async throws -> [InvoiceLineDTO]
    @discardableResult func applyPricing(invoiceID: UUID) async throws -> [InvoiceLineDTO]
    @discardableResult func validate(invoiceID: UUID) async throws -> Bool

    func batches() async throws -> [TransmissionBatchDTO]
    func createBatch(invoiceIDs: [UUID]) async throws -> TransmissionBatchDTO
    func buildFile(batchID: UUID) async throws -> TransmissionFileDTO
    func file(batchID: UUID) async throws -> TransmissionFileDTO?
    @discardableResult func markSent(batchID: UUID) async throws -> TransmissionBatchDTO

    func layoutGaps() async throws -> [B2LayoutGap]

    // MARK: Test technique et retours — cahier de test CNDA

    /// Fichier du lot dont le seul numéro d'émetteur du type 000 est remplacé
    /// par quatorze X, comme l'exige le test technique. Refusé hors mode test.
    func technicalTestFile(batchID: UUID) async throws -> TechnicalTestFileDTO
    func returnFiles() async throws -> [ReturnFileDTO]
    @discardableResult
    /// `kind` NUL quand l'appelant ne sait pas : le serveur propose alors un
    /// classement, et rend « inconnu » plutôt que de deviner. Une chaîne vide
    /// serait refusée — la zone est une énumération, pas du texte.
    func importReturnFile(filename: String, content: String,
                          kind: String?, reference: String) async throws -> ReturnFileDTO
    /// Horodate la prise en compte : c'est elle qui matérialise « l'intégration
    /// dans le logiciel » que le CNDA demande de montrer en copie d'écran.
    @discardableResult
    func acknowledgeReturnFile(id: UUID) async throws -> ReturnFileDTO
    func batchesAwaitingReturn() async throws -> [BatchAwaitingReturnDTO]

    // MARK: Sécurisation des données et plan de tests

    func securedBillingData() async throws -> [SecuredDataDTO]
    func tariffHistory() async throws -> [TariffHistoryDTO]

    // MARK: Cycle de transmission

    /// Contrôle du fichier avant envoi. Rien ne part tant qu'il reste une
    /// anomalie bloquante.
    func preflight(batchID: UUID) async throws -> [PreflightIssue]
    /// Journalise une tentative d'envoi. Le serveur rejoue le contrôle : une
    /// tentative acceptée ne s'enregistre pas sur un fichier fautif.
    @discardableResult
    func recordTransmission(batchID: UUID, transport: String, accepted: Bool,
                            remoteMessageID: String, errorCode: String,
                            errorMessage: String) async throws -> TransmissionAttemptDTO
    /// Reprend un lot rejeté dans un lot neuf : le Frontal refuse un rang de lot
    /// déjà reçu pendant ses 160 jours de rétention.
    @discardableResult
    func repackage(batchID: UUID, reason: String) async throws -> TransmissionBatchDTO

    func cndaTestPlan() async throws -> [CndaTestPlanRowDTO]

    /// Les cas passants du cahier, préremplissables pendant le pré-examen.
    func cndaCaseCatalog() async throws -> [CndaCaseDTO]
    /// Prérempli un BROUILLON depuis un cas. Attestation, signatures,
    /// validation, lot et fichier restent à faire — comme après une saisie
    /// partie de zéro. Refusé en mode examen.
    @discardableResult
    func prepareCase(caseCode: String, title: String) async throws -> Bool

    /// Les factures de transport de la société, pour les rattacher à un cas.
    func transportInvoices() async throws -> [InvoiceSummaryDTO]
    func invoiceTransports(invoiceID: UUID) async throws -> [InvoiceTransportDTO]
    @discardableResult
    func linkTestCase(caseCode: String, invoiceID: UUID) async throws -> Bool
    @discardableResult
    func unlinkTestCase(caseCode: String) async throws -> Bool
}

/// Un trajet porté par une facture, et l'état de son attestation.
///
/// L'attestation de fin de transport se recueille par trajet, pas par facture :
/// c'est ce que contrôle `b2_invoice_readiness`, et c'est donc ce que l'écran de
/// préparation doit montrer, trajet par trajet.
struct InvoiceTransportDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let legPosition: Int
    let scheduledAt: String?
    let origin: String
    let destination: String
    let isAttested: Bool
}

/// Ce qu'il faut d'une facture pour la reconnaître dans une liste.
struct InvoiceSummaryDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let number: String
    let title: String
    let status: String
    /// Texte, et non `Date` : `issued_on` est une date simple — « 2025-07-01 » —
    /// que le décodeur du SDK, réglé pour des horodatages, refuse.
    let issuedOn: String?

    enum CodingKeys: String, CodingKey {
        case id, number, title, status
        case issuedOn = "issued_on"
    }
}

/// Une tentative d'envoi, telle que le journal la conserve.
struct TransmissionAttemptDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let batchID: UUID
    let transport: String
    let attemptNumber: Int
    let status: String
    let remoteMessageID: String
    let errorCode: String
    let errorMessage: String

    enum CodingKeys: String, CodingKey {
        case id, transport, status
        case batchID = "batch_id"
        case attemptNumber = "attempt_number"
        case remoteMessageID = "remote_message_id"
        case errorCode = "error_code"
        case errorMessage = "error_message"
    }
}

@MainActor
final class SupabaseBillingRepository: BillingRepository {
    /// PostgREST distingue deux formes de retour, et les confondre fait échouer
    /// le décodage : une fonction `returns table` livre un TABLEAU, une
    /// fonction qui renvoie un type composite livre un OBJET. Les deux sont
    /// utilisées ici, délibérément — la première pour les collections, la
    /// seconde pour les commandes qui rendent la ligne qu'elles ont écrite.
    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    func issues(invoiceID: UUID) async throws -> [InvoiceIssue] {
        do {
            return try await client
                .rpc("b2_invoice_readiness", params: ["p_invoice_id": invoiceID.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func pricing(invoiceID: UUID) async throws -> [InvoiceLineDTO] {
        do {
            return try await client
                .rpc("compute_invoice_pricing", params: ["p_invoice_id": invoiceID.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    @discardableResult
    func applyPricing(invoiceID: UUID) async throws -> [InvoiceLineDTO] {
        do {
            return try await client
                .rpc("apply_invoice_pricing", params: ["p_invoice_id": invoiceID.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    /// Renvoie `true` si la facture est désormais figée.
    ///
    /// Le serveur revérifie tout : les droits, les sources, les montants et les
    /// signatures. Un contrôle client ne dispense jamais de cet appel.
    @discardableResult
    func validate(invoiceID: UUID) async throws -> Bool {
        do {
            let row: ValidatedInvoiceDTO = try await client
                .rpc("validate_invoice", params: ["p_invoice_id": invoiceID.uuidString.lowercased()])
                .execute()
                .value
            return row.validatedAt != nil
        } catch { throw translate(error) }
    }

    func batches() async throws -> [TransmissionBatchDTO] {
        do {
            return try await client
                .from("transmission_batches")
                .select("id,number,status,prepared_at,sent_at")
                .order("prepared_at", ascending: false)
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func createBatch(invoiceIDs: [UUID]) async throws -> TransmissionBatchDTO {
        do {
            return try await client
                .rpc("create_transmission_batch",
                     params: ["p_invoice_ids": invoiceIDs.map { $0.uuidString.lowercased() }])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func buildFile(batchID: UUID) async throws -> TransmissionFileDTO {
        do {
            return try await client
                .rpc("build_b2_file", params: ["p_batch_id": batchID.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func file(batchID: UUID) async throws -> TransmissionFileDTO? {
        do {
            let rows: [TransmissionFileDTO] = try await client
                .from("transmission_files")
                .select("id,batch_id,filename,content,sha256,record_count,total_cents,is_test")
                .eq("batch_id", value: batchID.uuidString.lowercased())
                .limit(1)
                .execute()
                .value
            return rows.first
        } catch { throw translate(error) }
    }

    @discardableResult
    func markSent(batchID: UUID) async throws -> TransmissionBatchDTO {
        do {
            return try await client
                .rpc("set_transmission_batch_status",
                     params: ["p_batch_id": batchID.uuidString.lowercased(), "p_status": "envoye"])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func technicalTestFile(batchID: UUID) async throws -> TechnicalTestFileDTO {
        do {
            // `returns table` livre un TABLEAU, même pour une ligne unique.
            let rows: [TechnicalTestFileDTO] = try await client
                .rpc("b2_technical_test_file", params: ["p_batch_id": batchID.uuidString.lowercased()])
                .execute()
                .value
            guard let first = rows.first else { throw BillingError.fileMissing }
            return first
        } catch { throw translate(error) }
    }

    func returnFiles() async throws -> [ReturnFileDTO] {
        do {
            return try await client
                .from("return_files")
                .select("id,kind,reference,filename,content,batch_id,invoice_id,"
                        + "received_at,acknowledged_at,parsed,parse_error_code,parse_error_message")
                .order("received_at", ascending: false)
                .execute()
                .value
        } catch { throw translate(error) }
    }

    @discardableResult
    func importReturnFile(filename: String, content: String,
                          kind: String?, reference: String) async throws -> ReturnFileDTO {
        do {
            // La clé est OMISE quand la nature est inconnue : `p_kind` est une
            // énumération, et une chaîne vide s'y casserait. Son absence laisse
            // le serveur proposer un classement, ce qu'il sait faire.
            var params: [String: String] = [
                "p_filename": filename, "p_content": content, "p_reference": reference
            ]
            if let kind, !kind.isEmpty { params["p_kind"] = kind }

            return try await client
                .rpc("import_return_file", params: params)
                .execute()
                .value
        } catch { throw translate(error) }
    }

    @discardableResult
    func acknowledgeReturnFile(id: UUID) async throws -> ReturnFileDTO {
        do {
            return try await client
                .rpc("acknowledge_return_file", params: ["p_return_file_id": id.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func batchesAwaitingReturn() async throws -> [BatchAwaitingReturnDTO] {
        do {
            return try await client.rpc("batches_awaiting_return").execute().value
        } catch { throw translate(error) }
    }

    func securedBillingData() async throws -> [SecuredDataDTO] {
        do {
            return try await client.rpc("secured_billing_data").execute().value
        } catch { throw translate(error) }
    }

    func tariffHistory() async throws -> [TariffHistoryDTO] {
        do {
            return try await client.rpc("tariff_referential_history").execute().value
        } catch { throw translate(error) }
    }

    func preflight(batchID: UUID) async throws -> [PreflightIssue] {
        do {
            return try await client
                .rpc("b2_file_preflight", params: ["p_batch_id": batchID.uuidString.lowercased()])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    @discardableResult
    func recordTransmission(batchID: UUID, transport: String, accepted: Bool,
                            remoteMessageID: String, errorCode: String,
                            errorMessage: String) async throws -> TransmissionAttemptDTO {
        do {
            return try await client
                .rpc("record_transmission_attempt", params: [
                    "p_batch_id": batchID.uuidString.lowercased(),
                    "p_transport": transport,
                    "p_status": accepted ? "accepte" : "erreur",
                    "p_remote_message_id": remoteMessageID,
                    "p_error_code": errorCode,
                    "p_error_message": errorMessage
                ])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    @discardableResult
    func repackage(batchID: UUID, reason: String) async throws -> TransmissionBatchDTO {
        do {
            return try await client
                .rpc("repackage_batch", params: [
                    "p_batch_id": batchID.uuidString.lowercased(),
                    "p_reason": reason
                ])
                .execute()
                .value
        } catch { throw translate(error) }
    }

    func cndaTestPlan() async throws -> [CndaTestPlanRowDTO] {
        do {
            return try await client.rpc("cnda_test_plan").execute().value
        } catch { throw translate(error) }
    }

    func transportInvoices() async throws -> [InvoiceSummaryDTO] {
        do {
            return try await client
                .from("invoices")
                .select("id,number,title,status,issued_on")
                .eq("kind", value: "transport")
                .order("issued_on", ascending: false)
                .limit(200)
                .execute()
                .value
        } catch { throw translate(error) }
    }

    /// Les trajets d'une facture, avec l'attestation déjà recueillie ou non.
    ///
    /// L'attestation pend à `transport_jobs`, pas à la facture : l'imbrication
    /// PostgREST la ramène en une seule requête, sans fonction serveur de plus.
    func invoiceTransports(invoiceID: UUID) async throws -> [InvoiceTransportDTO] {
        struct Ligne: Decodable {
            let legPosition: Int
            let transportJobID: UUID
            let job: Trajet

            struct Trajet: Decodable {
                let origin: String?
                let destination: String?
                let scheduledAt: String?
                let attestations: [Attestation]

                struct Attestation: Decodable { let id: UUID }

                enum CodingKeys: String, CodingKey {
                    case origin = "origin_address"
                    case destination = "destination_address"
                    case scheduledAt = "scheduled_at"
                    case attestations = "transport_attestations"
                }
            }

            enum CodingKeys: String, CodingKey {
                case legPosition = "leg_position"
                case transportJobID = "transport_job_id"
                case job = "transport_jobs"
            }
        }

        do {
            let lignes: [Ligne] = try await client
                .from("invoice_transports")
                .select("""
                    leg_position,transport_job_id,\
                    transport_jobs!inner(origin_address,destination_address,scheduled_at,\
                    transport_attestations(id))
                    """)
                .eq("invoice_id", value: invoiceID.uuidString.lowercased())
                .order("leg_position", ascending: true)
                .execute()
                .value

            return lignes.map { ligne in
                InvoiceTransportDTO(
                    id: ligne.transportJobID,
                    legPosition: ligne.legPosition,
                    scheduledAt: ligne.job.scheduledAt,
                    origin: ligne.job.origin ?? "",
                    destination: ligne.job.destination ?? "",
                    isAttested: !ligne.job.attestations.isEmpty
                )
            }
        } catch { throw translate(error) }
    }

    @discardableResult
    func linkTestCase(caseCode: String, invoiceID: UUID) async throws -> Bool {
        do {
            _ = try await client
                .rpc("link_cnda_test_case", params: [
                    "p_case_code": caseCode,
                    "p_invoice_id": invoiceID.uuidString.lowercased(),
                    "p_notes": ""
                ])
                .execute()
            return true
        } catch { throw translate(error) }
    }

    @discardableResult
    func unlinkTestCase(caseCode: String) async throws -> Bool {
        do {
            _ = try await client
                .rpc("unlink_cnda_test_case", params: ["p_case_code": caseCode])
                .execute()
            return true
        } catch { throw translate(error) }
    }

    func cndaCaseCatalog() async throws -> [CndaCaseDTO] {
        do {
            return try await client.rpc("cnda_case_catalog").execute().value
        } catch { throw translate(error) }
    }

    @discardableResult
    func prepareCase(caseCode: String, title: String) async throws -> Bool {
        do {
            _ = try await client
                .rpc("cnda_prepare_case", params: [
                    "p_case_code": caseCode, "p_title": title
                ])
                .execute()
            return true
        } catch { throw translate(error) }
    }

    func layoutGaps() async throws -> [B2LayoutGap] {
        do {
            return try await client.rpc("b2_layout_gaps").execute().value
        } catch { throw translate(error) }
    }

    private func translate(_ error: Error) -> Error {
        if error is BillingError { return error }
        if RemoteErrorMapper.isOffline(error) { return BillingError.unavailable }
        if let postgrest = error as? PostgrestError {
            switch postgrest.hint {
            case "invoice_incomplete":   return BillingError.incomplete(blocking: 1)
            case "b2_file_missing":      return BillingError.fileMissing
            case "batch_too_old":        return BillingError.batchTooOld
            case "test_number_in_production": return BillingError.testNumberInProduction
            case "shared_refusal_excludes_third_party":
                return BillingError.sharedRefusalExcludesThirdParty
            case "preflight_failed":          return BillingError.preflightFailed
            case "batch_never_sent":          return BillingError.batchNeverSent
            case "batch_accepted":            return BillingError.batchAccepted
            case "batch_not_rejected":        return BillingError.batchNotRejected
            case "unknown_test_case":         return BillingError.unknownTestCase
            case "cnda_exam_mode":            return BillingError.cndaExamMode
            case "case_referential_incomplete": return BillingError.caseReferentialIncomplete
            default: break
            }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message
            )
        }
        return error
    }
}

/// Projection minimale du retour de `validate_invoice`.
private struct ValidatedInvoiceDTO: Codable {
    let validatedAt: Date?
    enum CodingKeys: String, CodingKey { case validatedAt = "validated_at" }
}

/// Dépôt hors ligne : il refuse, il ne devine pas.
///
/// La facturation B2 ne peut pas se faire sans le barème conventionnel ni les
/// contrôles serveur. Rendre un montant approximatif serait pire que ne rien
/// rendre : il finirait sur un document réglementaire.
@MainActor
final class UnavailableBillingRepository: BillingRepository {
    func issues(invoiceID: UUID) throws -> [InvoiceIssue] { throw BillingError.unavailable }
    func pricing(invoiceID: UUID) throws -> [InvoiceLineDTO] { throw BillingError.unavailable }
    func applyPricing(invoiceID: UUID) throws -> [InvoiceLineDTO] { throw BillingError.unavailable }
    func validate(invoiceID: UUID) throws -> Bool { throw BillingError.unavailable }
    func batches() throws -> [TransmissionBatchDTO] { throw BillingError.unavailable }
    func createBatch(invoiceIDs: [UUID]) throws -> TransmissionBatchDTO { throw BillingError.unavailable }
    func buildFile(batchID: UUID) throws -> TransmissionFileDTO { throw BillingError.unavailable }
    func file(batchID: UUID) throws -> TransmissionFileDTO? { throw BillingError.unavailable }
    func markSent(batchID: UUID) throws -> TransmissionBatchDTO { throw BillingError.unavailable }
    func layoutGaps() throws -> [B2LayoutGap] { throw BillingError.unavailable }

    // Le test technique, les retours et la traçabilité vivent tous sur le
    // serveur : hors ligne, il n'y a rien à en dire qui soit vrai.
    func technicalTestFile(batchID: UUID) throws -> TechnicalTestFileDTO {
        throw BillingError.unavailable
    }
    func returnFiles() throws -> [ReturnFileDTO] { throw BillingError.unavailable }
    @discardableResult
    func importReturnFile(filename: String, content: String,
                          kind: String?, reference: String) throws -> ReturnFileDTO {
        throw BillingError.unavailable
    }
    @discardableResult
    func acknowledgeReturnFile(id: UUID) throws -> ReturnFileDTO { throw BillingError.unavailable }
    func batchesAwaitingReturn() throws -> [BatchAwaitingReturnDTO] { throw BillingError.unavailable }
    func securedBillingData() throws -> [SecuredDataDTO] { throw BillingError.unavailable }
    func tariffHistory() throws -> [TariffHistoryDTO] { throw BillingError.unavailable }
    func preflight(batchID: UUID) throws -> [PreflightIssue] { throw BillingError.unavailable }
    @discardableResult
    func recordTransmission(batchID: UUID, transport: String, accepted: Bool,
                            remoteMessageID: String, errorCode: String,
                            errorMessage: String) throws -> TransmissionAttemptDTO {
        throw BillingError.unavailable
    }
    @discardableResult
    func repackage(batchID: UUID, reason: String) throws -> TransmissionBatchDTO {
        throw BillingError.unavailable
    }
    func cndaTestPlan() throws -> [CndaTestPlanRowDTO] { throw BillingError.unavailable }
    func cndaCaseCatalog() throws -> [CndaCaseDTO] { throw BillingError.unavailable }
    @discardableResult
    func prepareCase(caseCode: String, title: String) throws -> Bool {
        throw BillingError.unavailable
    }
    func transportInvoices() throws -> [InvoiceSummaryDTO] { throw BillingError.unavailable }
    func invoiceTransports(invoiceID: UUID) throws -> [InvoiceTransportDTO] { throw BillingError.unavailable }
    @discardableResult
    func linkTestCase(caseCode: String, invoiceID: UUID) throws -> Bool {
        throw BillingError.unavailable
    }
    @discardableResult
    func unlinkTestCase(caseCode: String) throws -> Bool { throw BillingError.unavailable }
}
