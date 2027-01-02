import EchoelCore
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What the studio can present. One `.sheet(item:)` serves every case — the presentation
/// chain never grows (the legacy app's black screen came from a growing chain).
enum StudioSheet: Identifiable, Hashable {
    case mpePoints(TrackID, ClipID)
    case clipEditor(TrackID)
    /// One clip of a track, as the session or a placement in the arrangement opens it.
    case clip(TrackID, ClipID)
    case share(URL)
    /// Pick an audio file to place on an audio track at a tick.
    case importAudio(TrackID, Tick)
    /// Pick a Standard MIDI File to add to the song as instrument tracks.
    case importMIDI
    case importEarlierTake
    /// Pick an audio file for the click to play, on this device (`ClickSoundFile`).
    case clickSound
    /// Read camera acquisition guidance without shifting the mixer rails.
    case cameraPulseHelp
    /// Pick an audio file to become a clip in an audio track's session slot.
    case importClip(TrackID, SceneID)
    /// A track's insert effects.
    case effects(TrackID)
    case mappingPresets(TrackID)
    case spatialObject(TrackID)
    /// The master's insert effects.
    case masterEffects
    case liveSet
    case linkClock
    /// Echoel's own Audio Units, to buy for other apps.
    case store
    /// Local MIDI phrase continuation, composition plans and song tools.
    case agent
    /// What Echoel is, what this build holds, and what happens to the musician's data.
    case about
    /// Short chapters on what the app does today, each with the way to its controls (Recovery 8).
    case learn
    /// What the diagnostics log says, as findings to read and a report to share (test agent, 2026-11-27).
    case report
    /// Bar and note lengths at a tempo in s, samples, Hz and frames, exactly (2026-11-27).
    case tempoCalculator
    /// The style library: what a genre is usually made of, and "Use Style" for the parts ticked (S8).
    case styles
    /// The song as written music: full score or one part, as PDF and MusicXML too.
    case score
    /// The picture the song is written to: frame rate, start timecode, cue and hit points.
    case film
    /// Which key the song's notes fit best, as a proposal (TH-9).
    case keyFinder
    /// A chord sketch for the song's key, proposed and added only on the musician's word (TH-7).
    case idea
    /// Chords, bass, melody, arpeggio and texture from seeds, added only on the musician's word.
    case genesis
    /// A new name for the open song, which its package takes too.
    case renameSong
    /// A new name for a track, a clip or a scene.
    case rename(RenameTarget)
    /// Pick a video from the photo library to place at a tick, on a video track or a new one (W7).
    case importVideoFromPhotos(TrackID?, Tick)
    /// The same from the Files app.
    case importVideoFromFiles(TrackID?, Tick)
    /// The rear camera films a take while the song plays, onto a video track or a new one.
    case cameraTake(TrackID?)
    /// The song as an MP4: frame, fit, codec, whole song or a stretch of bars.
    case exportVideo
    case exportIAMF
    /// The live stream: destinations, Go Live and Stop (wave W14).
    case streaming
    /// User-started checks of public HTTPS pages or HLS media playlists.
    case webReader
    /// OSC, ADM-OSC, Art-Net and sACN out, each off until switched on here (wave W4).
    case connections
    /// Fixtures, cues, GO and Blackout, from the Song menu's Connect section (audit 2026-11-19,
    /// UX #5: before, only at the foot of Connections, past five protocol sections).
    case lightShow
    /// Phones in one room play to one bar: host a jam or join one nearby (W16).
    case jam
    /// One audio region's fades and gain (AUD-2).
    case regionEdit(TrackID, RegionID)
    /// One video part's colour correction (COLOR).
    case regionColor(TrackID, RegionID)
    /// One audio region's melody as a MIDI clip at the same place (A2M).
    case convertToMIDI(TrackID, RegionID)
    /// One audio region's pitch correction and granular texture, baked offline (W3).
    case regionBake(TrackID, RegionID)
    /// The speech in one audio region or video part as subtitles, recognized on the device (SUBS).
    case transcribe(TrackID, RegionID)
    /// The song's subtitles: their text and times, to edit or delete (SUBS).
    case subtitles
    /// The sample and media browser: the song's, the library's and imported files, to hear and place (Recovery 7).
    case browser
    /// The headphone offset: tap along on the speaker and on the headphones (week 50).
    case outputOffset
    /// One audio clip's loop points: the part of its file a pass plays, and the loop's length.
    case loopPoints(ClipID)

    var id: Self { self }

    /// A picker whose file goes into the open song. It names a place in that song, so it closes when
    /// another one opens, and a film the photo library still hands over then goes nowhere.
    var picksForTheSong: Bool {
        switch self {
        case .importAudio, .importVideoFromPhotos, .importVideoFromFiles, .importMIDI, .importClip: true
        default: false
        }
    }
}

/// The one owner of what is presented, so any view can ask for a sheet without a second
/// presentation modifier.
@MainActor
@Observable
final class StudioRouter {
    var sheet: StudioSheet? {
        didSet { if let sheet, sheet.picksForTheSong { pick = sheet } }
    }
    /// The mixer channel whose details are open. Kept here, not in the mixer, so a sheet, another
    /// view or a turn of the device comes back to the same channel.
    var mixerDetail: MixerChannel?
    /// The picker last opened for the song that is open now. The system's own pickers can close their
    /// sheet before they hand over the file, so the file is not judged by the sheet.
    @ObservationIgnored private var pick: StudioSheet?
    /// A finished export or share that found another sheet open. It waits for that one to close
    /// instead of taking the slot from it — a pending song-tool preview, an editor in use, a
    /// file picker (audit 2026-10-23).
    @ObservationIgnored private var waitingShare: URL?

    /// Another song opened (`StudioSheet.picksForTheSong`).
    func songChanged() {
        pick = nil
        mixerDetail = nil
        if sheet?.picksForTheSong == true { sheet = nil }
    }

    /// Whether `picker` may still hand over its file, once; closes it.
    func takesPick(_ picker: StudioSheet) -> Bool {
        guard pick == picker else { return false }
        pick = nil
        if sheet == picker { sheet = nil }
        return true
    }

    /// The share sheet for `url`, now or as soon as the open sheet closes.
    func share(_ url: URL) {
        if sheet == nil { sheet = .share(url) } else { waitingShare = url }
    }

    /// The slot's sheet closed: a share that waited for it comes up.
    func sheetClosed() {
        guard sheet == nil, let url = waitingShare else { return }
        waitingShare = nil
        sheet = .share(url)
    }
}

/// The system file picker for one audio file — or, given other types, one video. It hands over
/// a copy the app may read freely, so no security scope outlives the pick.
struct AudioFilePicker: UIViewControllerRepresentable {
    let pick: (URL) -> Void
    let cancel: () -> Void
    var types: [UTType] = [.audio]

    func makeCoordinator() -> Coordinator { Coordinator(pick: pick, cancel: cancel) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let pick: (URL) -> Void
        let cancel: () -> Void

        init(pick: @escaping (URL) -> Void, cancel: @escaping () -> Void) {
            self.pick = pick
            self.cancel = cancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { pick(url) } else { cancel() }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancel() }
    }
}

/// The system share sheet for an exported file: save to Files, AirDrop, open in another app.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
