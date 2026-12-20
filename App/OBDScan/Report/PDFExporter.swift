import OBDCore
import UIKit

/// Desenha o relatório em PDF (A4) a partir das seções montadas pelo `ReportBuilder`.
enum PDFExporter {

    static func export(sections: [ReportSection], title: String, subtitle: String, fileName: String) throws -> URL {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 44
        let width = page.width - margin * 2
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let renderer = UIGraphicsPDFRenderer(bounds: page)

        try renderer.writePDF(to: url) { context in
            var y = margin

            func draw(_ text: String, font: UIFont, color: UIColor = .black, spacingAfter: CGFloat = 4) {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
                let size = CGSize(width: width, height: .greatestFiniteMagnitude)
                let height = ceil((text as NSString).boundingRect(with: size, options: options, attributes: attributes, context: nil).height)
                if y + height > page.height - margin {
                    context.beginPage()
                    y = margin
                }
                (text as NSString).draw(with: CGRect(x: margin, y: y, width: width, height: height),
                                        options: options, attributes: attributes, context: nil)
                y += height + spacingAfter
            }

            context.beginPage()
            draw(title, font: .boldSystemFont(ofSize: 20))
            draw(subtitle, font: .systemFont(ofSize: 13), color: .darkGray, spacingAfter: 14)
            for section in sections {
                y += 6
                draw(section.title, font: .boldSystemFont(ofSize: 13), spacingAfter: 6)
                for line in section.lines {
                    draw(line, font: .systemFont(ofSize: 10.5))
                }
            }
        }
        return url
    }
}
