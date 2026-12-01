// html2pdf <entrée.html> <sortie.pdf> [pied de page]
//
// Met une page HTML simple (titres, paragraphes, tableaux, code) en PDF A4 paginé,
// avec le moteur de texte d'AppKit : aucun navigateur, aucune dépendance. Sert aux
// pièces explicatives du dossier CNDA (cnda_depot.py).
import AppKit

final class Page: NSTextView {
    var pied = ""

    // Numéro de page en pied, dessiné dans la marge basse de chaque feuille.
    override func drawPageBorder(with borderSize: NSSize) {
        guard !pied.isEmpty else { return }
        let cadre = frame
        frame = NSRect(origin: .zero, size: borderSize)
        let numero = NSPrintOperation.current?.currentPage ?? 0
        let texte = "\(pied) — page \(numero)" as NSString
        let attributs: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "Helvetica Neue", size: 7.5) ?? NSFont.systemFont(ofSize: 7.5),
            .foregroundColor: NSColor(calibratedRed: 0.36, green: 0.40, blue: 0.47, alpha: 1),
        ]
        let taille = texte.size(withAttributes: attributs)
        texte.draw(at: NSPoint(x: (borderSize.width - taille.width) / 2, y: 22),
                   withAttributes: attributs)
        frame = cadre
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write("usage : html2pdf <entrée.html> <sortie.pdf> [pied]\n".data(using: .utf8)!)
    exit(64)
}
let entree = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let sortie = URL(fileURLWithPath: arguments[2]).standardizedFileURL
guard let html = try? Data(contentsOf: entree),
      let texte = NSAttributedString(html: html,
                                     options: [.characterEncoding: String.Encoding.utf8.rawValue],
                                     documentAttributes: nil)
else {
    FileHandle.standardError.write("HTML illisible : \(entree.path)\n".data(using: .utf8)!)
    exit(65)
}

let impression = NSPrintInfo()
impression.paperSize = NSSize(width: 595.28, height: 841.89)
impression.topMargin = 46
impression.bottomMargin = 54
impression.leftMargin = 48
impression.rightMargin = 48
impression.horizontalPagination = .fit
impression.verticalPagination = .automatic
impression.isHorizontallyCentered = false
impression.isVerticallyCentered = false
impression.jobDisposition = .save
impression.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = sortie

let largeur = impression.paperSize.width - impression.leftMargin - impression.rightMargin
let vue = Page(frame: NSRect(x: 0, y: 0, width: largeur, height: 100))
vue.pied = arguments.count > 3 ? arguments[3] : ""
vue.textStorage?.setAttributedString(texte)
vue.isVerticallyResizable = true
vue.textContainer?.widthTracksTextView = true
vue.layoutManager?.ensureLayout(for: vue.textContainer!)
vue.sizeToFit()

let operation = NSPrintOperation(view: vue, printInfo: impression)
operation.showsPrintPanel = false
operation.showsProgressPanel = false
exit(operation.run() ? 0 : 1)
