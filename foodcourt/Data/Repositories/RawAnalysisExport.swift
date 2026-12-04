import Foundation

enum RawAnalysisFile: String, CaseIterable {
    case trajectoryCSV = "trajectories.csv"
    case trajectoryParquet = "trajectories.parquet"
    case performance = "performance.json"
    case fusionDiagnostics = "fusion_diagnostics.json"

    func localBackendURL(jobId: String?) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard let jobId, !jobId.isEmpty, jobId.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        let workDirectory: URL
        if let override = ProcessInfo.processInfo.environment["PRISM_WORKDIR"], !override.isEmpty {
            workDirectory = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            workDirectory = USeeStorage.root.appendingPathComponent("work", isDirectory: true)
        }
        let file = workDirectory.appendingPathComponent(jobId, isDirectory: true).appendingPathComponent(rawValue)
        return FileManager.default.isReadableFile(atPath: file.path) ? file : nil
    }
}

struct AnalysisRunMetadata: Codable {
    struct Camera: Codable {
        let id: String
        let label: String
        let sourceFile: String
        let frameWidth: Int
        let frameHeight: Int
        let timelineStartSec: Double
        let sourceStartSec: Double
        let durationSec: Double?
        let timeOffsetSec: Double
        let calibration: CalibrationDTO?
    }

    let submittedAt: Date
    let mode: String
    let blurPeople: Bool
    let cameras: [Camera]

    init(request: JobRequestDTO) {
        submittedAt = .now
        mode = request.mode
        blurPeople = request.options.blurPeople
        cameras = request.cameras.map { camera in
            Camera(id: camera.cameraId, label: camera.label,
                   sourceFile: URL(fileURLWithPath: camera.videoPath).lastPathComponent,
                   frameWidth: camera.frameWidth, frameHeight: camera.frameHeight,
                   timelineStartSec: camera.startSec, sourceStartSec: camera.startSec + camera.timeOffsetSec,
                   durationSec: camera.durationSec, timeOffsetSec: camera.timeOffsetSec,
                   calibration: camera.calibration)
        }
    }
}

enum RawAnalysisExport {
    static func files(for session: AnalysisSession, result: AnalysisResult) -> [String: URL] {
        var available = result.rawFiles
        if let diagnostics = result.fusionDiagnosticsURL { available[.fusionDiagnostics] = diagnostics }
        var files: [String: URL] = [:]
        for artifact in RawAnalysisFile.allCases {
            if let file = available[artifact], !file.isFileURL || FileManager.default.isReadableFile(atPath: file.path) {
                files[artifact.rawValue] = file
            } else if let file = artifact.localBackendURL(jobId: result.jobId ?? session.jobId) {
                files[artifact.rawValue] = file
            }
        }
        if !session.usesScaledCanvas, let plan = session.floorPlanURL,
           FileManager.default.isReadableFile(atPath: plan.path) {
            files[plan.pathExtension.isEmpty ? "floorplan" : "floorplan.\(plan.pathExtension)"] = plan
        }
        return files
    }

    nonisolated static func write(to destination: URL, analysisJSON: Data, summaryCSV: Data,
                                  files: [String: URL]) async throws {
        let manager = FileManager.default
        let hasAccess = destination.startAccessingSecurityScopedResource()
        defer { if hasAccess { destination.stopAccessingSecurityScopedResource() } }
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
        let temporaryZIP = destination.deletingLastPathComponent().appendingPathComponent(".usee-\(UUID()).zip")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? manager.removeItem(at: staging)
            try? manager.removeItem(at: temporaryZIP)
        }

        try analysisJSON.write(to: folder.appendingPathComponent("analysis.json"))
        try summaryCSV.write(to: folder.appendingPathComponent("summary.csv"))
        for (name, source) in files {
            let target = folder.appendingPathComponent(name)
            if source.isFileURL {
                let sourceAccess = source.startAccessingSecurityScopedResource()
                defer { if sourceAccess { source.stopAccessingSecurityScopedResource() } }
                try manager.copyItem(at: source, to: target)
            } else {
                let (download, response) = try await URLSession.shared.download(from: source)
                defer { try? manager.removeItem(at: download) }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                try manager.moveItem(at: download, to: target)
            }
        }

        var coordinationError: NSError?
        var archiveError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { archive in
            do { try manager.copyItem(at: archive, to: temporaryZIP) }
            catch { archiveError = error }
        }
        if let archiveError { throw archiveError }
        if let coordinationError { throw coordinationError }

        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporaryZIP)
        } else {
            try manager.moveItem(at: temporaryZIP, to: destination)
        }
    }
}
