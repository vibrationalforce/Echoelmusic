import CoreTransferable
import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A clip's written notes, ready to drag to a MIDI instrument or save through the share sheet.
struct ClipMIDIShareButton: View {
    let clip: Clip
    let project: Project

    var body: some View {
        let item = ClipMIDITransfer(clip: clip.id, project: project)
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            ShareLink(item: item, preview: SharePreview(clip.name)) {
                Label("Share Clip MIDI…", systemImage: "square.and.arrow.up")
            }
            .draggable(item)
            if clip.notes.contains(where: { $0.pitchBends != nil }) {
                Text("Standard MIDI shares channel bends. Per-note bends stay in the Studio song.")
                    .font(Theme.Font.caption)
            }
            if project.context.tuning != TuningSystem.equalTemperament.id || project.context.concertPitch != 440 {
                Text("Set the receiving instrument to the same tuning and A4 reference.")
                    .font(Theme.Font.caption)
            }
        }
    }
}

struct ClipMIDITransfer: Transferable {
    let clip: ClipID
    let project: Project

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .midi) { item in
            try SentTransferredFile(item.exportedFile())
        }
    }

    func exportedFile() throws -> URL {
        guard let source = project.clip(clip), let data = MIDIFile.data(forClip: clip, in: project) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(ProjectLibrary.safeFileName(for: source.name)).appendingPathExtension("mid")
        try data.write(to: file, options: .atomic)
        return file
    }
}
