import CoreFoundation
import EchoelCore
import Foundation
import ImageIO
import SwiftUI

/// One local page shared by the director and the avatar editor. Inputs are a draft,
/// optional clip-relative subtitles and an optional matching Field preset ID. No media URLs or live readings cross.
struct DirectorVisualsView: View {
    let brief: String
    let srt: String
    private var display = DisplayFlickerPreference()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    @Environment(\.scenePhase) private var phase
    @State private var output: DirectorVisualFile?
    @State private var problem = ""
    @State private var reviewing = false
    @State private var visible = false

    init(brief: String, srt: String = "") {
        self.brief = brief
        self.srt = srt
    }

    var body: some View {
        let active = visible && phase == .active && !reviewing
        let hold = !active || reduced || dimFlashes || display.holdsPicture() || display.lowFlicker
        VStack(spacing: 4) {
            DirectorVisualPage(brief: brief, srt: srt, active: active, hold: hold, output: $output, problem: $problem)
            if !problem.isEmpty {
                Text(problem).font(.footnote).accessibilityIdentifier("studio.visuals.status")
            }
            if let output {
                ShareLink(item: output.url) {
                    Label("Share last export · \(output.url.lastPathComponent)", systemImage: "square.and.arrow.up")
                }
                .frame(minHeight: Theme.Size.touch)
                .accessibilityIdentifier("studio.visuals.share")
                if output.motion != nil {
                    Button("Review in Avatar Studio") { reviewing = true }
                        .frame(minHeight: Theme.Size.touch)
                }
            }
        }
        .navigationTitle("Visuals")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .sheet(isPresented: $reviewing) {
            if let motion = output?.motion {
                NavigationStack {
                    MotionStudioView(reviewing: motion)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { reviewing = false }
                            }
                        }
                }
            }
        }
    }
}

/// Keep the file protocol private. Validate each main-frame message on the
/// main actor before handing typed, bounded bytes to the background writer.
@MainActor final class DirectorFileReceiver {
    private let writer = VisualWriter()

    func receive(_ body: Any) async throws -> DirectorVisualFile? {
        let part = try VisualPart(body)
        return try await writer.accept(part)
    }

    func abort() async { await writer.abort() }
    func close() async { await writer.close() }
}

struct DirectorVisualFile: Sendable {
    let url: URL
    let motion: MotionGuide?
}

private enum VisualTransferError: Error { case invalid }

private enum VisualPart: Sendable {
    case begin(String, Int), part(String), end, abort
    static let chunk = 256 * 1024

    init(_ body: Any) throws {
        guard let fields = body as? [String: Any], let op = fields["op"] as? String else {
            throw VisualTransferError.invalid
        }
        switch op {
        case "begin":
            guard fields.count == 3, let name = fields["name"] as? String,
                  let n = fields["size"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let size = fields["size"] as? Int, size > 0 else { throw VisualTransferError.invalid }
            let limit: Int
            switch name {
            case "Echoel-Film.mp4": limit = 97 * 1024 * 1024
            case "Echoel-Film.json", "Echoel-Film.srt", "Echoel-Film.vtt": limit = 65_536
            case "Echoel-Sammlung.json": limit = 384 * 1024
            case "Echoel-Standbild.png": limit = 12 * 1024 * 1024
            case "Echoel-Scrollfilm.html": limit = 256 * 1024
            case "Echoel-Motion.json": limit = MotionGuide.byteLimit
            default: throw VisualTransferError.invalid
            }
            guard size <= limit else { throw VisualTransferError.invalid }
            self = .begin(name, size)
        case "part":
            guard fields.count == 2, let data = fields["data"] as? String,
                  data.utf8.count <= ((Self.chunk + 2) / 3) * 4 else { throw VisualTransferError.invalid }
            self = .part(data)
        case "end" where fields.count == 1: self = .end
        case "abort" where fields.count == 1: self = .abort
        default: throw VisualTransferError.invalid
        }
    }
}

/// Write bounded chunks off the main actor. No client path, partial ShareLink
/// or unreviewed motion plan ever enters the editor.
private actor VisualWriter {
    private struct Transfer {
        let file: URL
        let handle: FileHandle
        var remaining: Int
    }
    private var pending: Transfer?
    private var last: URL?
    private var closed = false

    func accept(_ message: VisualPart) throws -> DirectorVisualFile? {
        guard !closed else { throw VisualTransferError.invalid }
        switch message {
        case .begin(let name, let size):
            guard pending == nil else { throw VisualTransferError.invalid }
            let manager = FileManager.default
            let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = dir.appendingPathComponent(name)
            do {
                try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtection])
                pending = Transfer(file: url, handle: try FileHandle(forWritingTo: url), remaining: size)
            } catch {
                try? manager.removeItem(at: dir)
                throw error
            }
        case .part(let encoded):
            guard var progress = pending, let data = Data(base64Encoded: encoded),
                  !data.isEmpty, data.count <= VisualPart.chunk, data.count <= progress.remaining else {
                throw VisualTransferError.invalid
            }
            try progress.handle.write(contentsOf: data)
            progress.remaining -= data.count
            pending = progress
        case .end:
            guard let complete = pending, complete.remaining == 0 else { throw VisualTransferError.invalid }
            try complete.handle.close()
            let url = complete.file
            var plan: MotionGuide?
            switch url.lastPathComponent {
            case "Echoel-Motion.json": plan = try MotionGuide.read(Data(contentsOf: url))
            case "Echoel-Film.mp4":
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                guard let header = try input.read(upToCount: 12), header.count == 12,
                      header[4..<8].elementsEqual("ftyp".utf8) else { throw VisualTransferError.invalid }
            case "Echoel-Sammlung.json":
                // Export snapshots only. Loading and nested project validation stay in the shared editor.
                let data = try Data(contentsOf: url)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object.count == 2, object["kind"] as? String == "echoel.director.shelf.v1",
                      let items = object["items"] as? [[String: Any]], (1...12).contains(items.count) else {
                    throw VisualTransferError.invalid
                }
                for item in items {
                    guard item.count == 4, let name = item["name"] as? String, (1...48).contains(name.utf16.count),
                          let note = item["note"] as? String, note.utf16.count <= 180,
                          let state = item["state"] as? String,
                          ["Entwurf", "In Prüfung", "Ausgewählt", "Archiv"].contains(state),
                          let snapshot = item["project"] as? [String: Any],
                          let kind = snapshot["kind"] as? String,
                          ["echoel.director.v1", "echoel.director.v2", "echoel.director.v3", "echoel.director.v4"].contains(kind)
                    else { throw VisualTransferError.invalid }
                }
            case "Echoel-Film.json":
                // Keep the full nested validator in the shared editor. The native
                // hand-off only admits the known top-level document shapes.
                let data = try Data(contentsOf: url)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let kind = object["kind"] as? String else { throw VisualTransferError.invalid }
                let base: Set<String> = ["kind", "frames", "fps", "artist", "titles", "figure", "avatar"]
                let keys = Set(object.keys)
                switch kind {
                case "echoel.director.v1" where keys == base: break
                case "echoel.director.v2" where keys == base.union(["stage"]) || keys == base.union(["fx"]): break
                case "echoel.director.v3" where keys == base.union(["stage"]) || keys == base.union(["stage", "fx"]): break
                case "echoel.director.v4" where keys == base.union(["stage", "object", "heading"]) ||
                        keys == base.union(["stage", "fx", "object", "heading"]):
                    guard let prop = object["object"] as? String, ["tug", "buoy"].contains(prop),
                          let number = object["heading"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          let heading = object["heading"] as? Int, (-180...180).contains(heading) else {
                        throw VisualTransferError.invalid
                    }
                default:
                    throw VisualTransferError.invalid
                }
            case "Echoel-Standbild.png":
                let png = try FileHandle(forReadingFrom: url)
                defer { try? png.close() }
                let prefix: [UInt8] = [137,80,78,71,13,10,26,10, 0,0,0,13, 73,72,68,82, 0,0,4,56, 0,0,7,128]
                let suffix: [UInt8] = [0,0,0,0,73,69,78,68,174,66,96,130]
                guard let header = try png.read(upToCount: prefix.count), header.elementsEqual(prefix) else {
                    throw VisualTransferError.invalid
                }
                let length = try png.seekToEnd()
                guard length >= 57 else { throw VisualTransferError.invalid }
                try png.seek(toOffset: length - UInt64(suffix.count))
                guard let end = try png.read(upToCount: suffix.count), end.elementsEqual(suffix),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      image.width == 1080, image.height == 1920,
                      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                    throw VisualTransferError.invalid
                }
            case "Echoel-Film.srt": _ = try String(contentsOf: url, encoding: .utf8)
            case "Echoel-Film.vtt":
                let text = try String(contentsOf: url, encoding: .utf8)
                guard text.hasPrefix("WEBVTT\n") else { throw VisualTransferError.invalid }
            case "Echoel-Scrollfilm.html":
                // Export only. Never open an exported page in the app's privileged web view.
                let text = try String(contentsOf: url, encoding: .utf8)
                guard text.hasPrefix("<!doctype html>"), text.contains("connect-src 'none'"),
                      text.contains("default-src 'none'"), text.contains("id=\"poster\"") else {
                    throw VisualTransferError.invalid
                }
            default: throw VisualTransferError.invalid
            }
            pending = nil
            if let last { try? FileManager.default.removeItem(at: last.deletingLastPathComponent()) }
            last = url
            return DirectorVisualFile(url: url, motion: plan)
        case .abort: abort()
        }
        return nil
    }

    func abort() {
        if let pending {
            try? pending.handle.close()
            try? FileManager.default.removeItem(at: pending.file.deletingLastPathComponent())
            self.pending = nil
        }
    }

    func close() {
        closed = true
        abort()
        if let last { try? FileManager.default.removeItem(at: last.deletingLastPathComponent()) }
        last = nil
    }
}
