import Darwin
import Foundation

struct DGZCrashFileItem: Identifiable, Equatable {
    var id: String { fileURL.path }
    let fileName: String
    let fileURL: URL
    let grantDirectory: String
    let modifiedDate: Date
    let fileSize: Int64
    let fromPanicsDirectory: Bool
    let report: DGZIPSReport
}

struct DGZCrashSourceState: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let accessible: Bool
    let count: Int
}

struct DGZCrashScanResult {
    let items: [DGZCrashFileItem]
    let sources: [DGZCrashSourceState]
    let xpcInterrupted: Bool
    let skippedCount: Int
}

enum DGZCrashService {
    static let maxFiles = 300
    private static let headReadLimit = 262_144

    private struct Candidate {
        let url: URL
        let grantRoot: String
        let mtime: Date
        let size: Int64
        let isPanicsDir: Bool
    }

    static var roots: [String] {
        [
            // Local 3105 CrashLogCleaner root (user CrashReporter, Panics subdir).
            "/private/var/mobile/Library/Logs/CrashReporter",
            // Erosion CrashDiagnosticsView root (osanalytics DiagnosticReports).
            "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.osanalytics/Library/Logs/DiagnosticReports",
        ]
    }

    private static let subDirNames = ["", "Panics", "Retired", "Assistant"]

    static func scanReports() async -> DGZCrashScanResult {
        await Task.detached(priority: .userInitiated) {
            Self.scanSync()
        }.value
    }

    static func scanSync() -> DGZCrashScanResult {
        var allItems: [DGZCrashFileItem] = []
        var sources: [DGZCrashSourceState] = []
        var skipped = 0
        var xpcInterrupted = false

        for root in roots {
            if xpcInterrupted { break }
            do {
                let outcome: (items: [DGZCrashFileItem], skipped: Int) = try SandboxAccess.withGrant(directory: root, writable: false) {
                    var candidates: [Candidate] = []
                    for sub in subDirNames {
                        let dirPath = sub.isEmpty ? root : (root as NSString).appendingPathComponent(sub)
                        var dst = stat()
                        guard lstat(dirPath, &dst) == 0, (dst.st_mode & S_IFMT) == S_IFDIR else { continue }
                        let isPanics = sub.lowercased().contains("panic")
                        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { continue }
                        for name in names {
                            let ext = (name as NSString).pathExtension.lowercased()
                            guard ext == "ips" || ext == "panic" else { continue }
                            let filePath = (dirPath as NSString).appendingPathComponent(name)
                            var st = stat()
                            guard lstat(filePath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                            candidates.append(Candidate(
                                url: URL(fileURLWithPath: filePath),
                                grantRoot: root,
                                mtime: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                size: Int64(st.st_size),
                                isPanicsDir: isPanics
                            ))
                        }
                    }
                    candidates.sort { $0.mtime > $1.mtime }
                    // Parse inside the active grant so non-kernel backends can read file bytes.
                    let capped = Array(candidates.prefix(maxFiles))
                    var items: [DGZCrashFileItem] = []
                    var dropCount = 0
                    for c in capped {
                        guard let data = readHead(atPath: c.url.path, maxBytes: headReadLimit),
                              let report = DGZCrashCore.parseIPS(data, fileName: c.url.lastPathComponent, fromPanicsDirectory: c.isPanicsDir)
                        else {
                            dropCount += 1
                            continue
                        }
                        items.append(DGZCrashFileItem(
                            fileName: c.url.lastPathComponent,
                            fileURL: c.url,
                            grantDirectory: c.grantRoot,
                            modifiedDate: c.mtime,
                            fileSize: c.size,
                            fromPanicsDirectory: c.isPanicsDir,
                            report: report
                        ))
                    }
                    return (items, dropCount)
                }
                allItems.append(contentsOf: outcome.items)
                skipped += outcome.skipped
                sources.append(DGZCrashSourceState(path: root, accessible: true, count: outcome.items.count))
            } catch {
                if DGZAIService.isXPCInterrupted(error) {
                    xpcInterrupted = true
                    sources.append(DGZCrashSourceState(path: root, accessible: false, count: 0))
                    break
                }
                sources.append(DGZCrashSourceState(path: root, accessible: false, count: 0))
            }
        }

        allItems.sort { $0.modifiedDate > $1.modifiedDate }
        return DGZCrashScanResult(
            items: Array(allItems.prefix(maxFiles)),
            sources: sources,
            xpcInterrupted: xpcInterrupted,
            skippedCount: skipped
        )
    }

    static func loadFullText(for item: DGZCrashFileItem) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                return try SandboxAccess.withGrant(directory: item.grantDirectory, writable: false) {
                    readHead(atPath: item.fileURL.path, maxBytes: 4_194_304).map { String(decoding: $0, as: UTF8.self) }
                }
            } catch {
                return nil
            }
        }.value
    }

    private static func readHead(atPath path: String, maxBytes: Int) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? fh.close() }
        return try? fh.read(upToCount: maxBytes)
    }
}
