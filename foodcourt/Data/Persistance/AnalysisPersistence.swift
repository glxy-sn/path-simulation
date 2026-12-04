import Foundation
import SwiftData

@MainActor
enum AnalysisPersistence {
    struct RecoveryReport {
        var restoredCount = 0
        var failures: [String] = []
    }

    struct OpenedHistory {
        let container: ModelContainer
        let recovery: RecoveryReport
    }

    static func open(directory: URL) throws -> OpenedHistory {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try open(indexAt: directory, historyAt: directory.appendingPathComponent("history", isDirectory: true))
    }

    static func open(libraryAt directory: URL) throws -> OpenedHistory {
        try open(indexAt: directory, historyAt: directory)
    }

    private static func open(indexAt root: URL, historyAt historyDirectory: URL) throws -> OpenedHistory {
        // Never open the shared Application Support/default.store. Other processes
        // can use that filename with an unrelated schema.
        let schema = Schema([AnalysisRecord.self])
        let configuration = ModelConfiguration(
            "FoodcourtAnalysis", schema: schema,
            url: root.appendingPathComponent("analysis.store"), cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let recovery = try restoreMissingRecords(in: container, historyDirectory: historyDirectory)
        return OpenedHistory(container: container, recovery: recovery)
    }

    /// Rebuild only missing index entries. Saved JSON, videos and existing records
    /// remain untouched, and running recovery again does not create duplicates.
    static func restoreMissingRecords(
        in container: ModelContainer, historyDirectory: URL
    ) throws -> RecoveryReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: historyDirectory.path) else { return RecoveryReport() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var indexedFolders = Set(try context.fetch(FetchDescriptor<AnalysisRecord>()).map(\.folder))
        let folders = try fm.contentsOfDirectory(
            at: historyDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var report = RecoveryReport()

        for folderURL in folders {
            let folder = folderURL.lastPathComponent
            guard !indexedFolders.contains(folder) else { continue }
            let values = try folderURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let metadataURL = folderURL.appendingPathComponent("result.json")
            guard fm.fileExists(atPath: metadataURL.path) else { continue }
            do {
                guard try metadataURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
                let saved = try JSONDecoder().decode(SavedAnalysis.self, from: Data(contentsOf: metadataURL))
                let dates = try metadataURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                let record = AnalysisRecord(
                    id: UUID(uuidString: folder) ?? UUID(),
                    date: dates.creationDate ?? dates.contentModificationDate ?? .now,
                    venueName: saved.venueName, venueType: saved.venueType,
                    widthM: saved.widthM, heightM: saved.heightM, durationSec: saved.durationSec,
                    cameraCount: saved.cameraCount,
                    // Legacy result.json files do not retain the processing mode.
                    mode: "recovered", totalVisitors: saved.totalVisitors,
                    avgDwellSeconds: saved.avgDwellSeconds, peakOccupancy: saved.peakOccupancy,
                    captureRate: saved.captureRate, folder: folder, jobId: saved.jobId
                )
                context.insert(record)
                indexedFolders.insert(folder)
                report.restoredCount += 1
            } catch {
                report.failures.append("\(folder): \(error.localizedDescription)")
            }
        }
        if report.restoredCount > 0 {
            try context.save()
        }
        return report
    }
}
