import EchoelCore
import EchoelEngine
import Foundation
import UIKit

@MainActor enum FilmDirectorAcceptance {
    /// Two locally drawn reference stills and a MIDI cue exercise the same shot renderer,
    /// document transaction, reopen and video exporter that the film editor uses.
    static func run(in root: URL) async throws {
        #if ECHOEL_MEDIA_ACCEPTANCE && targetEnvironment(simulator)
        try await DirectorVisualPage.runFilmProbe()
        #endif
        try await verifyVisualTransfer()
        try await MotionWriterAcceptance.run(in: root)
        let fm = FileManager.default
        let staging = root.appendingPathComponent("StagedFilm.echoel")
        let libraryURL = root.appendingPathComponent("Film library")
        let library = ProjectLibrary(directory: libraryURL)
        let initial = Project(name: "Film rehearsal", tempo: 120)
        let package = library.newURL(for: initial.name)
        try library.write(initial, to: package)
        let store = ProjectStore(project: Project())
        let documents = DocumentController(store: store, directory: libraryURL)
        guard documents.open(package) else { throw CocoaError(.fileReadCorruptFile) }

        let film = FilmStoryboard(title: "Harbour", continuity: "Quiet evening", shots: [
            .init(title: "Quay", visual: "Hold on the quay", narration: "Low tide.", durationSeconds: 1),
            .init(title: "Ferry", visual: "Follow the ferry", narration: "", durationSeconds: 1)
        ])
        var pictures: [MediaFile] = []
        for (index, shot) in film.shots.enumerated() {
            let still = root.appendingPathComponent("film-still-\(index).png")
            let color = index == 0 ? UIColor(red: 0.62, green: 0.38, blue: 0.21, alpha: 1)
                                   : UIColor(red: 0.20, green: 0.39, blue: 0.63, alpha: 1)
            let size = CGSize(width: 128, height: 72)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: still)
            let movie = root.appendingPathComponent("film-shot-\(index).mp4")
            try await FilmShotRenderer.render([shot], to: movie, stills: [0: still])
            pictures.append(try await VideoFileImport.importFile(movie, into: staging))
        }
        var devices = [String: String]()
        if let voice = FilmNarrationRenderer.availableVoices().first(where: { $0.language.hasPrefix("en") }) {
            do {
                let audio = try await FilmNarrationRenderer.render("Low tide at the quay.", voiceID: voice.id,
                    to: root.appendingPathComponent("film-voice.wav"))
                devices["speech"] = "rendered \(audio.frameCount) frames at \(audio.sampleRate) Hz"
            } catch { devices["speech"] = "Voice unavailable for offline rendering: \(error.localizedDescription)" }
        } else { devices["speech"] = "No suitable installed voice" }
        let lines = "A gull at the quay.\nThe ferry reaches the pier."
        let typed = try FilmBriefDraft.make(from: lines)
        guard typed.origin == .typedText, typed.storyboard.shots.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let draft = try await prepareFilmStoryboard(lines)
        try draft.board.validate()
        devices["storyboard"] = draft.usedModel ? "on-device language model" : "author's words, local text layout"
        devices["languageModel"] = draft.modelStatus
        try JSONEncoder().encode(devices).write(to: root.appendingPathComponent("film-capabilities.json"))
        let source = store.project
        let range = try documents.addFilm(film, picture: pictures, narration: [nil, nil], sourceAudio: [nil, nil],
            offsets: [0, 0], from: staging, at: 0, in: source, generation: store.documentGeneration,
            subtitles: true, score: true)
        let placed = store.project
        store.undo()
        guard store.project == source else { throw CocoaError(.fileReadCorruptFile) }
        store.redo()
        guard store.project == placed, documents.saveNow(), documents.open(package), store.project == placed,
              store.project.subtitles.first?.text == "Low tide." else { throw CocoaError(.fileReadCorruptFile) }
        var options = VideoExport.Options()
        options.shape = .landscape
        options.range = range
        guard let exported = await documents.exportVideo(plugins: PluginHost(), options: options) else {
            throw NSError(domain: "MediaAcceptance.FilmDirector", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Film export failed."])
        }
        let copy = root.appendingPathComponent("film-director.mp4")
        try fm.copyItem(at: exported, to: copy)
        try await MusicClipCheck.verify(copy, shape: .landscape, seconds: 2, requireAudio: true)
        do {
            try await MusicClipCheck.verify(copy, shape: .vertical, seconds: 2, requireAudio: true)
            throw NSError(domain: "MediaAcceptance.ClipFrame", code: 1)
        } catch MusicClipCheck.Failure.picture {}
        do {
            try await MusicClipCheck.verify(copy, shape: .landscape, seconds: 1, requireAudio: true)
            throw NSError(domain: "MediaAcceptance.ClipDuration", code: 1)
        } catch MusicClipCheck.Failure.duration {}
        let beforeImport = store.project.tracks
        guard let take = await documents.importVideoFile(copy, placement: nil),
              store.project.media.contains(where: { $0.id == take.id }), store.project.tracks == beforeImport else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let stage = try await FilmHapExport.render(copy, to: root.appendingPathComponent("film-stage", isDirectory: true))
        guard stage.soundtrack != nil, fm.fileExists(atPath: stage.movie.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let sound = try await FilmLocationSound.extract(copy, start: 1, duration: 1, in: root) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try fm.copyItem(at: sound, to: root.appendingPathComponent("film-location.m4a"))
    }

    /// Use the same on-device receiver as the web view. The disposable probe
    /// passes local messages only. The WebKit UI is checked separately.
    private static func verifyVisualTransfer() async throws {
        guard let page = Bundle.main.url(forResource: "DirectorVisuals", withExtension: "html"),
              FileManager.default.isReadableFile(atPath: page.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let receiver = DirectorFileReceiver()
        do {
            var guide = MotionGuide()
            guide.stage.performer = .stack
            let data = try guide.encoded()
            let begin: [String: Any] = ["op": "begin", "name": "Echoel-Motion.json", "size": data.count]
            _ = try await receiver.receive(begin)
            _ = try await receiver.receive(["op": "part", "data": data.base64EncodedString()])
            guard let saved = try await receiver.receive(["op": "end"]), saved.motion == guide,
                  try Data(contentsOf: saved.url) == data else { throw CocoaError(.fileReadCorruptFile) }

            _ = try await receiver.receive(begin)
            var rejected = false
            do { _ = try await receiver.receive(["op": "end"]) }
            catch { rejected = true }
            await receiver.abort()
            guard rejected, try Data(contentsOf: saved.url) == data else { throw CocoaError(.fileReadCorruptFile) }
            await receiver.close()
            guard !FileManager.default.fileExists(atPath: saved.url.path) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            await receiver.close()
            throw error
        }
    }

    #if ECHOEL_MEDIA_ACCEPTANCE && targetEnvironment(simulator)
    static let exercise = #"""
    (()=>{
     const el=n=>document.getElementById('ec'+n+'D')
     const check=(ok,why)=>{if(!ok)throw Error(why)}
     const set=(n,v,t='input')=>{el(n).value=String(v);el(n).dispatchEvent(new Event(t,{bubbles:true}))}
     const pic=(n='Poster')=>el(n).toDataURL()
     const before=pic(),names=new Set()
     window.echoelStart('Flight Home','',true,'elbe')
     check(!el('FromField').hidden&&pic()===before,'offer without changing the source')
     // The optional underwater shot runs inside this bundled WKWebView.
     // Reduced motion must still hold the frame. Undo restores the original.
     const glAvailable=!!document.createElement('canvas').getContext('webgl2')
     el('Flow').click()
     if(glAvailable){
       check(el('Flow').getAttribute('aria-pressed')==='true'&&pic()!==before,'underwater image')
       check(el('Play').disabled&&el('Poster').getAttribute('aria-label').includes('Tiefenstrom'),'underwater hold')
       el('Undo').click()
       check(pic()===before,'underwater rollback')
     }else{
       check(el('FxMsg').textContent.includes('WebGL')&&pic()===before,'underwater fallback')
     }
     window.echoelStart('Flight Home','',true,'')
     check(el('FromField').hidden&&pic()===before,'clear field suggestion')
     for(let i=0;i<3;i++){el('Idea'+i).click();names.add(el('Idea'+i).textContent)}
     check(names.size===3&&pic()===before,'ideas')
     el('Idea0').click();el('Choose').click()
     check(pic()!==before,'apply')
     el('Card1').click()
     const room=pic('Room')
     set('Angle',90)
     check(room!==pic('Room')&&el('Explain').textContent.includes('Szene 2'),'camera')
     el('Avatar').open=true
     set('Style','stack','change')
     const front=pic()
     set('Yaw',137)
     check(front!==pic(),'stack')
     set('Object','tug','change')
     const tug=pic()
     set('Heading',-64)
     check(pic()!==tug,'harbour prop')
     el('Undo').click()
     check(pic()===tug,'undo heading')
     set('Object','buoy','change')
     check(pic()!==tug,'second prop')
     check(el('Play').disabled&&!el('Next').disabled,'hold')
     for(const n of [0,95,96,191,192,287,288,383]){
       set('Scrub',n)
       check(+el('Index').textContent===n&&el('Shot'+Math.floor(n/96)).getAttribute('aria-pressed')==='true','cut')
     }
     check(!el('Site').disabled&&!el('Motion').disabled,'exports')
     el('Project').open=true
     el('Site').click()
     return 'scroll-requested'
    })()
    """#
    #endif
}
