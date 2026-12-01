import Foundation
import PDFKit
import CryptoKit
import UIKit

enum B2RenderError: LocalizedError, Equatable {
    case templateMissing
    case templateTampered(found: String)
    case unknownField(String)
    case missingWidget(String)
    case valueNotApplied(field: String, expected: String, found: String)
    case valueDoesNotFit(field: String, value: String)
    case appearanceMissing(String)
    case flatteningFailed
    case widgetsRemain(Int)
    case unbalancedPricing
    case carrierSignatureMismatch

    var errorDescription: String? {
        switch self {
        case .templateMissing:
            "Le modèle de facture 606b est introuvable dans l’application."
        case let .templateTampered(found):
            "Le modèle de facture n’est pas celui qui a été validé (empreinte \(found.prefix(16))…)."
        case let .unknownField(name):
            "Le champ « \(name) » ne fait pas partie du formulaire 606b."
        case let .missingWidget(name):
            "Le champ « \(name) » est absent du modèle : le formulaire a changé."
        case let .valueNotApplied(field, expected, found):
            "Le champ « \(field) » porte « \(found) » au lieu de « \(expected) »."
        case let .valueDoesNotFit(field, value):
            "« \(value) » ne tient pas dans le champ « \(field) », même au plus petit corps lisible."
        case let .appearanceMissing(name):
            "Le champ « \(name) » n’a pas d’apparence : il resterait invisible à l’impression."
        case .flatteningFailed:
            "L’aplatissement du document a échoué."
        case let .widgetsRemain(count):
            "Le document final contient encore \(count) champ(s) modifiable(s)."
        case .carrierSignatureMismatch:
            "Le tracé de signature du transporteur ne correspond pas à celui enregistré pour cette facture."
        case .unbalancedPricing:
            "La tarification ne se recoupe pas : dépense réelle ≠ part organisme + part assuré."
        }
    }
}

/// Le moteur de rendu du 606b.
///
/// Il reçoit un `B2InvoiceSnapshot` figé et le modèle AcroForm canonique, et
/// rend un PDF APLATI. Il ne lit ni vue, ni store, ni base : tout ce qu'il
/// imprime vient de l'instantané, ce qui rend le document reproductible et son
/// empreinte vérifiable.
///
/// Le chemin est celui de `ACROFORM_FIELD_MAP.md` : remplir, rouvrir, vérifier
/// chaque valeur ET chaque apparence, puis aplatir et re-vérifier qu'il ne
/// reste aucun widget. `/NeedAppearances` n'est jamais tenu pour une preuve.
struct B2FormRenderer {
    /// L'empreinte du seul modèle autorisé. Un modèle substitué produirait une
    /// facture d'apparence correcte et de contenu déplacé.
    static let templateSHA256 = "81ca9ad768cab7e89397511a60127aada684404caebfa44933b32cb40153f916"
    static let formVersion = "606b-09/2025"

    let templateData: Data
    /// Fond officiel plat (sans widgets) : le modèle AcroForm porte des cadres
    /// autour des champs que le formulaire officiel n'a pas.
    let backgroundData: Data?

    /// Charge le modèle embarqué et refuse tout autre fichier.
    init(bundle: Bundle = .main) throws {
        guard let url = bundle.url(forResource: "606b-09-2025-acroform", withExtension: "pdf"),
              let data = try? Data(contentsOf: url) else {
            throw B2RenderError.templateMissing
        }
        try Self.verify(data)
        self.templateData = data
        self.backgroundData = bundle.url(forResource: "606b-09-2025", withExtension: "pdf")
            .flatMap { try? Data(contentsOf: $0) }
    }

    init(templateData: Data, backgroundData: Data? = nil) throws {
        try Self.verify(data: templateData)
        self.templateData = templateData
        self.backgroundData = backgroundData
    }

    private static func verify(_ data: Data) throws { try verify(data: data) }

    private static func verify(data: Data) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == templateSHA256 else {
            throw B2RenderError.templateTampered(found: digest)
        }
    }

    // MARK: - Rendu

    struct Output: Equatable, Sendable {
        let pdf: Data
        let sha256: String
        let pageCount: Int
        let formVersion: String
    }

    /// Produit le document final, aplati et vérifié.
    ///
    /// `carrierSignaturePNG` est le tracé privé du transporteur. Son empreinte
    /// doit être celle que porte l'instantané : un autre tracé est refusé.
    func render(_ snapshot: B2InvoiceSnapshot, carrierSignaturePNG: Data? = nil) throws -> Output {
        var carrierSignature: UIImage?
        if let png = carrierSignaturePNG {
            let found = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
            guard found == snapshot.companySignature?.signatureSHA256,
                  let image = UIImage(data: png) else {
                throw B2RenderError.carrierSignatureMismatch
            }
            carrierSignature = image
        }

        // Le recoupement est refait ici, sur l'instantané reçu : imprimer une
        // facture dont les lignes ne se recoupent pas la rendrait indéfendable
        // devant l'organisme, quelle que soit la faute du serveur.
        guard snapshot.totals.isBalanced, snapshot.lines.allSatisfy(\.isBalanced) else {
            throw B2RenderError.unbalancedPricing
        }

        let interactive = PDFDocument()
        var pageIndex = 0

        let main = try filledPage(
            templateIndex: 0,
            values: B2FormFiller.mainPageValues(for: snapshot),
            allowed: B2FormField.mainPage
        )
        interactive.insert(main, at: pageIndex)
        pageIndex += 1

        for sheet in 0..<snapshot.annexSheetCount {
            // Chaque feuillet part d'une copie NEUVE du modèle : cloner la page
            // déjà remplie ferait partager les mêmes objets d'annotation, et
            // les dix lignes du premier feuillet réapparaîtraient sur le second.
            let annex = try filledPage(
                templateIndex: 1,
                values: B2FormFiller.annexPageValues(for: snapshot, sheet: sheet),
                allowed: B2FormField.annexPage
            )
            interactive.insert(annex, at: pageIndex)
            pageIndex += 1
        }

        let flat = try flatten(interactive, templateIndexes: [0] + Array(repeating: 1, count: snapshot.annexSheetCount),
                               carrierSignature: carrierSignature)
        let digest = SHA256.hash(data: flat).map { String(format: "%02x", $0) }.joined()
        return Output(pdf: flat, sha256: digest,
                      pageCount: interactive.pageCount, formVersion: Self.formVersion)
    }

    // MARK: - Remplissage d'une page

    private func filledPage(templateIndex: Int, values: B2FormValues, allowed: Set<String>) throws -> PDFPage {
        guard let document = PDFDocument(data: templateData),
              let page = document.page(at: templateIndex) else {
            throw B2RenderError.templateMissing
        }

        // Un nom hors contrat est une erreur de programmation, pas une donnée
        // manquante : l'écrire à côté produirait une facture plausible et fausse.
        for name in values.fieldNames where !allowed.contains(name) {
            throw B2RenderError.unknownField(name)
        }

        var widgets: [String: PDFAnnotation] = [:]
        for annotation in page.annotations {
            if let name = annotation.fieldName { widgets[name] = annotation }
        }

        // Le formulaire officiel n'a AUCUN encadré autour des champs : les cadres,
        // pointillés et cases imprimés sont ceux du fond de page. Les bordures et
        // fonds de widgets, repeints à l'aplatissement, ajoutaient des encadrés
        // (CR CNDA du 25/11/2026 : « ne pas rajouter d'encadrés »).
        let noBorder = PDFBorder()
        noBorder.lineWidth = 0
        for widget in widgets.values {
            widget.border = noBorder
            widget.backgroundColor = .clear
            widget.color = .clear
        }

        for (name, value) in values.text {
            guard let widget = widgets[name] else { throw B2RenderError.missingWidget(name) }
            // PDFKit COUPE un texte trop long, sans erreur : le 606b du cas 19
            // imprimait « 14/07/202 », celui du cas 23 perdait son FINESS. Le
            // corps est donc réduit AVANT d'écrire la valeur, jusqu'à ce que le
            // texte tienne ; s'il ne tient pas au plus petit corps, le rendu
            // échoue plutôt que d'imprimer une valeur tronquée.
            var font = widget.font ?? UIFont(name: "Helvetica", size: Self.defaultFontSize)
                ?? .systemFont(ofSize: Self.defaultFontSize)
            // Annexe : la CNDA demande un corps plus grand que celui du modèle.
            if allowed == B2FormField.annexPage, font.pointSize < Self.annexFontSize {
                font = font.withSize(Self.annexFontSize)
            }
            // Le texte d'un champ dont un libellé imprimé occupe le début (« Détail des
            // suppléments locaux : ») ne dispose que de la largeur restante.
            let available = CGSize(width: widget.bounds.width - (Self.labelShift[name]?.dx ?? 0),
                                   height: widget.bounds.height)
            // Le modèle limite ces champs à 100 caractères, ce que le détail des suppléments d'un cas à
            // cinq trajets dépasse (129). Le document final est redessiné par notre propre code : la limite
            // ne protège rien ici et refuserait un détail pourtant complet (CR CNDA du 30/11/2026 : « détail de
            // chaque trajet »). Elle est relevée pour ces deux champs seulement, jusqu'à 400 caractères ;
            // les autres champs gardent leur limite et le refus d'un texte coupé.
            if Self.supplementDetailFields.contains(name), widget.maximumLength > 0,
               value.count > widget.maximumLength, value.count <= Self.supplementDetailLimit {
                widget.maximumLength = value.count
            }
            guard let fit = Self.fit(value, font: font, in: available,
                                     maximumLength: widget.maximumLength) else {
                throw B2RenderError.valueDoesNotFit(field: name, value: value)
            }
            if fit.size != font.pointSize { widget.font = font.withSize(fit.size) }
            if fit.lines > 1 { widget.isMultiline = true }
            widget.widgetStringValue = value
        }
        for name in allowed where B2FormField.checkboxes.contains(name) {
            guard let widget = widgets[name] else { throw B2RenderError.missingWidget(name) }
            widget.buttonWidgetState = values.checked.contains(name) ? .onState : .offState
        }

        // Relecture : ce qui a été demandé doit être ce que le widget porte.
        // PDFKit accepte silencieusement une écriture sur un champ en lecture
        // seule ; sans ce contrôle, la case resterait vide sans erreur.
        for (name, value) in values.text {
            guard let widget = widgets[name] else { throw B2RenderError.missingWidget(name) }
            let found = widget.widgetStringValue ?? ""
            guard found == value else {
                throw B2RenderError.valueNotApplied(field: name, expected: value, found: found)
            }
        }
        for name in values.checked {
            guard let widget = widgets[name], widget.buttonWidgetState == .onState else {
                throw B2RenderError.valueNotApplied(field: name, expected: "cochée", found: "non cochée")
            }
        }

        return page
    }

    // MARK: - Corps du texte

    /// Champs « Détail des suppléments locaux » (page principale et annexe) et leur longueur maximale réelle.
    static let supplementDetailFields: Set<String> = ["detail_supplements_locaux", "annexe_detail_supplements_locaux"]
    static let supplementDetailLimit = 400

    static let defaultFontSize: CGFloat = 7
    static let annexFontSize: CGFloat = 8
    /// En dessous, un chiffre ne se lit plus à l'impression.
    static let minimumFontSize: CGFloat = 3
    /// Les marges que PDFKit laisse autour du texte d'un widget, mesurées sur
    /// le modèle : entre 6 et 7 points en largeur, 8 les couvre ; la hauteur
    /// utile d'une case d'annexe (17,2 points) porte deux lignes à 4 points
    /// mais une seule à 5, ce que rendent 7,5 points de marge et un
    /// interligne de 1,2.
    static let horizontalInset: CGFloat = 5
    static let verticalInset: CGFloat = 3
    static let lineSpacing: CGFloat = 1.2

    struct TextFit: Equatable {
        let size: CGFloat
        let lines: Int
    }

    /// Le plus grand corps, au plus celui du modèle, auquel `text` s'imprime
    /// EN ENTIER dans un widget de taille `bounds` : sur une ligne d'abord,
    /// sur plusieurs si la hauteur de la case le permet. `nil` si rien ne tient.
    ///
    /// Trois constats sur PDFKit, faits sur le modèle 606b :
    ///   · un texte trop long est coupé sans erreur — « 14/07/202 » ;
    ///   · l'apparence d'un champ ne porte qu'un corps ENTIER — 4,4 s'écrit
    ///     « 4 Tf » —, donc seuls des entiers sont proposés ;
    ///   · la longueur maximale du champ (100 caractères) coupe quel que soit
    ///     le corps : une valeur plus longue ne tient jamais.
    static func fit(_ text: String, font: UIFont, in bounds: CGSize, maximumLength: Int = 0) -> TextFit? {
        if maximumLength > 0, text.count > maximumLength { return nil }
        let width = bounds.width - horizontalInset
        var size = font.pointSize.rounded(.down)
        while size >= minimumFontSize {
            let sized = font.withSize(size)
            let attributes: [NSAttributedString.Key: Any] = [.font: sized]
            if (text as NSString).size(withAttributes: attributes).width <= width {
                return TextFit(size: size, lines: 1)
            }
            let capacity = Int(((bounds.height - verticalInset) / (size * lineSpacing)).rounded(.down))
            if capacity >= 2, text.contains(" ") {   // jamais de coupe au milieu d'une date ou d'un nombre
                let height = (text as NSString).boundingRect(
                    with: CGSize(width: width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin], attributes: attributes, context: nil).height
                let lines = Int((height / sized.lineHeight - 0.01).rounded(.up))
                if lines <= capacity { return TextFit(size: size, lines: lines) }
            }
            size -= 1
        }
        return nil
    }

    // MARK: - Aplatissement

    /// Peint les apparences puis supprime tout champ modifiable.
    ///
    /// Un PDF conservant ses widgets reste éditable après transmission : le
    /// document ne prouverait plus rien. On redessine donc chaque page dans un
    /// nouveau contexte, ce qui fixe les apparences, puis on vérifie qu'il ne
    /// reste aucun widget.
    /// « Refus du transport partagé » : le widget du modèle est à x = 549, la case imprimée à x ≈ 415.
    private static let buttonShift: [String: CGFloat] = [
        "refus_transport_partage": -134,
        "annexe_impossibilite_signer": -7,
    ]

    private static let labelShift: [String: (dx: CGFloat, dy: CGFloat)] = [
        // Les dates et numéros à cases ne passent plus par ce décalage : voir `B2DigitBoxes`.
        "centre_paiement_nom_numero": (0, 14),
        "detail_supplements_locaux": (112, 0),
        "annexe_detail_supplements_locaux": (112, 0),
    ]

    private static func drawLine(
        _ value: String, in target: CGRect, attributes: [NSAttributedString.Key: Any], cgContext: CGContext
    ) {
        UIGraphicsPushContext(cgContext)
        (value as NSString).draw(with: target, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        UIGraphicsPopContext()
    }

    /// Un caractère par case : centré sur l'abscisse de sa case, sur la ligne du widget.
    private static func drawBoxedCharacters(
        _ value: String,
        boxes: [(min: CGFloat, max: CGFloat)],
        in rect: CGRect,
        lineY: CGFloat?,
        attributes: [NSAttributedString.Key: Any],
        font: UIFont,
        cgContext: CGContext
    ) {
        // Base du chiffre posée juste au-dessus du trait du bas de la case ; à défaut de mesure,
        // centré sur le champ.
        let y = lineY.map { $0 - B2DigitBoxes.digitGap - font.ascender } ?? rect.midY - font.lineHeight / 2
        UIGraphicsPushContext(cgContext)
        for (index, character) in value.enumerated() {
            let glyph = String(character) as NSString
            let width = glyph.size(withAttributes: attributes).width
            let box = boxes[index]
            glyph.draw(at: CGPoint(x: (box.min + box.max) / 2 - width / 2, y: y),
                       withAttributes: attributes)
        }
        UIGraphicsPopContext()
    }

    /// Dessine texte et coches des widgets, en repère UIKit (origine en haut à gauche).
    private static func drawValues(of widgets: [PDFAnnotation], pageHeight: CGFloat, in cgContext: CGContext) {
        for widget in widgets {
            guard widget.fieldName != nil else { continue }
            var box = widget.bounds
            // Case dont le widget du modèle AcroForm n'est pas sur la case imprimée.
            if let dx = Self.buttonShift[widget.fieldName ?? ""] { box.origin.x += dx }
            var rect = CGRect(x: box.minX, y: pageHeight - box.maxY, width: box.width, height: box.height)
            // Page principale : la coche se pose sur le carré IMPRIMÉ, pas sur le widget du modèle.
            if widget.widgetFieldType == .button, let printed = B2PrintedGeometry.checkboxes[widget.fieldName ?? ""] {
                rect = printed
            }
            if widget.widgetFieldType == .button {
                guard widget.buttonWidgetState == .onState else { continue }
                let inset = min(rect.width, rect.height) * 0.2
                let r = rect.insetBy(dx: inset, dy: inset)
                cgContext.saveGState()
                cgContext.setStrokeColor(UIColor.black.cgColor)
                cgContext.setLineWidth(max(1, min(rect.width, rect.height) * 0.12))
                cgContext.setLineCap(.round)
                cgContext.setLineJoin(.round)
                cgContext.move(to: CGPoint(x: r.minX, y: r.midY))
                cgContext.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
                cgContext.addLine(to: CGPoint(x: r.maxX, y: r.minY))
                cgContext.strokePath()
                cgContext.restoreGState()
            } else if widget.widgetFieldType == .text,
                      let value = widget.widgetStringValue, !value.isEmpty {
                let font = widget.font ?? UIFont(name: "Helvetica", size: defaultFontSize)
                    ?? UIFont.systemFont(ofSize: defaultFontSize)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
                // Champ à cases (NIR, n° de facture, dates, n° AM, RPPS) : un chiffre par case,
                // au centre de SA case (CR CNDA du 30/11/2026).
                if let boxes = B2DigitBoxes.boxes[widget.fieldName ?? ""],
                   value.count <= boxes.count,
                   value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    Self.drawBoxedCharacters(value, boxes: boxes, in: rect,
                                             lineY: B2DigitBoxes.lineY[widget.fieldName ?? ""],
                                             attributes: attributes, font: font, cgContext: cgContext)
                    continue
                }
                let name = widget.fieldName ?? ""
                // Cellule ou cadre imprimé : texte centré verticalement dedans.
                if let cell = B2PrintedGeometry.cells[name] {
                    let width = cell.width - 3
                    // Texte sur plusieurs lignes (adresse de départ ou d'arrivée) : le bloc est centré ;
                    // sur une ligne, c'est la hauteur des chiffres qui est centrée.
                    let block = (value as NSString).boundingRect(
                        with: CGSize(width: width, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin], attributes: attributes, context: nil).height
                    let top = (widget.isMultiline && block > font.lineHeight * 1.2)
                        ? cell.midY - block / 2
                        : cell.midY + font.capHeight / 2 - font.ascender
                    Self.drawLine(value, in: CGRect(x: cell.minX + 2.5, y: top, width: width, height: max(block, font.lineHeight)),
                                  attributes: attributes, cgContext: cgContext)
                    continue
                }
                // Trait pointillé imprimé : texte posé juste au-dessus, sans le traverser.
                if let leader = B2PrintedGeometry.leaderY[name] {
                    var x = rect.minX + 2, width = rect.width - 4
                    if let shift = Self.labelShift[name] { x += shift.dx; width -= shift.dx }
                    Self.drawLine(value, in: CGRect(x: x, y: leader - B2PrintedGeometry.leaderGap - font.ascender,
                                                    width: width, height: font.lineHeight),
                                  attributes: attributes, cgContext: cgContext)
                    continue
                }
                var padded = rect.insetBy(dx: 2, dy: 1)
                // Champs du modèle dont le rectangle recouvre un libellé imprimé :
                // le texte démarre après le libellé, comme sur le formulaire papier.
                if let shift = Self.labelShift[widget.fieldName ?? ""] {
                    padded.origin.x += shift.dx; padded.size.width -= shift.dx
                    padded.origin.y += shift.dy; padded.size.height -= shift.dy
                }
                var target = padded
                if !widget.isMultiline {
                    let height = font.lineHeight
                    target = CGRect(x: padded.minX, y: padded.midY - height / 2,
                                    width: padded.width, height: height)
                }
                UIGraphicsPushContext(cgContext)
                (value as NSString).draw(with: target, options: [.usesLineFragmentOrigin],
                                         attributes: attributes, context: nil)
                UIGraphicsPopContext()
            }
        }
    }

    /// Zone du tracé, page principale, repère UIKit : sous le libellé imprimé
    /// « Signature de l'entreprise de taxi », à l'intérieur de son cadre.
    static let carrierSignatureArea = CGRect(x: 310, y: 689, width: 240, height: 21)

    private static func drawSignature(_ image: UIImage, in area: CGRect, cgContext: CGContext) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(area.width / image.size.width, area.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        UIGraphicsPushContext(cgContext)
        image.draw(in: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                              width: size.width, height: size.height))
        UIGraphicsPopContext()
    }

    private func flatten(_ document: PDFDocument, templateIndexes: [Int],
                         carrierSignature: UIImage?) throws -> Data {
        let background = backgroundData.flatMap { PDFDocument(data: $0) }
        guard document.pageCount > 0 else { throw B2RenderError.flatteningFailed }

        let renderer = UIGraphicsPDFRenderer(bounds: .zero)
        let data = renderer.pdfData { context in
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                context.beginPage(withBounds: bounds, pageInfo: [:])
                let cgContext = context.cgContext
                cgContext.saveGState()
                // PDFKit dessine en repère PDF, origine en bas à gauche.
                cgContext.translateBy(x: 0, y: bounds.height)
                cgContext.scaleBy(x: 1, y: -1)
                // Fond seul : les apparences de widgets repeignent les bordures du
                // modèle AcroForm, absentes du formulaire officiel. Les valeurs sont
                // dessinées ci-dessous, sans cadre ni fond.
                // Les widgets sont retirés de la page avant le dessin du fond : leur
                // apparence est ensuite reproduite par drawValues, sans cadre.
                let widgets = page.annotations.filter { $0.fieldName != nil }
                for widget in widgets { page.removeAnnotation(widget) }
                let ground = templateIndexes.indices.contains(index)
                    ? background?.page(at: templateIndexes[index]) : nil
                (ground ?? page).draw(with: .mediaBox, to: cgContext)
                cgContext.restoreGState()
                Self.drawValues(of: widgets, pageHeight: bounds.height, in: cgContext)
                if index == 0, let carrierSignature {
                    Self.drawSignature(carrierSignature, in: Self.carrierSignatureArea, cgContext: cgContext)
                }
            }
        }

        guard let flat = PDFDocument(data: data) else { throw B2RenderError.flatteningFailed }
        let remaining = (0..<flat.pageCount).reduce(0) { total, index in
            total + (flat.page(at: index)?.annotations.filter { $0.fieldName != nil }.count ?? 0)
        }
        guard remaining == 0 else { throw B2RenderError.widgetsRemain(remaining) }
        return data
    }
}
