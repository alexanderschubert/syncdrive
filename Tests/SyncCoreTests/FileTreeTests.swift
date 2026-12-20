import Testing
@testable import SyncCore

@Suite struct FileTreeTests {
    private let files: [String: FileState] = [
        "a.txt": FileState(hash: "1", size: 10),
        "Fotos/2026/x.heic": FileState(hash: "2", size: 100),
        "Fotos/2026/y.heic": FileState(hash: "3", size: 200),
        "Fotos/z.txt": FileState(hash: "4", size: 5),
        "Verträge/b.pdf": FileState(hash: "5", size: 7),
        "10.txt": FileState(hash: "6", size: 1),
        "2.txt": FileState(hash: "7", size: 1),
    ]

    @Test func rootListsFoldersFirstThenFilesNaturallySorted() {
        let r = FileTree.listing(of: files, in: "")
        #expect(r.map(\.name) == ["Fotos", "Verträge", "2.txt", "10.txt", "a.txt"])
        let fotos = r[0]
        #expect(fotos.isFolder); #expect(fotos.count == 3); #expect(fotos.size == 305); #expect(fotos.path == "Fotos")
    }

    @Test func subfolderUsesFullPaths() {
        let r = FileTree.listing(of: files, in: "Fotos")
        #expect(r.map(\.name) == ["2026", "z.txt"])
        #expect(r[0].path == "Fotos/2026")
        #expect(FileTree.listing(of: files, in: "Fotos/2026").map(\.path) == ["Fotos/2026/x.heic", "Fotos/2026/y.heic"])
    }

    @Test func similarPrefixIsNotMixedUp() {
        let f = ["Foto/a": FileState(hash: "1", size: 1), "Fotos/b": FileState(hash: "2", size: 1)]
        #expect(FileTree.listing(of: f, in: "Foto").map(\.name) == ["a"])
    }

    @Test func emptyAndUnknownFolders() {
        #expect(FileTree.listing(of: [:], in: "").isEmpty)
        #expect(FileTree.listing(of: files, in: "gibt-es-nicht").isEmpty)
    }
}
