import Darwin
import Foundation
import Testing
@testable import PacemarkCore

@Suite struct PacemarkCommandInstallerTests {
    @Test(arguments: [true, false])
    func installsAndRemovesTheCommand(onPATH: Bool) async throws {
        let fixture = try InstallerFixture()
        let path = onPATH ? "/usr/bin:\(fixture.bin.path):/bin" : "/usr/bin:/bin"
        let installer = fixture.installer(path: path)
        let installed = PacemarkCommandStatus.installed(path: fixture.link.path, onPATH: onPATH)
        #expect(await installer.status() == .notInstalled)
        #expect(try await installer.install() == installed)
        #expect(try await installer.install() == installed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.link.path) == fixture.executable.path)
        #expect(await installer.status() == installed)
        #expect(try await installer.remove() == .notInstalled)
        #expect(try await installer.remove() == .notInstalled)
        #expect(FileManager.default.isExecutableFile(atPath: fixture.executable.path))
    }

    @Test func detectsHomebrewAndDoesNotRemoveItsLink() async throws {
        let fixture = try InstallerFixture()
        let brewBin = fixture.home.appendingPathComponent("brew/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: brewBin, withIntermediateDirectories: true)
        let brewLink = brewBin.appendingPathComponent("pacemark")
        try FileManager.default.createSymbolicLink(at: brewLink, withDestinationURL: fixture.executable)
        let installer = fixture.installer(path: "\(brewBin.path):/usr/bin")
        #expect(await installer.status() == .installedByHomebrew)
        #expect(try await installer.install() == .installedByHomebrew)
        #expect(try await installer.remove() == .installedByHomebrew)
        #expect(FileManager.default.isExecutableFile(atPath: brewLink.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.bin.path))
    }

    @Test func installAndRemoveLeaveForeignRegularFilesAlone() async throws {
        let fixture = try InstallerFixture()
        try FileManager.default.createDirectory(at: fixture.bin, withIntermediateDirectories: true)
        let contents = Data("keep my command".utf8)
        try contents.write(to: fixture.link)
        let installer = fixture.installer(path: fixture.bin.path)
        #expect(await installer.status() == .conflict)
        #expect(try await installer.install() == .conflict)
        #expect(try await installer.remove() == .conflict)
        #expect(try Data(contentsOf: fixture.link) == contents)
    }

    @Test func aDanglingForeignLinkIsAConflictAndAnOwnedOneCanBeRemoved() async throws {
        let fixture = try InstallerFixture()
        try FileManager.default.createDirectory(at: fixture.bin, withIntermediateDirectories: true)
        let foreign = fixture.bin.appendingPathComponent("unknown")
        try FileManager.default.createSymbolicLink(at: fixture.link, withDestinationURL: foreign)
        let installer = fixture.installer(path: fixture.bin.path)
        #expect(try await installer.install() == .conflict)
        #expect(try await installer.remove() == .conflict)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.link.path) == foreign.path)
        try FileManager.default.removeItem(at: fixture.link)
        _ = try await installer.install()
        try FileManager.default.removeItem(at: fixture.executable)
        #expect(try await installer.remove() == .notInstalled)
    }

    @Test func reportsFailureWhenTheAppExecutableIsMissing() async throws {
        let fixture = try InstallerFixture()
        try FileManager.default.removeItem(at: fixture.executable)
        let installer = fixture.installer(path: fixture.bin.path)
        await #expect(throws: PacemarkCommandInstallError.installFailed) { try await installer.install() }
        #expect(await installer.status() == .notInstalled)
    }

    @Test(arguments: [false, true])
    func removeRestoresAForeignReplacementWithoutClobberingAnotherEntry(originalReplaced: Bool) async throws {
        let fixture = try InstallerFixture()
        let foreign = Data("foreign command".utf8)
        let newer = Data("newer command".utf8)
        let installer = PacemarkCommandInstaller(
            home: fixture.home, executableURL: fixture.executable, loginPath: { fixture.bin.path }
        ) { source, destination in
            if source == fixture.link {
                do {
                    try FileManager.default.removeItem(at: source)
                    try foreign.write(to: source)
                    let outcome = PacemarkCommandInstaller.renameEntry(from: source, to: destination)
                    if outcome == 0, originalReplaced { try newer.write(to: source) }
                    return outcome
                } catch {
                    return EIO
                }
            }
            return PacemarkCommandInstaller.renameEntry(from: source, to: destination)
        }
        _ = try await installer.install()
        if originalReplaced {
            await #expect(throws: PacemarkCommandInstallError.removeFailed) { try await installer.remove() }
            #expect(try Data(contentsOf: fixture.link) == newer)
            let staged = try FileManager.default.contentsOfDirectory(at: fixture.bin, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".pacemark-removal-") }
            #expect(staged.count == 1)
            #expect(try Data(contentsOf: #require(staged.first)) == foreign)
        } else {
            #expect(try await installer.remove() == .conflict)
            #expect(try Data(contentsOf: fixture.link) == foreign)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.bin.path) == ["pacemark"])
        }
    }
}

private struct InstallerFixture {
    let storage: AgentRegistrationFixture
    var home: URL { storage.home }
    let executable: URL
    let bin: URL
    var link: URL { bin.appendingPathComponent("pacemark") }

    init() throws {
        storage = try AgentRegistrationFixture()
        executable = storage.home.appendingPathComponent("Applications/Pacemark.app/Contents/MacOS/Pacemark")
        bin = storage.home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    func installer(path: String) -> PacemarkCommandInstaller {
        PacemarkCommandInstaller(home: home, executableURL: executable, loginPath: { path })
    }
}
