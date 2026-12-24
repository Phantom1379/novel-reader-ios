import Foundation

struct ModelEntry: Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
    var template: String
    var note: String
}

@MainActor
final class DeviceModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: [String: Double] = [:]
    @Published var status: [String: String] = [:]
    private var session: URLSession!
    private var destinations: [Int: URL] = [:]
    private var ids: [Int: String] = [:]
    var onDone: ((String, URL) -> Void)?

    static let models: [ModelEntry] = [
        ModelEntry(id: "qwen25-3b", name: "Qwen2.5 3B (best Chinese)",
                   url: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf",
                   template: "chatml", note: "~2.0 GB download"),
        ModelEntry(id: "llama32-1b", name: "Llama 3.2 1B (lightest)",
                   url: "https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/main/Llama-3.2-1B-Instruct-Q4_K_M.gguf",
                   template: "llama3", note: "~0.8 GB download"),
    ]

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    static func modelsDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func isDownloaded(_ entry: ModelEntry) -> Bool {
        FileManager.default.fileExists(atPath: Self.modelsDir().appendingPathComponent(entry.id + ".gguf").path)
    }

    func start(_ entry: ModelEntry) {
        guard !isDownloaded(entry), progress[entry.id] == nil else { return }
        progress[entry.id] = 0
        status[entry.id] = "downloading"
        let task = session.downloadTask(with: URL(string: entry.url)!)
        destinations[task.taskIdentifier] = Self.modelsDir().appendingPathComponent(entry.id + ".gguf")
        ids[task.taskIdentifier] = entry.id
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let id = ids[downloadTask.taskIdentifier], totalBytesExpectedToWrite > 0 else { return }
        Task { @MainActor in self.progress[id] = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = ids[downloadTask.taskIdentifier],
              let dest = destinations[downloadTask.taskIdentifier] else { return }
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in
                self.progress[id] = nil
                self.status[id] = "done"
                self.onDone?(id, dest)
            }
        } catch {
            Task { @MainActor in
                self.progress[id] = nil
                self.status[id] = "error: \(error.localizedDescription)"
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = ids[task.taskIdentifier] else { return }
        Task { @MainActor in
            self.progress[id] = nil
            self.status[id] = "error: \(error.localizedDescription)"
        }
    }
}
