import XCTest
import SwiftData
@testable import foodcourt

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
