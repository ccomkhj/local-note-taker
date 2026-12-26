import AVFoundation
import CoreAudio
import NotesCore
import os

let log = Logger(subsystem: "com.localnotetaker.app", category: "audio")

/// Captures one track — the microphone, or everything the Mac plays — as 16 kHz mono, and keeps it alive through
/// device changes: plugging in headphones or AirPods connecting mid-call must not end the recording.
///
/// Core Audio calls can block for seconds when a device misbehaves, so all of them happen on `control`, never on
/// the main thread.
final class AudioCapture: @unchecked Sendable {
    enum Source: Equatable {
        case microphone(uid: String?)
        case system
    }
    /// 16 kHz mono samples and the host time of the first one. Called on a private queue, in order.
    typealias Handler = @Sendable (_ samples: [Float], _ hostTime: Double) -> Void

    private let source: Source
    private let handler: Handler
    private let control: DispatchQueue
    private let io: DispatchQueue

    // Confined to `control`.
    /// Several people around one Mac: a headset's microphone would only hear the person wearing it.
    private var isRoom = false
    private var device = AudioObjectID.none
    private var aggregate = AudioObjectID.none
    private var tap = AudioObjectID.none
    private var proc: AudioDeviceIOProcID?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var running = false
    private var restartPending = false
    private var watchdog: DispatchSourceTimer?
    private var startedAt = 0.0
    private var failures = 0

    // Confined to `io`.
    private var resampler: Resampler?
    private var bare = BareMicrophone()
    private var channels = 0

    private let lastBuffer = OSAllocatedUnfairLock(initialState: 0.0)

    init(_ source: Source, inRoom: Bool = false, handler: @escaping Handler) {
        self.source = source
        isRoom = inRoom
        self.handler = handler
        let n = source == .system ? "system" : "mic"
        control = DispatchQueue(label: "capture.\(n).control", qos: .userInitiated)
        io = DispatchQueue(label: "capture.\(n).io", qos: .userInteractive)
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            control.async { [self] in
                running = true
                listenForRouteChanges()
                startWatchdog()
                do {
                    try open()
                    c.resume()
                } catch {
                    // The watchdog keeps trying: a device may turn up later.
                    log.error("start: \(error.localizedDescription, privacy: .public)")
                    c.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            control.async { [self] in
                running = false
                watchdog?.cancel()
                watchdog = nil
                for (id, a, block) in listeners {
                    var a = a
                    AudioObjectRemovePropertyListenerBlock(id, &a, control, block)
                }
                listeners = []
                close()
                io.async { c.resume() } // after the last buffer
            }
        }
    }

    /// Start over with a fresh device.
    func reopen() { control.async { [self] in reopenSoon() } }

    /// A call began after all: back to the usual microphone, if that's another one.
    func leaveRoom() {
        control.async { [self] in
            guard isRoom else { return }
            isRoom = false
            if source == .microphone(uid: nil), AudioObjectID.roomInput != nil { reopenSoon() }
        }
    }

    // MARK: Opening and closing (control queue)

    private func open() throws {
        close()
        startedAt = HostClock.now
        switch source {
        case .microphone(let uid):
            guard let d = uid.flatMap(AudioObjectID.input(uid:)) ?? (isRoom ? AudioObjectID.roomInput : nil) ?? AudioObjectID.defaultInput else {
                throw AudioError("No microphone found.")
            }
            device = d
        case .system:
            device = try openTap()
        }
        let id = device, isTap = source == .system, builtIn = !isTap && id.isBuiltIn
        let err = AudioDeviceCreateIOProcIDWithBlock(&proc, id, io) { [weak self] _, input, time, _, _ in
            self?.receive(input, time, device: id, isTap: isTap, builtIn: builtIn)
        }
        guard err == noErr, let proc else { close(); throw AudioError("Could not open the audio device (\(err)).") }
        let s = AudioDeviceStart(id, proc)
        guard s == noErr else { close(); throw AudioError("Could not start the audio device (\(s)).") }
        log.info("opened \(isTap ? "system" : "mic", privacy: .public) device \(id.name ?? "?", privacy: .private)")
    }

    /// A tap on everything the Mac plays except this app's own sounds, wrapped in a private device to read it from.
    private func openTap() throws -> AudioObjectID {
        let mine = AudioObjectID.process(pid: getpid())
        let d = CATapDescription(stereoGlobalTapButExcludeProcesses: mine.map { [$0] } ?? [])
        d.uuid = UUID()
        d.name = "Local Note Taker"
        d.isPrivate = true
        d.muteBehavior = .unmuted
        var err = AudioHardwareCreateProcessTap(d, &tap)
        guard err == noErr else { throw AudioError("macOS refused access to system audio (\(err)).") }
        guard let out = AudioObjectID.defaultOutput?.uid else { close(); throw AudioError("No sound output found.") }
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Local Note Taker",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: out,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: out]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]],
        ]
        err = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggregate)
        guard err == noErr else { close(); throw AudioError("Could not listen to system audio (\(err)).") }
        return aggregate
    }

    private func close() {
        if let proc, device != .none {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        device = .none
        if aggregate != .none { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = .none }
        if tap != .none { AudioHardwareDestroyProcessTap(tap); tap = .none }
        io.async { [self] in resampler = nil }
    }

    // MARK: Staying alive

    private func listenForRouteChanges() {
        let selector = source == .system ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
        listen(.system, AudioObjectID.address(selector))
        if case .microphone(.some) = source { listen(.system, AudioObjectID.address(kAudioHardwarePropertyDevices)) }
    }

    private func listen(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) {
        var a = address
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reopenSoon() }
        if AudioObjectAddPropertyListenerBlock(id, &a, control, block) == noErr { listeners.append((id, address, block)) }
    }

    /// Route changes come in bursts; act once they settle.
    private func reopenSoon() {
        guard running, !restartPending else { return }
        restartPending = true
        control.asyncAfter(deadline: .now() + 0.4) { [self] in
            restartPending = false
            guard running else { return }
            do { try open(); failures = 0 } catch { log.error("reopen: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// An open device delivers buffers all the time, sound or not. If they stop, open it again.
    private func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: control)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in
            guard let self, running, !restartPending else { return }
            let heard = lastBuffer.withLock { $0 }
            if heard > startedAt + 5 { failures = 0 } // it worked, so the next dropout is a new one
            let quiet = HostClock.now - max(heard, startedAt)
            guard quiet > 3 * Double(min(failures, 9) + 1) else { return }
            failures += 1
            log.warning("no audio for \(quiet, privacy: .public)s, reopening")
            do { try open() } catch { log.error("reopen: \(error.localizedDescription, privacy: .public)") }
        }
        t.resume()
        watchdog = t
    }

    // MARK: Receiving (io queue)

    private func receive(_ list: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>, device: AudioObjectID, isTap: Bool, builtIn: Bool) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        // If the output device also has microphones their buffers come first; the tap is always last.
        guard let b = isTap ? buffers.last : buffers.first, let data = b.mData, b.mNumberChannels > 0 else { return }
        let ch = Int(b.mNumberChannels), n = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
        guard n > 0 else { return }
        let now = HostClock.now
        lastBuffer.withLock { $0 = now }
        let x = data.assumingMemoryBound(to: Float.self)
        // Average two channels; with more (mic arrays, audio interfaces) the first one is the usable signal.
        var mono = [Float](repeating: 0, count: n)
        if ch == 2 { for i in 0..<n { mono[i] = (x[2 * i] + x[2 * i + 1]) / 2 } } else { for i in 0..<n { mono[i] = x[i * ch] } }

        let nominal = device.read(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 48000
        if resampler?.rate != nominal { resampler = Resampler(from: nominal) }
        let t = time.pointee.mFlags.contains(.hostTimeValid) ? HostClock.seconds(time.pointee.mHostTime) : now - Double(n) / nominal
        guard let out = resampler?.convert(mono), !out.isEmpty else { return }
        // Asked anew for every buffer: another app can change this while the device is open.
        let all = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        if all != channels {
            channels = all
            log.notice("\(isTap ? "system" : "mic", privacy: .public): \(all) channels, bare: \(BareMicrophone.isBare(channels: all, builtIn: builtIn), privacy: .public)")
        }
        handler(bare.process(out, channels: all, builtIn: builtIn), t)
    }
}

/// Streaming conversion to 16 kHz.
final class Resampler {
    let rate: Double
    private let converter: AVAudioConverter?
    private let input: AVAudioFormat, output: AVAudioFormat

    init?(from rate: Double) {
        guard rate > 0, let i = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let o = AVAudioFormat(standardFormatWithSampleRate: Double(VoiceFeatures.sampleRate), channels: 1) else { return nil }
        self.rate = rate
        input = i
        output = o
        converter = rate == o.sampleRate ? nil : AVAudioConverter(from: i, to: o)
    }

    func convert(_ x: [Float]) -> [Float] {
        guard let converter else { return x }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(x.count)),
              let outBuf = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(x.count) * output.sampleRate / rate) + 64)
        else { return [] }
        inBuf.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { inBuf.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        var given = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return inBuf
        }
        guard err == nil else { return [] }
        return Array(UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
    }
}
