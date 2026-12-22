import AppKit
import AVFoundation
import UtterCore

/// Holds microphone buffers that arrive before the speech analyzer is ready, so the first
/// word is never lost to start-up time.
final class BufferRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [AVAudioPCMBuffer] = []
    private var target: LiveTranscription?

    func push(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if let target {
            lock.unlock()
            target.append(buffer)
            return
        }
        if pending.count < 4000, let copy = buffer.copy() as? AVAudioPCMBuffer { pending.append(copy) }
        lock.unlock()
    }

    func attach(_ session: LiveTranscription) {
        lock.lock()
        let backlog = pending
        pending = []
        target = session
        lock.unlock()
        for buffer in backlog { session.append(buffer) }
    }

    func reset() {
        lock.withLock {
            pending = []
            target = nil
        }
    }
}

/// The dictation loop: hotkey down, listen, hotkey up, transcribe, clean, type.
@MainActor
final class DictationController {
    static let shared = DictationController()

    enum State: Equatable { case idle, listening, processing }

    private(set) var state: State = .idle
    private let app = AppModel.shared
    private let bar = BarModel.shared
    private let recorder = AudioRecorder()
    private let pipeline = DictationPipeline()
    private let relay = BufferRelay()
    let editWatcher = EditWatcher()

    private var session: Task<LiveTranscription, Error>?
    private var captured = CapturedContext(context: DictationContext(), editable: nil, isSecure: false)
    private var screenNames: Task<[String], Never>?
    private var startedAt = Date()
    private var handsFree = false
    private var mode: DictationMode = .dictation
    private var levelTimer: Timer?
    private var audioURL: URL?
    private var recovery: (Task<String, Error>, CapturedContext, DictationMode, TimeInterval, URL?)?

    private init() {
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.bar.push(level: level) }
        }
        recorder.onBuffer = { [relay] buffer in relay.push(buffer) }
        editWatcher.onLearned = { [weak self] words in self?.learned(words) }
    }

    var isActive: Bool { state != .idle }

    func handle(_ event: HotkeyMonitor.Event) {
        switch event {
        case .triggerDown:
            if state == .listening, handsFree { stop() } else if state == .idle { start(handsFree: false) }
        case .triggerUp:
            guard state == .listening, !handsFree else { return }
            if Date().timeIntervalSince(startedAt) < 0.5 { cancel(undoable: false) } else { stop() }
        case .handsFree:
            if state == .idle { start(handsFree: true) } else if state == .listening, !handsFree { lockHandsFree() }
        case .commandMode:
            guard state == .listening, app.settings.commandMode else { return }
            mode = .command
            bar.phase = .listening(handsFree: handsFree, command: true)
        case .cancel:
            if state == .listening { cancel(undoable: true) }
        case .interrupted:
            if state == .listening, !handsFree { cancel(undoable: false) }
        case .pasteLast:
            pasteLast()
        case .copyLast:
            if let text = app.lastEntry?.finalText {
                TextInserter.copy(text)
                bar.show(.message("Copied your last dictation"), for: 2)
            }
        case .transform(let digit):
            if let transform = Transform.builtIn.first(where: { $0.digit == digit }) { run(transform) }
        }
    }

    // MARK: Recording

    func start(handsFree: Bool) {
        guard state == .idle else { return }
        guard app.microphoneGranted || AudioRecorder.permission == .authorized else {
            Task { _ = await AudioRecorder.requestPermission(); app.refreshPermissions() }
            bar.show(.error("Utter needs the microphone. Allow it in System Settings."), for: 5)
            return
        }
        editWatcher.stop()
        recovery = nil
        bar.dismissNotice()
        self.handsFree = handsFree
        mode = .dictation
        startedAt = Date()
        state = .listening
        bar.resetLevels()
        bar.phase = .listening(handsFree: handsFree, command: false)
        Sounds.play(handsFree ? .locked : .start, enabled: app.settings.playSounds)

        captured = ContextCapture.capture()
        if app.settings.useScreenContext, let pid = captured.pid, !captured.isSecure {
            screenNames = Task.detached(priority: .userInitiated) { ContextCapture.screenNames(pid: pid) }
        } else {
            screenNames = nil
        }

        let settings = app.settings
        relay.reset()
        recorder.sensitive = settings.whisperMode
        do {
            try recorder.start(deviceUID: settings.microphoneUID)
        } catch {
            state = .idle
            bar.phase = .idle
            bar.show(.error(error.localizedDescription), for: 4)
            return
        }
        if settings.muteAudioWhileDictating { OutputMuter.mute() }
        let vocabulary = app.dictionary.map { $0.replacement ?? $0.phrase }
        let url = settings.keepAudio && !captured.isSecure ? Paths.audio.appendingPathComponent("\(UUID().uuidString).wav") : nil
        audioURL = url
        let relay = self.relay
        session = Task {
            let live = try await AppleTranscriber.shared.start(engine: settings.engine, languages: settings.dictationLanguages,
                                                               vocabulary: vocabulary, saveTo: url, boostQuietSpeech: settings.whisperMode)
            relay.attach(live)
            return live
        }
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .listening else { return }
                self.bar.elapsed = Date().timeIntervalSince(self.startedAt)
                if Date().timeIntervalSince(self.startedAt) > 6 * 60 { self.stop() }
            }
        }
    }

    private func lockHandsFree() {
        handsFree = true
        bar.phase = .listening(handsFree: true, command: mode == .command)
        Sounds.play(.locked, enabled: app.settings.playSounds)
    }

    func stop() {
        guard state == .listening else { return }
        let duration = Date().timeIntervalSince(startedAt)
        endRecording()
        Sounds.play(.stop, enabled: app.settings.playSounds)
        state = .processing
        bar.phase = .processing(command: mode == .command)
        let transcript = finishTranscript()
        process(transcript, context: captured, mode: mode, duration: duration, audio: audioURL)
    }

    func cancel(undoable: Bool) {
        guard state == .listening else { return }
        let duration = Date().timeIntervalSince(startedAt)
        endRecording()
        state = .idle
        bar.phase = .idle
        if undoable, duration > 1 {
            Sounds.play(.cancel, enabled: app.settings.playSounds)
            recovery = (finishTranscript(), captured, mode, duration, audioURL)
            bar.show(.cancelled, for: 8)
        } else {
            session?.cancel()
            Task { [session] in (try? await session?.value)?.cancel() }
            if let audioURL { try? FileManager.default.removeItem(at: audioURL) }
        }
        session = nil
    }

    func undoCancel() {
        guard let (transcript, context, mode, duration, audio) = recovery, state == .idle else { return }
        recovery = nil
        bar.dismissNotice()
        state = .processing
        bar.phase = .processing(command: mode == .command)
        captured = context
        process(transcript, context: context, mode: mode, duration: duration, audio: audio)
    }

    private func endRecording() {
        recorder.stop()
        levelTimer?.invalidate()
        levelTimer = nil
        OutputMuter.restore()
    }

    private func finishTranscript() -> Task<String, Error> {
        let session = self.session
        self.session = nil
        return Task { guard let live = try await session?.value else { return "" }; return try await live.finish() }
    }

    // MARK: Processing

    private func process(_ transcriptTask: Task<String, Error>, context captured: CapturedContext, mode: DictationMode, duration: TimeInterval, audio: URL?) {
        let settings = app.settings
        let names = screenNames
        Task { @MainActor in
            let started = Date()
            let transcript: String
            do { transcript = try await transcriptTask.value.trimmed } catch {
                finish(error: "Couldn't transcribe that: \(error.localizedDescription)")
                return
            }
            guard !transcript.isEmpty else {
                finish(message: "Didn't catch anything. Check your microphone if this keeps happening.")
                if let audio { try? FileManager.default.removeItem(at: audio) }
                return
            }
            var context = captured.context
            if let names { context.screenNames = await names.value }
            let audioName = audio?.lastPathComponent

            if mode == .command {
                await runCommand(transcript, context: context, captured: captured, settings: settings, duration: duration, audio: audioName, started: started)
                return
            }

            let result = await pipeline.clean(transcript, context: context, settings: settings)
            for note in result.notes { Log.info("dictation note: \(note)") }
            let entry = HistoryEntry(rawText: transcript, finalText: result.text, appName: context.appName, bundleID: context.bundleID,
                                     category: context.category, provider: result.provider, durationSeconds: duration,
                                     processingMs: Int(Date().timeIntervalSince(started) * 1000), audioFile: audioName)
            app.addHistory(entry)
            await deliver(result.text, pressEnter: result.pressEnter, captured: captured)
            if settings.learnFromEdits, captured.editable == true { editWatcher.watch(element: captured.focused, inserted: result.text) }
        }
    }

    private func runCommand(_ instruction: String, context: DictationContext, captured: CapturedContext, settings: UtterCore.Settings,
                            duration: TimeInterval, audio: String?, started: Date) async {
        var selection = context.selectedText
        if selection == nil, captured.editable != false { selection = await TextInserter.copySelection() }
        do {
            let result = try await pipeline.command(instruction, selection: selection, context: context, settings: settings)
            let output = result.answer ?? result.text
            app.addHistory(HistoryEntry(mode: .command, rawText: instruction, finalText: output, appName: context.appName,
                                        bundleID: context.bundleID, category: context.category, provider: result.provider,
                                        durationSeconds: duration, processingMs: Int(Date().timeIntervalSince(started) * 1000),
                                        audioFile: audio, instruction: instruction))
            if let answer = result.answer {
                state = .idle
                bar.phase = .idle
                bar.show(.answer(answer), for: 30)
            } else {
                await deliver(result.text, pressEnter: false, captured: captured)
            }
        } catch {
            finish(error: "Command Mode needs an AI provider: \(error.localizedDescription)")
        }
    }

    private func deliver(_ text: String, pressEnter: Bool, captured: CapturedContext) async {
        state = .idle
        bar.phase = .idle
        guard !text.isEmpty else { return }
        if captured.editable == false || !app.accessibilityGranted || (SelfTest.isActive && !SelfTest.targetStillInFront) {
            bar.show(.noTextField(text), for: 12)
            return
        }
        await TextInserter.insert(text, pressEnter: pressEnter)
    }

    private func finish(message: String? = nil, error: String? = nil) {
        state = .idle
        bar.phase = .idle
        if let error { bar.show(.error(error), for: 6) } else if let message { bar.show(.message(message), for: 4) }
    }

    // MARK: Shortcuts

    func pasteLast() {
        guard let text = app.lastEntry?.finalText, !text.isEmpty else { return }
        Task { await TextInserter.insert(text) }
    }

    private func run(_ transform: Transform) {
        guard state == .idle else { return }
        let context = ContextCapture.capture()
        Task { @MainActor in
            var selection = context.context.selectedText
            if selection == nil { selection = await TextInserter.copySelection() }
            guard let text = selection?.nilIfEmpty else {
                bar.show(.message("Select some text first, then press ⌥\(transform.digit) to \(transform.name.lowercased()) it."), for: 4)
                return
            }
            state = .processing
            bar.phase = .processing(command: true)
            do {
                let result = try await pipeline.transform(transform, text: text, settings: app.settings)
                await deliver(result.text, pressEnter: false, captured: context)
            } catch {
                finish(error: "\(transform.name) needs an AI provider: \(error.localizedDescription)")
            }
        }
    }

    private func learned(_ words: [String]) {
        let added = words.filter { app.addWord($0, source: .learned) }
        if !added.isEmpty { bar.show(.learned(added), for: 5) }
    }
}
