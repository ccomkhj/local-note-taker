import CryptoKit
import Foundation

/// The speech models: downloaded once from Hugging Face, each at a fixed version and checked before use.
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

    /// Checked in full after the download; from then on the size will do.
    static func has(_ f: File) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url(f).path)[.size] as? Int64) == f.source.bytes
    }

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

        private func load(_ f: File, _ progress: @escaping @Sendable (Int64) -> Void) async throws {
            let watcher = Watcher(progress)
            let (temporary, response) = try await URLSession.shared.download(from: f.remote, delegate: watcher)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AudioError("The server didn't deliver the speech model. Try again later.") }
            let file = try FileHandle(forReadingFrom: temporary)
            defer { try? file.close() }
            var hash = SHA256()
            while let part = try file.read(upToCount: 1 << 24), !part.isEmpty { hash.update(data: part) }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == f.source.sha256 else { throw AudioError("The speech model arrived damaged. Try again.") }
            try? FileManager.default.removeItem(at: url(f))
            try FileManager.default.moveItem(at: temporary, to: url(f))
        }
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let progress: @Sendable (Int64) -> Void
        private var watch: NSKeyValueObservation?
        init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.progress.observe(\.completedUnitCount) { [progress] p, _ in progress(p.completedUnitCount) }
        }
    }
}
