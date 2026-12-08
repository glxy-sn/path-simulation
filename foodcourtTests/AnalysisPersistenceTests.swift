import XCTest
import SwiftData
import AppKit
@testable import usee

@MainActor
final class AnalysisPersistenceTests: XCTestCase {
    private let metadata = Data("""
        {"jobId":"saved-job","venueName":"Saved venue","venueType":"Foodcourt",
         "widthM":12,"heightM":8,"startSec":0,"durationSec":120,"cameraCount":2,
         "usesScaledCanvas":true,"totalVisitors":42,"avgDwellSeconds":15,
         "peakOccupancy":9,"captureRate":0.8,"zones":[],"stops":[],
         "occupancy":[],"blobs":[],"paths":[],"overlays":[]}
        """.utf8)

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFixture(in root: URL, folder: String) throws -> URL {
        let directory = root.appendingPathComponent("history/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("result.json")
        try metadata.write(to: url)
        return url
    }

    func testRecoveryRestoresSavedFieldsAndLeavesSourceUntouched() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let source = try writeFixture(in: root, folder: id.uuidString)
        let sourceDate = try XCTUnwrap(source.resourceValues(forKeys: [.creationDateKey]).creationDate)

        let opened = try AnalysisPersistence.open(directory: root)
        XCTAssertEqual(opened.recovery.restoredCount, 1)
        XCTAssertTrue(opened.recovery.failures.isEmpty)
        XCTAssertEqual(opened.container.configurations.first?.url, root.appendingPathComponent("analysis.store"))
        let record = try XCTUnwrap(opened.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>()).first)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.folder, id.uuidString)
        XCTAssertEqual(record.date.timeIntervalSince1970, sourceDate.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(record.venueName, "Saved venue")
        XCTAssertEqual(record.jobId, "saved-job")
        XCTAssertEqual(record.totalVisitors, 42)
        XCTAssertEqual(record.cameraCount, 2)
        XCTAssertEqual(record.mode, "recovered")
        XCTAssertEqual(try Data(contentsOf: source), metadata)
    }

    func testReopeningDoesNotDuplicateRecords() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeFixture(in: root, folder: UUID().uuidString)
        do {
            let first = try AnalysisPersistence.open(directory: root)
            XCTAssertEqual(first.recovery.restoredCount, 1)
        }
        let reopened = try AnalysisPersistence.open(directory: root)
        XCTAssertEqual(reopened.recovery.restoredCount, 0)
        XCTAssertEqual(try reopened.container.mainContext.fetchCount(FetchDescriptor<AnalysisRecord>()), 1)
    }

    func testStorageRenameReopensExistingHistoryAndResolvesLegacyURLs() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let legacy = support.appendingPathComponent("Foodcourt", isDirectory: true)
        let priorAlias = support.appendingPathComponent("U See", isDirectory: true)
        let folder = UUID().uuidString
        let oldMetadata = try writeFixture(in: legacy, folder: folder)
        try FileManager.default.createSymbolicLink(atPath: priorAlias.path, withDestinationPath: "Foodcourt")
        do {
            let existing = try AnalysisPersistence.open(directory: legacy)
            let record = try XCTUnwrap(existing.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>()).first)
            record.venueName = "Name from the original database"
            try existing.container.mainContext.save()
        }

        let renamed = try USeeStorage.prepare(in: support)
        XCTAssertEqual(renamed.lastPathComponent, "usee")
        XCTAssertEqual(try USeeStorage.prepare(in: support), renamed)
        let opened = try AnalysisPersistence.open(directory: renamed)
        XCTAssertEqual(opened.recovery.restoredCount, 0)
        let records = try opened.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>())
        XCTAssertEqual(records.map(\.venueName), ["Name from the original database"])
        XCTAssertEqual(try Data(contentsOf: oldMetadata), metadata)
        XCTAssertEqual(try Data(contentsOf: priorAlias.appendingPathComponent("history/\(folder)/result.json")), metadata)
    }

    func testStorageRenameKeepsBothDirectoriesWhenDestinationExists() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let legacy = try writeFixture(in: support.appendingPathComponent("Foodcourt"), folder: UUID().uuidString)
        let current = try writeFixture(in: support.appendingPathComponent("usee"), folder: UUID().uuidString)

        XCTAssertThrowsError(try USeeStorage.prepare(in: support))
        XCTAssertEqual(try Data(contentsOf: legacy), metadata)
        XCTAssertEqual(try Data(contentsOf: current), metadata)
    }

    func testPortableLibraryReopensAtADifferentPathWithRelativeArtifacts() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original", isDirectory: true)
        let received = root.appendingPathComponent("received", isDirectory: true)
        let folder = UUID().uuidString
        let source = try writeFixture(in: root, folder: folder)
        try FileManager.default.moveItem(at: root.appendingPathComponent("history"), to: original)
        let store = HistoryStore(access: HistoryFolderAccess(original))
        var saved = try JSONDecoder().decode(SavedAnalysis.self, from: metadata)
        saved.combinedVideoFile = "combined.mp4"
        try store.writeMeta(saved, folder: folder, floorPlanSource: nil)
        let video = original.appendingPathComponent("\(folder)/combined.mp4")
        try Data([0, 1, 2]).write(to: video)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        do {
            let library = try AnalysisPersistence.open(libraryAt: original)
            let record = try XCTUnwrap(library.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>()).first)
            record.mode = "original mode"
            try library.container.mainContext.save()
        }

        try FileManager.default.moveItem(at: original, to: received)
        let library = try AnalysisPersistence.open(libraryAt: received)
        let receiverStore = HistoryStore(access: HistoryFolderAccess(received))
        XCTAssertEqual(library.recovery.restoredCount, 0)
        XCTAssertEqual(try library.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>()).map(\.mode), ["original mode"])
        let loaded = try XCTUnwrap(receiverStore.load(folder: folder))
        XCTAssertEqual(loaded.result.combinedVideoURL?.path, received.appendingPathComponent("\(folder)/combined.mp4").path)
        XCTAssertNil(receiverStore.folderURL(".."))
    }

    func testPortableHistoryStoresRawTrajectoriesAlongsideExistingArtifacts() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let historyRoot = root.appendingPathComponent("history", isDirectory: true)
        let store = HistoryStore(access: HistoryFolderAccess(historyRoot))
        var saved = try JSONDecoder().decode(SavedAnalysis.self, from: metadata)
        saved.heatmapFile = "heatmap.png"
        let folder = UUID().uuidString
        try store.writeMeta(saved, folder: folder, floorPlanSource: nil)
        let trajectory = Data("t,id,x,y,identityScore,identityLevel\n0,1,3,4,,singleCamera\n".utf8)
        let csv = root.appendingPathComponent("trajectories.csv")
        let parquet = root.appendingPathComponent("trajectories.parquet")
        let heatmap = root.appendingPathComponent("heatmap.png")
        let replay = root.appendingPathComponent("render_replay.jsonl.gz")
        try trajectory.write(to: csv)
        try Data("parquet fixture".utf8).write(to: parquet)
        try Data("heatmap fixture".utf8).write(to: heatmap)
        try Data("replay fixture".utf8).write(to: replay)
        await store.downloadArtifacts([(csv.lastPathComponent, csv), (parquet.lastPathComponent, parquet),
                                       (heatmap.lastPathComponent, heatmap), (replay.lastPathComponent, replay)], folder: folder)

        let result = try XCTUnwrap(store.load(folder: folder)?.result)
        XCTAssertEqual(result.summary.totalVisitors, 42)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.rawFiles[.trajectoryCSV])), trajectory)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.rawFiles[.trajectoryParquet])), try Data(contentsOf: parquet))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.heatmapURL)), try Data(contentsOf: heatmap))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.rawFiles[.renderReplay])), try Data(contentsOf: replay))
    }

    func testHistoryStoresPreparedHeatmapsAndPathSummary() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(access: HistoryFolderAccess(root.appendingPathComponent("history")))
        let folder = UUID().uuidString
        let manifest = try writeFixture(in: root, folder: folder)
        let directory = manifest.deletingLastPathComponent()
        let oldHeatmap = Data("legacy backend heatmap".utf8)
        try oldHeatmap.write(to: directory.appendingPathComponent("heatmap.png"))
        var result = try XCTUnwrap(store.load(folder: folder)?.result)
        result.heatmapGrid = HeatmapGrid(width: 2, height: 2, footTraffic: [3, 0, 1, 0],
                                         timeSpent: [0, 2, 0, 4], trackCount: 3, observationCount: 6)
        let visuals = try await PreparedResultVisuals.prepare(result, floorplanURL: nil, widthM: 12, heightM: 8)
        try store.writePreparedVisuals(visuals, folder: folder, onlyIfMissing: true)
        let names = ["heatmap.png", "heatmap_time_spent.png", "path_summary.png"]
        let images = try names.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
        let path = try XCTUnwrap(visuals.pathSummary)
        for data in images {
            let png = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(png.pixelsWide, path.width)
            XCTAssertEqual(png.pixelsHigh, path.height)
        }
        XCTAssertNotEqual(images[0], images[1])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("heatmap_backend.png")), oldHeatmap)
        XCTAssertEqual(try Data(contentsOf: manifest), metadata)
    }

    func testRecoveryPreservesExistingRecordsAndReportsBrokenJSON() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = UUID().uuidString
        _ = try writeFixture(in: root, folder: folder)
        let opened = try AnalysisPersistence.open(directory: root)
        let record = try XCTUnwrap(opened.container.mainContext.fetch(FetchDescriptor<AnalysisRecord>()).first)
        record.venueName = "Existing index name"
        try opened.container.mainContext.save()
        let broken = try writeFixture(in: root, folder: "broken")
        try Data("invalid JSON".utf8).write(to: broken)
        _ = try writeFixture(in: root, folder: UUID().uuidString)

        let report = try AnalysisPersistence.restoreMissingRecords(
            in: opened.container, historyDirectory: root.appendingPathComponent("history")
        )
        XCTAssertEqual(report.restoredCount, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(report.failures[0].hasPrefix("broken:"))
        XCTAssertEqual(record.venueName, "Existing index name")
        XCTAssertEqual(try opened.container.mainContext.fetchCount(FetchDescriptor<AnalysisRecord>()), 2)
        XCTAssertEqual(try String(contentsOf: broken, encoding: .utf8), "invalid JSON")
    }

    func testUnavailableStorageThrowsInsteadOfOpeningAnEmptyFallback() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data("keep this file".utf8).write(to: blocked)
        XCTAssertThrowsError(try AnalysisPersistence.open(directory: blocked))
        XCTAssertEqual(try String(contentsOf: blocked, encoding: .utf8), "keep this file")
    }
}
