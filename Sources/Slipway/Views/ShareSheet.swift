import AppKit
import CoreImage.CIFilterBuiltins
import SlipwayKit
import SwiftUI
import UniformTypeIdentifiers

/// Something to share as text and a QR code: a server link or a subscription URL.
struct ShareItem: Identifiable {
    let id = UUID()
    let title: String
    let kind: String
    let text: String

    static func server(_ profile: ServerProfile) -> ShareItem {
        ShareItem(title: profile.name, kind: "Server link", text: ShareLinkEncoder.link(for: profile))
    }

    static func subscription(_ group: ProfileGroup) -> ShareItem? {
        guard let url = group.subscription?.url else { return nil }
        return ShareItem(title: group.name, kind: "Subscription URL", text: url.absoluteString)
    }
}

enum QRCode {
    /// A crisp QR image, or nil if the text is too long to encode.
    static func image(for text: String, scale: CGFloat = 10) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }

    static func pngData(of image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

struct ShareSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: ShareItem
    @State private var image: NSImage?

    var body: some View {
        PanelSheet(title: "Share \(item.title)", symbol: "qrcode") {
            VStack(spacing: 14) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.none)
                            .aspectRatio(contentMode: .fit)
                            .padding(14)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("QR code for \(item.title)")
                    } else {
                        Label("Too long to fit in a QR code. Copy the text instead.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(width: 300, height: 300)

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.kind).font(.caption.weight(.semibold)).foregroundStyle(SlipwayTheme.muted)
                    ScrollView {
                        Text(item.text)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 54)
                    .padding(8)
                    .panelInset()
                    Label("Anyone with this \(item.kind.lowercased()) can use it. Share it only with people you trust.",
                          systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(SlipwayTheme.muted)
                }
            }
            .padding(20)
        } actions: {
            Button("Save Image…", action: saveImage).disabled(image == nil)
            Button("Copy Image", action: copyImage).disabled(image == nil)
            Button("Copy Text", action: copyText)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480)
        .onAppear { image = QRCode.image(for: item.text) }
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
        model.show("\(item.kind) copied.", isError: false)
    }

    private func copyImage() {
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        model.show("QR code copied.", isError: false)
    }

    private func saveImage() {
        guard let image, let data = QRCode.pngData(of: image) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(item.title.replacingOccurrences(of: "/", with: "-")) QR.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            model.show("Could not save the QR code: \(error.localizedDescription)", isError: true)
        }
    }
}
