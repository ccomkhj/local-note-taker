import CryptoKit
import Foundation
import NotesCore

/// The speech models: downloaded once from Hugging Face, each at a fixed version and checked before use.
/// Until then a file is called `.part`; what's in there is kept for the next attempt, also after quitting.
enum ModelStore {
    enum File: String, CaseIterable {
        /// Writes the words, in 14 languages.
        case words = "cohere-transcribe-2.0-Q4_K_M"
        /// Second opinions, for English.
        case second = "parakeet-rnnt-1.1b-Q4_K_M"
        case third = "cohere-transcribe-03-2026-Q4_K_M"
        /// Who is speaking when.
        case speakers = "Nemotron-3-Diarization-Q8_0"
        /// Which language it is.
        case language = "lang-id-voxlingua107-ecapa-F16"

        var name: String { rawValue }
        var takesLanguage: Bool { self == .words || self == .third }
        fileprivate var source: (repo: String, commit: String, bytes: Int64, sha256: String) {
            switch self {
            case .words: ("cohere-transcribe-2.0", "c5ee570b152bafdede71a08da15a10526d889209", 1_404_711_296, "27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890")
            case .second: ("parakeet-rnnt-1.1b", "ed23dc01082573cc3d220a4bf12f31797f55eaf6", 825_244_928, "9e8636f491867751ca5b5c18ca91adf52014b1ae406b46516a9a8680ba1049a1")
            case .third: ("cohere-transcribe-03-2026", "7353b6040bdc1be9e5a3823d99d5fe12afe88264", 1_558_162_944, "0ea56826d8bd5d74b7143a4a04e022dc1bb75452cfae49d98b6acb0c1d16a1fb")
            case .speakers: ("Nemotron-3-Diarization", "dfb4385f5adcd8a108821404b787dbf3835b4590", 108_664_384, "8bb6dbb3de10c94f2b413e83e0219f6a7c4a86e3a9be3074e2b46e17b9770028")
            case .language: ("lang-id-voxlingua107-ecapa", "e59f0f3847e77723b7d58447ef9456fa0c7e9436", 45_299_872, "1f4f1a8279a3bf6eef63ff1fe2b6e5328adb184d43cacab55557592b6197530e")
            }
        }
        fileprivate var remote: URL {
            URL(string: "https://huggingface.co/handy-computer/\(source.repo)-gguf/resolve/\(source.commit)/\(rawValue).gguf")!
        }
    }

    static let folder = ProcessInfo.processInfo.environment["LNT_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Local Note Taker/Models", isDirectory: true)
    static func url(_ f: File) -> URL { folder.appendingPathComponent(f.rawValue + ".gguf") }
    private static func part(_ f: File) -> URL { url(f).appendingPathExtension("part") }
    private static func size(_ u: URL) -> Int64? { try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int64 }

    /// Checked in full after the download; from then on the size will do.
    static func has(_ f: File) -> Bool { size(url(f)) == f.source.bytes }

    static func files(for language: String) -> [File] { [.words, .speakers, .language] + opinions(for: language) }
    /// Who else is asked about the words.
    static func opinions(for language: String) -> [File] { language == "en" ? [.second, .third] : [] }

    /// One download at a time, however many ask for it.
    static func fetch(_ files: [File], progress: @escaping @MainActor (Double) -> Void) async throws { try await Loader.shared.fetch(files, progress) }

    private actor Loader {
        static let shared = Loader()
        private var running: Task<Void, Error>?

        func fetch(_ files: [File], _ progress: @escaping @MainActor (Double) -> Void) async throws {
            while let r = running { _ = await r.result }
            let missing = files.filter { !has($0) }
            guard !missing.isEmpty else { return }
            let task = Task {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let all = missing.reduce(0) { $0 + $1.source.bytes }
                try checkSpace(for: missing.reduce(0) { $0 + max(0, $1.source.bytes - (size(part($1)) ?? 0)) })
                var done: Int64 = 0
                for f in missing {
                    let before = done
                    try await load(f) { n in Task { @MainActor in progress(Double(before + n) / Double(all)) } }
                    done += f.source.bytes
                }
            }
            running = task
            defer { running = nil }
            try await task.value
        }

        private func checkSpace(for needed: Int64) throws {
            let v = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            // The second one counts what macOS would clear away to make room, but is 0 on some disks.
            let free = max(Int64(v.volumeAvailableCapacity ?? 0), v.volumeAvailableCapacityForImportantUsage ?? 0)
            guard free >= needed else {
                throw AudioError("The speech models need \(needed.formatted(.byteCount(style: .file))) more, but only \(free.formatted(.byteCount(style: .file))) are free on this disk. Make some room and try again.")
            }
        }

        private func load(_ f: File, _ progress: @escaping @Sendable (Int64) -> Void) async throws {
            // Locked, because a second copy of the app would write into the same file.
            let fd = open(part(f).path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK, 0o644)
            guard fd >= 0 else {
                throw errno == EWOULDBLOCK ? AudioError("Another copy of the app is downloading the speech models already.") : POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let writer = Writer(file, Download(size: f.source.bytes, received: Int64(try file.seekToEnd())), progress)
            while true {
                do {
                    if !writer.download.isComplete { try await writer.receive(from: f.remote) }
                    if try sha256(file) == f.source.sha256 { break }
                    let again = writer.download.startOverDamaged()
                    try file.truncate(atOffset: 0)
                    guard again else { throw AudioError("The speech model arrived damaged. Try again.") }
                } catch where isPassing(error) {
                    guard let pause = writer.download.pause() else { throw error }
                    try await Task.sleep(for: .seconds(pause))
                }
            }
            try? FileManager.default.removeItem(at: url(f))
            try FileManager.default.moveItem(at: part(f), to: url(f))
        }

        private func sha256(_ file: FileHandle) throws -> String {
            var hash = SHA256()
            try file.seek(toOffset: 0)
            // Without the pool, every piece would stay in memory until the end.
            while try autoreleasepool(invoking: {
                guard let piece = try file.read(upToCount: 1 << 24), !piece.isEmpty else { return false }
                hash.update(data: piece)
                return true
            }) {}
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// The server had nothing useful to say, but may have later.
    private struct NotNow: LocalizedError { var errorDescription: String? { undelivered } }
    private static let undelivered = "The server didn't deliver the speech model. Try again later."

    private static func isPassing(_ e: Error) -> Bool {
        let passing: [URLError.Code] = [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]
        return e is NotNow || (e as? URLError).map { passing.contains($0.code) } == true
    }

    /// Puts what arrives into the file. Its state is touched by one attempt at a time.
    private final class Writer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        var download: Download
        private let file: FileHandle, progress: @Sendable (Int64) -> Void
        private var problem: Error?
        private var ended: CheckedContinuation<Void, Error>?

        init(_ file: FileHandle, _ download: Download, _ progress: @escaping @Sendable (Int64) -> Void) {
            (self.file, self.download, self.progress) = (file, download, progress)
        }

        /// One attempt: everything that's still missing, or as much as gets through.
        func receive(from url: URL) async throws {
            var request = URLRequest(url: url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding") // packed bytes couldn't be counted
            request.setValue(download.range, forHTTPHeaderField: "Range")
            progress(download.received)
            problem = nil
            let task = session.dataTask(with: request)
            task.delegate = self
            try await withCheckedThrowingContinuation { ended = $0; task.resume() }
            if !download.isComplete { throw URLError(.networkConnectionLost) }
        }

        private func startOver() throws {
            download.startOver()
            try file.truncate(atOffset: 0)
        }
        private func accept(_ response: URLResponse) throws {
            guard let r = response as? HTTPURLResponse else { throw AudioError(undelivered) }
            switch download.answer(status: r.statusCode, length: r.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init), range: r.value(forHTTPHeaderField: "Content-Range")) {
            case .goesOn: try file.seekToEnd()
            case .fromTheStart: try startOver()
            case .doesNotFit: try startOver(); throw NotNow()
            case .notNow: throw NotNow()
            case .never: throw AudioError(undelivered)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do { try accept(response) } catch { problem = error }
            completionHandler(problem == nil ? .allow : .cancel)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard problem == nil else { return }
            do {
                try file.write(contentsOf: data)
                download.add(data.count)
                progress(download.received)
            } catch { problem = error; dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let e = problem ?? error { ended?.resume(throwing: e) } else { ended?.resume() }
            ended = nil
        }
    }
}
