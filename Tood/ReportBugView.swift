import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ToodAnalytics

/// Text + an optional screenshot, straight to `docs/api/report-bug.js` —
/// the app never knows (and can't know) where it actually ends up. That
/// endpoint is the only thing holding the real destination, as a
/// server-side env var never committed to the (public) repo.
struct ReportBugView: View {
    var onDone: () -> Void

    @State private var text = ""
    @State private var image: NSImage?
    @State private var isSending = false
    @State private var sendError: String?
    @State private var didSend = false

    var body: some View {
        Form {
            Section("What happened?") {
                TextEditor(text: $text)
                    .tint(.primary) // otherwise the cursor/selection inherits the app's green accent, jarring on this plain, neutral form
                    .frame(minHeight: 100)
                Text("No need to include your email, this can't be replied to.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Screenshot (optional)") {
                if let image {
                    HStack {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Spacer()
                        Button("Remove") { self.image = nil }
                    }
                } else {
                    HStack {
                        Button("Attach File…") { pickImage() }
                        Button("Paste from Clipboard") { pasteImage() }
                    }
                }
            }

            if let sendError {
                Text(sendError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel") { onDone() }
                Button(didSend ? "Sent!" : (isSending ? "Sending…" : "Send")) { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending || didSend)
            }
            .padding()
        }
        .frame(width: 420, height: 360)
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url, let picked = NSImage(contentsOf: url) else { return }
        image = picked
    }

    private func pasteImage() {
        guard let objects = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
              let pasted = objects.first
        else { return }
        image = pasted
    }

    private func send() {
        isSending = true
        sendError = nil

        var body: [String: Any] = [
            "text": text,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "macOSVersion": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        if let image, let pngData = Self.pngForUpload(image) {
            body["imageBase64"] = pngData.base64EncodedString()
        }

        var request = URLRequest(url: URL(string: "https://toodapp.com/api/report-bug")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { _, response, _ in
            DispatchQueue.main.async {
                isSending = false
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    didSend = true
                    Analytics.track(.bugReportSent, ["has_screenshot": image != nil])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { onDone() }
                } else if let http = response as? HTTPURLResponse, http.statusCode == 413 {
                    // Not a connectivity problem — telling the user to
                    // retry "when the connection is back" sends them in
                    // circles when the payload is simply too big.
                    sendError = "The screenshot is too large to send. Try a smaller one, or send without it."
                } else if response == nil {
                    sendError = "Couldn't send, check your connection and try again."
                } else {
                    sendError = "Couldn't send right now. Please try again in a bit."
                }
            }
        }.resume()
    }

    /// Screenshots come in at full Retina resolution; base64-encoded they
    /// can blow past the server's request-size cap and bounce with a 413.
    /// Cap the longest side — plenty for reading UI in a bug report.
    private static func pngForUpload(_ image: NSImage) -> Data? {
        let maxDimension: CGFloat = 1600
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        let pixelWidth = CGFloat(bitmap.pixelsWide)
        let pixelHeight = CGFloat(bitmap.pixelsHigh)
        let scale = min(1, maxDimension / max(pixelWidth, pixelHeight, 1))
        if scale >= 1 { return bitmap.representation(using: .png, properties: [:]) }

        // Draw into a bitmap with an exact pixel size. (An NSImage with
        // lockFocus renders at the screen's backing scale, so on a Retina
        // Mac the "resized" image came out 2x and still too big.)
        let width = max(1, Int(floor(pixelWidth * scale)))
        let height = max(1, Int(floor(pixelHeight * scale)))
        guard let resized = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: resized)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height),
                   from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return resized.representation(using: .png, properties: [:])
    }
}
