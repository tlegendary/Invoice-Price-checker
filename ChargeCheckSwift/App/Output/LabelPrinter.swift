import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins
import ChargeCheckCore

/// Shelf labels for the chosen items, as an A4 PDF to print on a sheet of sticky labels: name, selling price and
/// barcode. Only the till selling price is printed (never the cost); items without one get a blank price.
struct LabelPrintSheet: View {
    let items: [PriceItem]
    @Environment(\.dismiss) private var dismiss
    @State private var sheet = LabelSheet.common[1]
    @State private var copies = 1
    @State private var file: URL?

    private var noPrice: Int { items.filter { ($0.till?.sell ?? 0) <= 0 }.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Label sheet", selection: Binding(get: { sheet.name }, set: { name in
                        sheet = LabelSheet.common.first { $0.name == name } ?? sheet
                        file = nil
                    })) {
                        ForEach(LabelSheet.common) { Text(LocalizedStringKey($0.name)).tag($0.name) }
                    }
                    Stepper("\(copies) of each", value: $copies, in: 1...50)
                        .onChange(of: copies) { file = nil }
                    let count = items.count * copies
                    LabeledContent("Labels", value: "\(count)")
                    LabeledContent("Pages", value: "\(sheet.pages(for: count))")
                } footer: {
                    if noPrice > 0 {
                        Text("\(noPrice) items have no selling price, so their price is left blank. Set it in the item under Selling at the till.")
                    }
                }
                Section {
                    if let file {
                        ShareLink(item: file) {
                            Label("Print or share the labels", systemImage: "printer")
                        }
                    } else {
                        Button {
                            file = makePDF()
                        } label: {
                            Label("Make the labels", systemImage: "barcode")
                        }
                        .disabled(items.isEmpty)
                    }
                } footer: {
                    Text("Print at 100% (actual size), not “fit to page”, so the labels line up with the sheet.")
                }
            }
            .navigationTitle("Shelf labels")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func makePDF() -> URL? {
        let labels = Labels.expand(items.map { item in
            let sell = item.till?.sell ?? 0
            return (ShelfLabel(name: item.name, price: sell > 0 ? Money.format(sell) : "",
                               barcode: Labels.printable(item.till?.barcodes?.first)), copies)
        })
        let page = CGRect(x: 0, y: 0, width: LabelSheet.a4Width, height: LabelSheet.a4Height)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            var current = -1
            for (index, label) in labels.enumerated() {
                let place = sheet.place(index)
                if place.page != current {
                    context.beginPage()
                    current = place.page
                }
                draw(label, in: CGRect(x: place.x, y: place.y, width: sheet.labelWidth, height: sheet.labelHeight))
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(String(localized: "Shelf labels") + ".pdf")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private func draw(_ label: ShelfLabel, in box: CGRect) {
        let inset = box.insetBy(dx: 6, dy: 5)
        let small = inset.height < 60
        let nameFont = UIFont.systemFont(ofSize: small ? 7 : 9, weight: .semibold)
        let priceFont = UIFont.systemFont(ofSize: small ? 12 : 18, weight: .heavy)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.baseWritingDirection = .natural
        let nameRect = CGRect(x: inset.minX, y: inset.minY, width: inset.width, height: nameFont.lineHeight * 2)
        (label.name as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: [.font: nameFont, .paragraphStyle: paragraph], context: nil)
        let priceY = nameRect.maxY + 1
        (label.price as NSString).draw(at: CGPoint(x: inset.minX, y: priceY), withAttributes: [.font: priceFont])
        guard let code = label.barcode, let image = barcode(code) else { return }
        let codeFont = UIFont.monospacedDigitSystemFont(ofSize: 6, weight: .regular)
        let barTop = priceY + priceFont.lineHeight + 1
        let barHeight = max(10, inset.maxY - barTop - codeFont.lineHeight)
        let barRect = CGRect(x: inset.minX, y: barTop, width: min(inset.width, 140), height: barHeight)
        image.draw(in: barRect)
        (code as NSString).draw(at: CGPoint(x: barRect.minX, y: barRect.maxY), withAttributes: [.font: codeFont])
    }

    private func barcode(_ code: String) -> UIImage? {
        let filter = CIFilter.code128BarcodeGenerator()
        filter.message = Data(code.utf8)
        filter.quietSpace = 2
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 3, y: 3)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
