import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia

/// Screen + system audio (ScreenCaptureKit) + mic -> one mp4.
/// Mic: SCK on macOS 15+, AVAudioEngine only on older macOS (never created on 15+).
/// All sample handling runs on the serial queue `q`, so there are no locks.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    var onUnexpectedStop: (() -> Void)?

    private let q = DispatchQueue(label: "skima.recorder")
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var vIn: AVAssetWriterInput?
    private var aIn: AVAssetWriterInput?
    private var timer: DispatchSourceTimer?
    private var micEngine: AVAudioEngine?   // only ever set on macOS < 15
    // Optional separate tracks ("You" = mic, "Them" = call audio), time-aligned with the mix, for transcription.
    private var micFile: AVAudioFile?, sysFile: AVAudioFile?
    private var trackURLs: [URL] = []

    private var sysConv: AVAudioConverter?
    private var micConv: AVAudioConverter?
    private var sys: [Float] = [], mic: [Float] = []   // mono FIFOs
    private var startHost = 0.0            // host-clock seconds at session start
    private var framesWritten = 0
    struct VStats { var seen = 0, noInfo = 0, notComplete = 0, noWriter = 0, notReady = 0, appended = 0, appendFailed = 0; var lastError = "" }
    private var vStats = VStats()   // where video frames went; logged at stop
    private let maxFifo = 24_000           // 1s cap: bounds latency if a source runs ahead

    struct RecError: Error, CustomStringConvertible { let description: String }

    private static func hostNow() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    // MARK: start / stop

    /// `tracks`: where to also write the mic-only and call-audio-only tracks (for transcription), or nil.
    /// Encoder settings (hardware H.264). Test knobs: PIP_VBR bits/s (0 = none), PIP_VQ quality 0...1.
    static func videoProps(_ env: [String: String], sharp: Bool, pixels: Int) -> [String: Any] {
        // No B-frames: reordering makes the encoder hold several frames back, and screen capture only has a few buffers to give.
        var p: [String: Any] = [AVVideoMaxKeyFrameIntervalKey: 100, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                AVVideoAllowFrameReorderingKey: false]
        // about 0.17 bits per pixel per frame at 10 fps, between 4 and 10 Mbit/s; static screens use far less
        let br = Int(env["PIP_VBR"] ?? "") ?? (sharp ? min(10_000_000, max(4_000_000, Int(Double(pixels) * 10 * 0.17))) : 1_500_000)
        if br > 0 { p[AVVideoAverageBitRateKey] = br }
        if let q = Double(env["PIP_VQ"] ?? "") { p[AVVideoQualityKey] = q }
        return p
    }

    func start(to url: URL, tracks: (mic: URL, sys: URL)? = nil, sharp: Bool = true) async throws {
        if #unavailable(macOS 15.0) {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecError(description: "Microphone permission denied") }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw RecError(description: "No display found")
        }
        let env = ProcessInfo.processInfo.environment   // PIP_VW / PIP_VBR / PIP_VQ: test knobs for tuning video quality
        // "Best" (sharp): the screen's real resolution, capped at 4K (H.264 hardware limit). Measured on an M-series Mac: 1280, 1920 and
        // native 2940 wide all cost the same RAM and CPU. "Light": 1280 wide, for older machines nobody has tested yet.
        let native = Int(Double(display.width) * Double(NSScreen.main?.backingScaleFactor ?? 2))
        let target = sharp ? min(3840, native) : 1280
        let w = (Int(env["PIP_VW"] ?? "") ?? target) / 2 * 2, h = max(2, Int((Double(w) * Double(display.height) / Double(display.width)) / 2) * 2)

        let cfg = SCStreamConfiguration()
        cfg.width = w; cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 10)   // 10 fps is plenty for calls/demos
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.queueDepth = 3
        cfg.showsCursor = true
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 24_000     // speech-grade mono: half the data, and what transcription models want
        cfg.channelCount = 1
        if #available(macOS 15.0, *) { cfg.captureMicrophone = true }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 1)   // crash-safe file
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: Self.videoProps(env, sharp: sharp, pixels: w * h)])
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 24_000, AVEncoderBitRateKey: 64_000])
        // Live capture: encode each frame as it arrives. Without this the writer holds frames back to interleave with audio,
        // screen capture runs out of its 3 buffers after a handful of frames, and the video freezes while the audio carries on.
        vIn.expectsMediaDataInRealTime = true; aIn.expectsMediaDataInRealTime = true
        vIn.expectsMediaDataInRealTime = true; aIn.expectsMediaDataInRealTime = true
        writer.add(vIn); writer.add(aIn)
        guard writer.startWriting() else { throw writer.error ?? RecError(description: "writer failed to start") }

        do {
            if let tracks {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
                                               AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
                try FileManager.default.createDirectory(at: tracks.mic.deletingLastPathComponent(), withIntermediateDirectories: true)
                micFile = try AVAudioFile(forWriting: tracks.mic, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                sysFile = try AVAudioFile(forWriting: tracks.sys, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                trackURLs = [tracks.mic, tracks.sys]
            }
            let t0 = Recorder.hostNow()
            writer.startSession(atSourceTime: t0)
            (self.writer, self.vIn, self.aIn) = (writer, vIn, aIn)
            startHost = t0.seconds; framesWritten = 0; vStats = VStats()
            sys = []; mic = []; sysConv = nil; micConv = nil

            // never record our own window/menu bar icon
            let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: q)
            if #available(macOS 15.0, *) {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q)
            } else {
                try startMicEngine()   // legacy path: AVAudioEngine only exists here
            }
            self.stream = stream

            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(50))   // 10 Hz, coalesced wakeups
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume(); timer = t

            try await stream.startCapture()
        } catch {
            // a failed start must not leave an empty file or a half-built pipeline behind
            micEngine?.inputNode.removeTap(onBus: 0); micEngine?.stop(); micEngine = nil
            timer?.cancel(); timer = nil
            self.stream = nil; self.writer = nil
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            micFile = nil; sysFile = nil
            for t in trackURLs { try? FileManager.default.removeItem(at: t) }
            trackURLs = []
            throw error
        }
    }

    func stop() async throws {
        guard let stream, let writer, let vIn, let aIn else { return }
        micEngine?.inputNode.removeTap(onBus: 0); micEngine?.stop(); micEngine = nil
        try? await stream.stopCapture()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            q.async { self.timer?.cancel(); self.timer = nil; c.resume() }   // drain queue
        }
        self.stream = nil; self.writer = nil
        micFile = nil; sysFile = nil   // closes (finalizes) the track files
        trackURLs = []
        logLine("video frames: \(vStats)")
        vIn.markAsFinished(); aIn.markAsFinished()
        writer.endSession(atSourceTime: Recorder.hostNow())
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RecError(description: "writer status \(writer.status.rawValue)") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.onUnexpectedStop?() }
    }

    // MARK: samples (all on q)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid else { return }
        switch type {
        case .screen:
            vStats.seen += 1
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int else { vStats.noInfo += 1; return }
            guard SCFrameStatus(rawValue: raw) == .complete else { vStats.notComplete += 1; return }
            guard let vIn, writer?.status == .writing else { vStats.noWriter += 1; return }
            guard vIn.isReadyForMoreMediaData else { vStats.notReady += 1; return }
            if vIn.append(sb) { vStats.appended += 1 } else { vStats.appendFailed += 1; vStats.lastError = "\(String(describing: writer?.error))" }
        case .audio:
            if let p = pcm(from: sb), let l = toTarget(p, conv: &sysConv) { append(l, mic: false) }
        default:
            if #available(macOS 15.0, *), type == .microphone,
               let p = pcm(from: sb), let l = toTarget(p, conv: &micConv) { append(l, mic: true) }
        }
    }

    private func startMicEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            guard let self, let l = self.toTarget(buf, conv: &self.micConv) else { return }
            self.q.async { self.append(l, mic: true) }   // convert on tap thread, queue the copy
        }
        try engine.start()
        micEngine = engine
    }

    private func pcm(from sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = sb.formatDescription, var asbd = desc.audioStreamBasicDescription,
              let fmt = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return nil }
        buf.frameLength = frames
        let st = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: buf.mutableAudioBufferList)
        return st == noErr ? buf : nil
    }

    /// Converts any PCM to 24k mono float and returns a copied sample array.
    private func toTarget(_ b: AVAudioPCMBuffer, conv: inout AVAudioConverter?) -> [Float]? {
        if conv == nil || conv!.inputFormat != b.format { conv = AVAudioConverter(from: b.format, to: target) }
        guard let c = conv else { return nil }
        let cap = AVAudioFrameCount(Double(b.frameLength) * 24_000 / b.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        c.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return b
        }
        guard err == nil, let ch = out.floatChannelData else { return nil }
        let n = Int(out.frameLength)
        return Array(UnsafeBufferPointer(start: ch[0], count: n))
    }

    private func append(_ x: [Float], mic isMic: Bool) {
        if isMic { mic += x; if mic.count > maxFifo { mic.removeFirst(mic.count - maxFifo) } }
        else { sys += x; if sys.count > maxFifo { sys.removeFirst(sys.count - maxFifo) } }
    }

    // MARK: mixer, driven by the wall clock so the audio track never has gaps

    private func tick() {
        guard let aIn, writer?.status == .writing, aIn.isReadyForMoreMediaData else { return }
        let due = Int((Recorder.hostNow().seconds - startHost) * 24_000) - framesWritten
        guard due >= 480 else { return }

        let m = pop(&mic, due), c = pop(&sys, due)    // zero-padded to exactly `due` samples, so the tracks stay aligned
        var l = [Float](repeating: 0, count: due)
        for i in 0..<due { l[i] = max(-1, min(1, m[i] + c[i])) }
        if let f = micFile { write(m, to: f) }
        if let f = sysFile { write(c, to: f) }

        guard let buf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(due)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(due)
        l.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: due) }

        let pts = CMTime(seconds: startHost, preferredTimescale: 24_000) + CMTime(value: CMTimeValue(framesWritten), timescale: 24_000)
        if let sb = sampleBuffer(from: buf, pts: pts) { aIn.append(sb) }
        framesWritten += due
    }

    private func pop(_ f: inout [Float], _ n: Int) -> [Float] {
        let k = min(n, f.count)
        var out = Array(f.prefix(k)); f.removeFirst(k)
        if k < n { out += [Float](repeating: 0, count: n - k) }
        return out
    }

    private func write(_ x: [Float], to f: AVAudioFile) {
        guard let buf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(x.count)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: x.count) }
        try? f.write(from: buf)
    }

    private func sampleBuffer(from buf: AVAudioPCMBuffer, pts: CMTime) -> CMSampleBuffer? {
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: buf.format.streamDescription, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24_000), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                   formatDescription: fd, sampleCount: CMItemCount(buf.frameLength),
                                   sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                   sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sb) == noErr, let sb else { return nil }
        let st = CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: kCFAllocatorDefault,
                                                                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
                                                                bufferList: buf.audioBufferList)
        return st == noErr ? sb : nil
    }
}
