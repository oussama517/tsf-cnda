import Foundation
import Supabase

/// Le document 606b produit pour une facture.
struct InvoiceDocumentDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let invoiceID: UUID
    let kind: String
    let sheetNumber: Int
    let storagePath: String
    let sha256: String
    let pageCount: Int
    let byteSize: Int

    enum CodingKeys: String, CodingKey {
        case id, kind, sha256
        case invoiceID = "invoice_id"
        case sheetNumber = "sheet_number"
        case storagePath = "storage_path"
        case pageCount = "page_count"
        case byteSize = "byte_size"
    }
}

enum DocumentError: LocalizedError, Equatable {
    case unavailable
    case invoiceNotValidated
    case uploadFailed
    case digestMismatch

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Le serveur TSF est injoignable : la facture ne peut pas être produite hors ligne."
        case .invoiceNotValidated:
            "Seule une facture validée porte un document."
        case .uploadFailed:
            "Le document a été produit mais n’a pas pu être déposé."
        case .digestMismatch:
            "Le document déposé ne correspond pas à celui qui a été produit."
        }
    }
}

/// Production et consultation du document 606b.
///
/// L'ordre des opérations n'est pas indifférent. Le serveur calcule le chemin
/// de stockage, préfixé par la société : le déposer avant de l'enregistrer
/// obligerait le client à inventer ce chemin, et donc à décider où écrit une
/// autre société.
@MainActor
protocol B2DocumentRepository {
    func snapshot(invoiceID: UUID) async throws -> B2InvoiceSnapshot
    @discardableResult func produce(invoiceID: UUID) async throws -> InvoiceDocumentDTO
    func documents(invoiceID: UUID) async throws -> [InvoiceDocumentDTO]
    func signedURL(for document: InvoiceDocumentDTO, expiresIn seconds: Int) async throws -> URL
}

@MainActor
final class SupabaseB2DocumentRepository: B2DocumentRepository {
    static let bucket = "invoice-documents"
    /// Les deux seules valeurs de `public.invoice_document_kind`.
    ///
    /// Le document produit ici porte la page principale ET ses annexes dans un
    /// seul PDF : il est donc « principal ». `annexe` reste disponible pour un
    /// feuillet conservé séparément.
    static let principalKind = "principal"
    static let annexKind = "annexe"

    private let client: SupabaseClient
    private let renderer: B2FormRenderer

    init(client: SupabaseClient, renderer: B2FormRenderer) {
        self.client = client
        self.renderer = renderer
    }

    func snapshot(invoiceID: UUID) async throws -> B2InvoiceSnapshot {
        do {
            let decoder = JSONDecoder()
            // Le serveur date en ISO 8601 avec fractions de seconde ; le
            // décodeur par défaut les refuse et échouerait sur `generated_at`.
            decoder.dateDecodingStrategy = .custom { decoder in
                let raw = try decoder.singleValueContainer().decode(String.self)
                if let date = Self.fractional.date(from: raw) { return date }
                if let date = Self.plain.date(from: raw) { return date }
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "Date non ISO 8601 : \(raw)")
            }
            let response = try await client
                .rpc("b2_invoice_payload", params: ["p_invoice_id": invoiceID.uuidString.lowercased()])
                .execute()
            return try decoder.decode(B2InvoiceSnapshot.self, from: response.data)
        } catch { throw translate(error) }
    }

    @discardableResult
    func produce(invoiceID: UUID) async throws -> InvoiceDocumentDTO {
        let snapshot = try await snapshot(invoiceID: invoiceID)
        // Le rendu est local et pur : aucune donnée ne repart au serveur avant
        // que le document ne soit produit et vérifié.
        // Une facture signée par le transporteur ne s'imprime jamais sans son
        // tracé : le téléchargement qui échoue interrompt la production.
        var carrierSignature: Data?
        if let digest = snapshot.companySignature?.signatureSHA256 {
            carrierSignature = try await signatureImage(sha256: digest)
        }
        let output = try renderer.render(snapshot, carrierSignaturePNG: carrierSignature)

        let document: InvoiceDocumentDTO
        do {
            // « principal », et non « facture » : l'énumération serveur
            // `invoice_document_kind` ne connaît que `principal` et `annexe`.
            // Une autre valeur fait échouer l'appel en 22P02, sans que le
            // message dise lequel des six paramètres est en cause.
            document = try await client.rpc("register_invoice_document", params: [
                "p_invoice_id": AnyJSON.string(invoiceID.uuidString.lowercased()),
                "p_kind": AnyJSON.string(Self.principalKind),
                "p_sheet_number": AnyJSON.integer(1),
                "p_sha256": AnyJSON.string(output.sha256),
                "p_page_count": AnyJSON.integer(output.pageCount),
                "p_byte_size": AnyJSON.integer(output.pdf.count)
            ]).execute().value
        } catch { throw translate(error) }

        do {
            _ = try await client.storage
                .from(Self.bucket)
                .upload(document.storagePath, data: output.pdf,
                        options: FileOptions(contentType: "application/pdf", upsert: true))
        } catch {
            throw DocumentError.uploadFailed
        }

        // L'empreinte enregistrée doit être celle du fichier déposé, sinon le
        // document conservé ne prouverait pas ce qui a été transmis.
        guard document.sha256 == output.sha256 else { throw DocumentError.digestMismatch }
        return document
    }

    /// Le tracé privé du transporteur, retrouvé par son empreinte sous RLS.
    private func signatureImage(sha256: String) async throws -> Data {
        struct Row: Decodable { let storage_path: String }
        do {
            let rows: [Row] = try await client
                .from("signature_assets")
                .select("storage_path")
                .eq("sha256", value: sha256)
                .eq("kind", value: SignatureAssetKind.carrierSignature.rawValue)
                .limit(1)
                .execute()
                .value
            guard let path = rows.first?.storage_path else {
                throw B2RenderError.carrierSignatureMismatch
            }
            return try await client.storage
                .from(SupabaseSignatureAssetRepository.bucket)
                .download(path: path)
        } catch let error as B2RenderError {
            throw error
        } catch { throw translate(error) }
    }

    func documents(invoiceID: UUID) async throws -> [InvoiceDocumentDTO] {
        do {
            return try await client
                .from("invoice_documents")
                .select("id,invoice_id,kind,sheet_number,storage_path,sha256,page_count,byte_size")
                .eq("invoice_id", value: invoiceID.uuidString.lowercased())
                .order("sheet_number")
                .execute()
                .value
        } catch { throw translate(error) }
    }

    /// Une URL signée COURTE : la facture porte le NIR et l'identité du
    /// bénéficiaire, et une URL longue circulerait plus longtemps que le besoin.
    func signedURL(for document: InvoiceDocumentDTO, expiresIn seconds: Int = 120) async throws -> URL {
        do {
            return try await client.storage
                .from(Self.bucket)
                .createSignedURL(path: document.storagePath, expiresIn: seconds)
        } catch { throw translate(error) }
    }

    // MARK: - Traduction des erreurs

    private nonisolated static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private func translate(_ error: Error) -> Error {
        if error is DocumentError { return error }
        if RemoteErrorMapper.isOffline(error) { return DocumentError.unavailable }
        if let postgrest = error as? PostgrestError {
            switch postgrest.hint {
            case "invoice_not_validated": return DocumentError.invoiceNotValidated
            case "not_authenticated":     return DocumentError.unavailable
            default: break
            }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message
            )
        }
        return error
    }
}

/// Le dépôt hors ligne : il refuse, il n'approxime pas.
///
/// Produire une facture réglementaire sans le serveur reviendrait à décider
/// localement de sa complétude et de ses montants, que le cahier des charges
/// range parmi les données non forçables.
@MainActor
final class UnavailableB2DocumentRepository: B2DocumentRepository {
    func snapshot(invoiceID: UUID) async throws -> B2InvoiceSnapshot { throw DocumentError.unavailable }
    @discardableResult
    func produce(invoiceID: UUID) async throws -> InvoiceDocumentDTO { throw DocumentError.unavailable }
    func documents(invoiceID: UUID) async throws -> [InvoiceDocumentDTO] { throw DocumentError.unavailable }
    func signedURL(for document: InvoiceDocumentDTO, expiresIn seconds: Int) async throws -> URL {
        throw DocumentError.unavailable
    }
}
