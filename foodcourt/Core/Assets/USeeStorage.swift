import Foundation

enum USeeStorage {
    nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("usee", isDirectory: true)
    }

    static func prepare(in support: URL = root.deletingLastPathComponent()) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let destination = support.appendingPathComponent("usee", isDirectory: true)
        let legacyDirectories = try files.contentsOfDirectory(
            at: support, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ).filter { entry in
            let name = entry.lastPathComponent.lowercased()
            guard name == "foodcourt" || name == "u see" else { return false }
            let attributes = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return attributes.isDirectory == true && attributes.isSymbolicLink != true
        }

        guard legacyDirectories.count <= 1 else { throw MigrationError.conflictingFolders }
        if let legacy = legacyDirectories.first {
            guard !files.fileExists(atPath: destination.path) else { throw MigrationError.conflictingFolders }
            try files.moveItem(at: legacy, to: destination)
            do {
                // Reports and older builds may still contain absolute URLs under the previous name.
                try files.createSymbolicLink(atPath: legacy.path, withDestinationPath: destination.lastPathComponent)
            } catch {
                try files.moveItem(at: destination, to: legacy)
                throw error
            }
        }

        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        return destination
    }

    private enum MigrationError: LocalizedError {
        case conflictingFolders

        var errorDescription: String? {
            "U See found separate data folders in Application Support. The folders were kept intact."
        }
    }
}
