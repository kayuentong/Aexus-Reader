import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class DefaultLibraryFolderTests: XCTestCase {
    private func withTempRoot(_ body: (URL, MarginDatabase) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-default-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        try body(root, database)
    }

    func testPreferenceIsRegisteredAndPersistsNormalizedPath() throws {
        try withTempRoot { _, database in
            let definition = try MarginPreferenceCatalog.definition(for: "library.default-folder")
            XCTAssertEqual(definition.category, "library")
            XCTAssertEqual(definition.kind, .text)
            XCTAssertEqual(definition.defaultValue, .string(""))

            let homeRelative = "~/Documents/Papers"
            let normalized = MarginDefaultLibraryFolder.normalize(homeRelative)
            XCTAssertFalse(normalized.contains("~"))
            XCTAssertTrue(normalized.hasPrefix("/"))

            let record = try MarginPreferenceCatalog.set(
                MarginDefaultLibraryFolder.preferenceKey,
                value: homeRelative,
                in: database
            )
            XCTAssertEqual(record.value, .string(homeRelative))

            let observer = try MarginDatabase(path: database.databasePath)
            let loaded = try MarginPreferenceCatalog.get(MarginDefaultLibraryFolder.preferenceKey, in: observer)
            XCTAssertEqual(loaded.value, .string(homeRelative))
            XCTAssertEqual(loaded.source, "stored")
        }
    }

    func testEnumerateSkipsAlreadyImportedOriginalsAndPreservesRelativeFolders() throws {
        try withTempRoot { root, _ in
            let nested = root.appendingPathComponent("Math/Algebra", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let fresh = nested.appendingPathComponent("new.md")
            let known = nested.appendingPathComponent("known.md")
            try "# Fresh\n".write(to: fresh, atomically: true, encoding: .utf8)
            try "# Known\n".write(to: known, atomically: true, encoding: .utf8)

            let existing = [
                MarginDocument(
                    title: "Known",
                    filePath: "/tmp/managed/known.md",
                    format: .markdown,
                    pageCount: 1,
                    originalFilePath: known.path
                )
            ]

            let pending = try MarginDefaultLibraryFolder.enumeratePendingImports(
                root: root,
                existingDocuments: existing
            )
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending[0].url.standardizedFileURL, fresh.standardizedFileURL)
            XCTAssertEqual(pending[0].relativeDirectories, ["Math", "Algebra"])
        }
    }

    func testEnsureFolderIDReusesExistingTree() throws {
        try withTempRoot { _, database in
            var folders: [CategoryFolder] = []
            let first = try MarginDefaultLibraryFolder.ensureFolderID(
                for: ["Research", "Papers"],
                folders: &folders,
                database: database
            )
            let second = try MarginDefaultLibraryFolder.ensureFolderID(
                for: ["Research", "Papers"],
                folders: &folders,
                database: database
            )
            XCTAssertEqual(first, second)
            XCTAssertEqual(folders.filter { $0.name == "Research" }.count, 1)
            XCTAssertEqual(folders.filter { $0.name == "Papers" }.count, 1)

            let child = try MarginDefaultLibraryFolder.ensureFolderID(
                for: ["Research", "Notes"],
                folders: &folders,
                database: database
            )
            XCTAssertNotEqual(child, first)
            XCTAssertEqual(folders.filter { $0.name == "Research" }.count, 1)
            XCTAssertEqual(Set(folders.map(\.name)), Set(["Research", "Papers", "Notes"]))
        }
    }

    func testStoreSyncImportsNewFilesFromDefaultFolder() async throws {
        try await withTempRootAsync { root, database in
            let papers = root.appendingPathComponent("Papers", isDirectory: true)
            try FileManager.default.createDirectory(at: papers, withIntermediateDirectories: true)
            let note = papers.appendingPathComponent("scan-me.md")
            try "# Scan Me\n\nHello from the default library folder.\n"
                .write(to: note, atomically: true, encoding: .utf8)

            let store = MarginWorkspaceStore(
                database: database,
                preferencePersistencePolicy: .synchronous
            )
            store.defaultLibraryFolderPath = papers.path
            let imported = await store.syncDefaultLibraryFolder(force: true)
            XCTAssertEqual(imported.count, 1)
            XCTAssertEqual(imported.first?.originalFilePath, note.path)

            let again = await store.syncDefaultLibraryFolder(force: true)
            XCTAssertTrue(again.isEmpty, "Second scan must not re-import the same original path")
            XCTAssertEqual(
                try MarginPreferenceCatalog.get(MarginDefaultLibraryFolder.preferenceKey, in: database).value,
                .string(papers.path)
            )
        }
    }

    private func withTempRootAsync(_ body: @MainActor (URL, MarginDatabase) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-default-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        try await body(root, database)
    }
}
