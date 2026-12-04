import Foundation
import Observation
import SwiftData

final class HistoryFolderAccess {
    let url: URL
    private let isAccessing: Bool

    init(_ url: URL) {
        self.url = url
        isAccessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessing { url.stopAccessingSecurityScopedResource() }
    }
}

@Observable
@MainActor
final class HistoryLibrary {
    struct Selection: Identifiable {
        let id = UUID()
        let store: HistoryStore
        let container: ModelContainer
    }

    private let defaults: UserDefaults
    private(set) var selection: Selection?
    private(set) var isConfigured = false
    var errorMessage: String?

    private static let pathKey = "HistoryFolderPath"
    private static let bookmarkKey = "HistoryFolderBookmark"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func restore() {
        guard selection == nil else { return }
        do {
            let appSupport = try USeeStorage.prepare()
            if let path = defaults.string(forKey: Self.pathKey) {
                var url = URL(fileURLWithPath: path, isDirectory: true)
                if let bookmark = defaults.data(forKey: Self.bookmarkKey) {
                    var stale = false
                    url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                }
                try select(url, remember: false)
            } else {
                let legacy = appSupport.appendingPathComponent("history", isDirectory: true)
                if FileManager.default.fileExists(atPath: legacy.path) {
                    let opened = try AnalysisPersistence.open(directory: appSupport)
                    didOpen(opened, access: HistoryFolderAccess(legacy))
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func choose(_ url: URL) {
        do { try select(url, remember: true) }
        catch { errorMessage = error.localizedDescription }
    }

    private func select(_ url: URL, remember: Bool) throws {
        let access = HistoryFolderAccess(url)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isWritableKey])
        guard values.isDirectory == true, values.isWritable == true else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: url])
        }
        let legacyRoot = USeeStorage.root.resolvingSymlinksInPath().path
        let selectedRoot = url.resolvingSymlinksInPath().path
        guard selectedRoot != legacyRoot, !selectedRoot.hasPrefix(legacyRoot + "/") else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Choose a folder outside U See’s Application Support directory."])
        }
        if isConfigured, selection?.store.directory.resolvingSymlinksInPath().path == selectedRoot { return }
        let opened = try AnalysisPersistence.open(libraryAt: url)
        if remember {
            let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(bookmark, forKey: Self.bookmarkKey)
            defaults.set(url.path, forKey: Self.pathKey)
        }
        didOpen(opened, access: access)
        isConfigured = true
    }

    private func didOpen(_ opened: AnalysisPersistence.OpenedHistory, access: HistoryFolderAccess) {
        selection = Selection(store: HistoryStore(access: access), container: opened.container)
        errorMessage = opened.recovery.failures.isEmpty ? nil : opened.recovery.failures.joined(separator: "\n")
    }
}
