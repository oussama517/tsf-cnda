import Foundation
import Supabase
import CryptoKit
import UIKit

/// Un tracé de signature enregistré côté serveur.
///
/// Le chemin est construit par le SERVEUR, préfixé par la société : le laisser
/// au client reviendrait à le laisser décider où écrit une autre société.
struct SignatureAssetDTO: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: String
    let storagePath: String
    let sha256: String
    let byteSize: Int

    enum CodingKeys: String, CodingKey {
        case id, kind, sha256
        case storagePath = "storage_path"
        case byteSize = "byte_size"
    }
}

/// Les trois natures d'actif, telles que l'énumération serveur les connaît.
///
/// Elles sont DISTINCTES et ne se remplacent pas : le cachet permanent de la
/// société ne vaut pas signature du transporteur, et la signature du
/// transporteur ne vaut pas attestation du patient.
enum SignatureAssetKind: String, Sendable, CaseIterable {
    case patientAttestation = "attestation_patient"
    case carrierSignature = "signature_transporteur"
    case companyStamp = "cachet_societe"
}

/// Un dépôt refusé, avec la raison que le serveur a donnée.
struct SignatureUploadFailure: LocalizedError {
    let underlying: Error

    var errorDescription: String? {
        "La signature n’a pas pu être déposée : \(underlying.localizedDescription)"
    }
}

enum SignatureError: LocalizedError, Equatable {
    case unavailable
    case emptyStroke
    case renderFailed
    case uploadFailed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Le serveur TSF est injoignable : la signature ne peut pas être enregistrée."
        case .emptyStroke:
            "Aucun tracé n’a été recueilli."
        case .renderFailed:
            "Le tracé n’a pas pu être converti en image."
        case .uploadFailed:
            "La signature n’a pas pu être déposée."
        }
    }
}

/// Conversion d'un tracé en image, isolée et testable.
///
/// Fonction PURE : elle ne connaît ni le réseau, ni le stockage, ni le store
/// d'interface. Elle reçoit des points et rend un PNG, ce qui permet d'éprouver
/// le rendu sans ouvrir de session.
enum SignatureRasteriser {
    /// La taille du PNG produit. Assez grande pour rester lisible à
    /// l'impression du 606b, assez petite pour tenir sous la limite du bucket.
    static let canvas = CGSize(width: 600, height: 200)

    /// Rend les tracés en PNG sur fond TRANSPARENT.
    ///
    /// Un fond opaque masquerait le libellé imprimé sous la case de signature
    /// du formulaire.
    static func png(strokes: [[CGPoint]], size: CGSize = canvas) -> Data? {
        let drawable = strokes.filter { $0.count > 1 }
        guard !drawable.isEmpty else { return nil }

        // Les points arrivent dans le repère de la vue de saisie, dont la
        // taille varie selon l'appareil. On les ramène dans le carré de rendu
        // pour que la signature occupe la même place quel que soit l'iPhone.
        let all = drawable.flatMap { $0 }
        let minX = all.map(\.x).min() ?? 0
        let maxX = all.map(\.x).max() ?? 1
        let minY = all.map(\.y).min() ?? 0
        let maxY = all.map(\.y).max() ?? 1
        let spanX = max(maxX - minX, 1)
        let spanY = max(maxY - minY, 1)
        let margin: CGFloat = 12
        let scale = min((size.width - 2 * margin) / spanX, (size.height - 2 * margin) / spanY)
        let offsetX = (size.width - spanX * scale) / 2
        let offsetY = (size.height - spanY * scale) / 2

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1

        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineWidth(2.5)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for stroke in drawable {
                let mapped = stroke.map {
                    CGPoint(x: ($0.x - minX) * scale + offsetX,
                            y: ($0.y - minY) * scale + offsetY)
                }
                cg.beginPath()
                cg.move(to: mapped[0])
                for point in mapped.dropFirst() { cg.addLine(to: point) }
                cg.strokePath()
            }
        }
        return image.pngData()
    }
}

/// Enregistrement des tracés de signature.
///
/// L'ordre n'est pas indifférent : le serveur construit le chemin, l'appareil
/// y dépose ensuite le fichier. L'inverse obligerait le client à inventer un
/// chemin, donc à choisir dans quel dossier de société il écrit.
@MainActor
protocol SignatureAssetRepository {
    func register(kind: SignatureAssetKind, strokes: [[CGPoint]]) async throws -> SignatureAssetDTO
    func attest(transportID: UUID, place: String, on date: Date,
                assetID: UUID?, signatureImpossible: Bool,
                sharedTransportRefused: Bool) async throws
    func signAsCarrier(invoiceID: UUID, assetID: UUID, place: String?) async throws
    /// Attestation de l'assuré portée par la facture : lieu, date, puis le
    /// tracé ou l'impossibilité de signer. Le formulaire imprime deux « Fait à
    /// / Le » : celui-ci est celui de l'assuré, pas celui de l'entreprise.
    func signAsInsured(invoiceID: UUID, assetID: UUID?, signatureImpossible: Bool,
                       place: String, on date: Date) async throws
}

@MainActor
final class SupabaseSignatureAssetRepository: SignatureAssetRepository {
    static let bucket = "signature-assets"

    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    func register(kind: SignatureAssetKind, strokes: [[CGPoint]]) async throws -> SignatureAssetDTO {
        guard !strokes.filter({ $0.count > 1 }).isEmpty else { throw SignatureError.emptyStroke }
        guard let png = SignatureRasteriser.png(strokes: strokes) else {
            throw SignatureError.renderFailed
        }
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()

        let asset: SignatureAssetDTO
        do {
            asset = try await client.rpc("register_signature_asset", params: [
                "p_kind": AnyJSON.string(kind.rawValue),
                "p_sha256": AnyJSON.string(digest),
                "p_byte_size": AnyJSON.integer(png.count)
            ]).execute().value
        } catch { throw translate(error) }

        do {
            // PAS d'`upsert`, délibérément.
            //
            // Un dépôt en upsert s'exécute comme `insert … on conflict do
            // update` et réclame donc une policy UPDATE, que le bucket refuse :
            // la table `signature_assets` est immuable, et laisser le fichier
            // réinscriptible ferait diverger l'empreinte enregistrée du tracé
            // réellement stocké. Or l'empreinte est précisément ce qui rattache
            // une signature à la facture qu'elle signe.
            _ = try await client.storage
                .from(Self.bucket)
                .upload(asset.storagePath, data: png,
                        options: FileOptions(contentType: "image/png"))
        } catch {
            // Le même tracé recueilli deux fois porte le même nom de fichier,
            // puisque ce nom EST l'empreinte de son contenu : le conflit
            // signifie « déjà déposé, à l'identique », pas un échec.
            guard Self.isDuplicate(error) else {
                // La cause est sinon CONSERVÉE. La remplacer par un message
                // générique rendait indiscernables un refus de policy, un
                // dépassement de taille et une panne réseau — trois causes aux
                // remèdes opposés.
                throw SignatureUploadFailure(underlying: error)
            }
        }
        return asset
    }

    func attest(transportID: UUID, place: String, on date: Date,
                assetID: UUID?, signatureImpossible: Bool,
                sharedTransportRefused: Bool) async throws {
        var params: [String: AnyJSON] = [
            "p_transport_job_id": .string(transportID.uuidString.lowercased()),
            "p_place": .string(place),
            "p_attested_on": .string(Self.day.string(from: date)),
            "p_signature_impossible": .bool(signatureImpossible),
            "p_shared_transport_refused": .bool(sharedTransportRefused)
        ]
        if let assetID {
            params["p_signature_asset_id"] = .string(assetID.uuidString.lowercased())
        }
        do {
            _ = try await client.rpc("attest_transport", params: params).execute()
        } catch { throw translate(error) }
    }

    func signAsCarrier(invoiceID: UUID, assetID: UUID, place: String?) async throws {
        var params: [String: AnyJSON] = [
            "p_invoice_id": .string(invoiceID.uuidString.lowercased()),
            "p_signature_asset_id": .string(assetID.uuidString.lowercased())
        ]
        if let place, !place.trimmed.isEmpty { params["p_place"] = .string(place.trimmed) }
        do {
            _ = try await client.rpc("sign_invoice_as_carrier", params: params).execute()
        } catch { throw translate(error) }
    }

    func signAsInsured(invoiceID: UUID, assetID: UUID?, signatureImpossible: Bool,
                       place: String, on date: Date) async throws {
        var params: [String: AnyJSON] = [
            "p_invoice_id": .string(invoiceID.uuidString.lowercased()),
            "p_signature_impossible": .bool(signatureImpossible),
            "p_place": .string(place.trimmed),
            "p_attested_on": .string(Self.day.string(from: date))
        ]
        if let assetID {
            params["p_signature_asset_id"] = .string(assetID.uuidString.lowercased())
        }
        do {
            _ = try await client.rpc("sign_invoice_as_insured", params: params).execute()
        } catch { throw translate(error) }
    }

    /// Le fichier existe déjà, avec le même contenu.
    private nonisolated static func isDuplicate(_ error: Error) -> Bool {
        if let storage = error as? StorageError {
            if storage.statusCode == "409" { return true }
            let text = (storage.error ?? "") + " " + storage.message
            return text.localizedCaseInsensitiveContains("exists")
                || text.localizedCaseInsensitiveContains("duplicate")
        }
        return false
    }

    private nonisolated static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func translate(_ error: Error) -> Error {
        if error is SignatureError { return error }
        if RemoteErrorMapper.isOffline(error) { return SignatureError.unavailable }
        if let postgrest = error as? PostgrestError {
            if postgrest.hint == "not_authenticated" { return SignatureError.unavailable }
            return RemoteErrorMapper.failure(
                hint: postgrest.hint, code: postgrest.code, message: postgrest.message)
        }
        return error
    }
}

/// Hors ligne, la signature refuse d'être enregistrée.
///
/// Une signature conservée localement en attendant le réseau serait une
/// signature dont personne ne peut prouver la date : c'est précisément ce que
/// l'empreinte serveur établit.
@MainActor
final class UnavailableSignatureAssetRepository: SignatureAssetRepository {
    func register(kind: SignatureAssetKind, strokes: [[CGPoint]]) async throws -> SignatureAssetDTO {
        throw SignatureError.unavailable
    }
    func attest(transportID: UUID, place: String, on date: Date,
                assetID: UUID?, signatureImpossible: Bool,
                sharedTransportRefused: Bool) async throws {
        throw SignatureError.unavailable
    }
    func signAsInsured(invoiceID: UUID, assetID: UUID?, signatureImpossible: Bool,
                       place: String, on date: Date) async throws {
        throw SignatureError.unavailable
    }
    func signAsCarrier(invoiceID: UUID, assetID: UUID, place: String?) async throws {
        throw SignatureError.unavailable
    }
}
