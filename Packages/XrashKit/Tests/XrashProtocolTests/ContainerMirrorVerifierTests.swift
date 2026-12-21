import Darwin
import Foundation
import XCTest
@testable import XrashProtocol

final class ContainerMirrorVerifierTests: XCTestCase {
    private var root: String!
    private var installRoot: String!
    private var containerAppsRoot: String!
    private var installedBundlePath: String!
    private var installedExecutablePath: String!
    private let validUUID = "12345678-9ABC-4DEF-8123-456789ABCDEF"

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("xrash-mirror-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        root = try XCTUnwrap(PathGuard.canonical(directory.path))

        installRoot = "\(root!)/bootstrap"
        containerAppsRoot = "\(root!)/containers/Bundle/Application"
        installedBundlePath = "\(installRoot!)/Applications/Xrash.app"
        installedExecutablePath = "\(installedBundlePath!)/Xrash"

        try FileManager.default.createDirectory(
            atPath: containerAppsRoot,
            withIntermediateDirectories: true
        )
        try createSampleBundle(at: installedBundlePath)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(atPath: root)
    }

    // MARK: Helpers

    private func makeVerifier(
        trustedOwner: uid_t = geteuid(),
        containerRoot: String? = nil
    ) -> ContainerMirrorVerifier {
        ContainerMirrorVerifier(
            trustedOwner: trustedOwner,
            containerAppsRoot: containerRoot ?? containerAppsRoot
        )
    }

    private func createSampleBundle(at bundlePath: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            atPath: "\(bundlePath)/Frameworks/Sample.framework/Versions/A",
            withIntermediateDirectories: true
        )
        try fm.createDirectory(
            atPath: "\(bundlePath)/Resources",
            withIntermediateDirectories: true
        )

        // Main executable (> 64 KiB to exercise chunked streaming SHA-256).
        var executableData = Data(repeating: 0xAA, count: 140 * 1024)
        executableData.replaceSubrange(0 ..< 4, with: [0xCF, 0xFA, 0xED, 0xFE])
        try writeFile(at: "\(bundlePath)/Xrash", data: executableData, mode: 0o755)

        // Info.plist and nested framework binary + empty file.
        try writeFile(
            at: "\(bundlePath)/Info.plist",
            data: Data("<plist><dict><key>CFBundleExecutable</key><string>Xrash</string></dict></plist>".utf8),
            mode: 0o644
        )
        let frameworkData = Data((0 ..< (96 * 1024)).map { UInt8($0 & 0xFF) })
        try writeFile(
            at: "\(bundlePath)/Frameworks/Sample.framework/Versions/A/Sample",
            data: frameworkData,
            mode: 0o755
        )
        try writeFile(at: "\(bundlePath)/Resources/empty.dat", data: Data(), mode: 0o644)

        // Valid internal relative symlinks (standard framework layout).
        try createSymlink(
            at: "\(bundlePath)/Frameworks/Sample.framework/Versions/Current",
            target: "A"
        )
        try createSymlink(
            at: "\(bundlePath)/Frameworks/Sample.framework/Sample",
            target: "Versions/Current/Sample"
        )

        try normalizePermissions(at: bundlePath)
    }

    private func mirrorInstalledBundle(to uuid: String? = nil) throws -> (bundlePath: String, executablePath: String) {
        let containerUUID = uuid ?? validUUID
        let uuidDir = "\(containerAppsRoot!)/\(containerUUID)"
        let bundlePath = "\(uuidDir)/Xrash.app"
        try FileManager.default.createDirectory(atPath: uuidDir, withIntermediateDirectories: true)
        try createSampleBundle(at: bundlePath)
        return (bundlePath, "\(bundlePath)/Xrash")
    }

    private func writeFile(at path: String, data: Data, mode: mode_t) throws {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        XCTAssertEqual(chmod(path, mode), 0, "chmod failed for \(path): \(errno)")
    }

    private func createSymlink(at path: String, target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
        _ = lchmod(path, 0o755)
    }

    private func normalizePermissions(at directoryPath: String) throws {
        XCTAssertEqual(chmod(directoryPath, 0o755), 0)
        let entries = try FileManager.default.contentsOfDirectory(atPath: directoryPath)
        for entry in entries {
            let fullPath = "\(directoryPath)/\(entry)"
            var st = stat()
            XCTAssertEqual(lstat(fullPath, &st), 0)
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                try normalizePermissions(at: fullPath)
            case S_IFREG:
                let cleaned = (st.st_mode & 0o777) & ~mode_t(S_IWGRP | S_IWOTH)
                XCTAssertEqual(chmod(fullPath, cleaned), 0)
            case S_IFLNK:
                _ = lchmod(fullPath, 0o755)
            default:
                break
            }
        }
    }

    // MARK: Fast Path

    func testFastPathInstalledExecutableSucceedsWithoutMirrorWalk() {
        let verifier = makeVerifier()
        XCTAssertTrue(
            verifier.verify(
                clientPath: installedExecutablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 0)
        XCTAssertEqual(verifier.cacheHitCount, 0)
    }

    func testFastPathRejectsNonExecutableOrWritableInstalledBinary() {
        let verifier = makeVerifier()

        XCTAssertEqual(chmod(installedExecutablePath, 0o644), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: installedExecutablePath,
                installedExecutablePath: installedExecutablePath
            )
        )

        XCTAssertEqual(chmod(installedExecutablePath, 0o775), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: installedExecutablePath,
                installedExecutablePath: installedExecutablePath
            )
        )

        XCTAssertEqual(chmod(installedExecutablePath, 0o757), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: installedExecutablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    // MARK: Valid Container Mirror & Cache

    func testValidContainerMirrorSucceedsAndUsesCacheOnSubsequentCalls() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        XCTAssertTrue(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 1)
        XCTAssertEqual(verifier.cacheHitCount, 0)

        // Second check with identical tree metadata reuses the cached result.
        XCTAssertTrue(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 1)
        XCTAssertEqual(verifier.cacheHitCount, 1)
    }

    func testCacheInvalidatesWhenContainerOrInstalledFileChanges() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        XCTAssertTrue(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 1)

        // Modify a file inside the container bundle preserving exact byte size.
        let plistPath = "\(mirror.bundlePath)/Info.plist"
        var bytes = try Data(contentsOf: URL(fileURLWithPath: plistPath))
        bytes[bytes.count - 1] ^= 0x01
        try writeFile(at: plistPath, data: bytes, mode: 0o644)

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 2)

        // Sync the installed copy to match again -> re-verifies and succeeds.
        try writeFile(at: "\(installedBundlePath!)/Info.plist", data: bytes, mode: 0o644)
        XCTAssertTrue(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertEqual(verifier.fullVerificationCount, 3)
    }

    func testConcurrentVerificationIsThreadSafe() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()
        let group = DispatchGroup()
        let lock = NSLock()
        var results = [Bool]()

        for _ in 0 ..< 16 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = verifier.verify(
                    clientPath: mirror.executablePath,
                    installedExecutablePath: self.installedExecutablePath
                )
                lock.lock()
                results.append(ok)
                lock.unlock()
                group.leave()
            }
        }

        group.wait()
        XCTAssertEqual(results.count, 16)
        XCTAssertTrue(results.allSatisfy { $0 })
    }

    // MARK: Tampering Detection

    func testModifiedMainExecutableIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        // Same-size 1-byte flip past the first 64 KiB chunk.
        var tampered = try Data(contentsOf: URL(fileURLWithPath: mirror.executablePath))
        tampered[100 * 1024] ^= 0xFF
        try writeFile(at: mirror.executablePath, data: tampered, mode: 0o755)

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    func testModifiedFrameworkFileIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        let frameworkBinary = "\(mirror.bundlePath)/Frameworks/Sample.framework/Versions/A/Sample"
        var tampered = try Data(contentsOf: URL(fileURLWithPath: frameworkBinary))
        tampered[tampered.count - 17] ^= 0x55
        try writeFile(at: frameworkBinary, data: tampered, mode: 0o755)

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    func testExtraUnexpectedFileInContainerBundleIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        try writeFile(
            at: "\(mirror.bundlePath)/Frameworks/Injected.dylib",
            data: Data("evil".utf8),
            mode: 0o755
        )

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    func testExtraHiddenFileInContainerBundleIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        try writeFile(
            at: "\(mirror.bundlePath)/.hidden-tweak.dylib",
            data: Data("evil".utf8),
            mode: 0o644
        )

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    func testMissingFileInContainerBundleIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        try FileManager.default.removeItem(atPath: "\(mirror.bundlePath)/Resources/empty.dat")

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    // MARK: Owner & Permission Checks

    func testWrongOwnerIsRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let wrongOwner = geteuid() == 0 ? uid_t(501) : uid_t(0)
        let verifier = makeVerifier(trustedOwner: wrongOwner)

        XCTAssertFalse(
            verifier.verify(
                clientPath: installedExecutablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    func testGroupOrWorldWritableModeIsRejected() throws {
        let verifier = makeVerifier()

        // Group-writable container root .app directory.
        let mirror1 = try mirrorInstalledBundle(to: "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(chmod(mirror1.bundlePath, 0o775), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror1.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )

        // World-writable nested regular file in container.
        let mirror2 = try mirrorInstalledBundle(to: "22222222-2222-4222-8222-222222222222")
        XCTAssertEqual(chmod("\(mirror2.bundlePath)/Info.plist", 0o646), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror2.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )

        // Group-writable nested file in the installed bundle itself.
        let mirror3 = try mirrorInstalledBundle(to: "33333333-3333-4333-8333-333333333333")
        XCTAssertEqual(chmod("\(installedBundlePath!)/Resources/empty.dat", 0o664), 0)
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror3.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    // MARK: UUID & Path Traversal Validation

    func testInvalidUUIDAndPathTraversalAreRejected() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        // Direct traversal pointing to a valid container executable.
        let traversalCandidates = [
            "\(containerAppsRoot!)/not-a-uuid/Xrash.app/Xrash",
            "\(containerAppsRoot!)/12345678-9ABC-4DEF-8123-456789ABCDE/Xrash.app/Xrash", // 35 chars
            "\(containerAppsRoot!)/12345678-9ABC-4DEF-8123-456789ABCDEF0/Xrash.app/Xrash", // 37 chars
            "\(containerAppsRoot!)/12345678-9ABC-4DEF-8123-456789ABCDEG/Xrash.app/Xrash", // non-hex G
            "\(containerAppsRoot!)/123456789-ABC-4DEF-8123-456789ABCDEF/Xrash.app/Xrash", // bad hyphen
            "\(containerAppsRoot!)/\(validUUID)/../\(validUUID)/Xrash.app/Xrash",
            "\(containerAppsRoot!)/./\(validUUID)/Xrash.app/Xrash",
            "\(containerAppsRoot!)//\(validUUID)/Xrash.app/Xrash",
            "\(containerAppsRoot!)/\(validUUID)/Sub/Xrash.app/Xrash",
            "\(containerAppsRoot!)/\(validUUID)/Other.app/Xrash",
            "\(containerAppsRoot!)/\(validUUID)/Xrash.app/Other",
            "\(mirror.executablePath)\0",
            "\(mirror.executablePath)/",
            "\(containerAppsRoot!)Evil/\(validUUID)/Xrash.app/Xrash",
        ]

        for candidate in traversalCandidates {
            XCTAssertFalse(
                verifier.verify(
                    clientPath: candidate,
                    installedExecutablePath: installedExecutablePath
                ),
                "expected rejection for \(candidate)"
            )
        }

        // Also create an actual directory with an invalid UUID name containing a full mirror.
        let badUUIDDir = "\(containerAppsRoot!)/not-a-valid-uuid-directory"
        try FileManager.default.createDirectory(atPath: badUUIDDir, withIntermediateDirectories: true)
        try createSampleBundle(at: "\(badUUIDDir)/Xrash.app")
        XCTAssertFalse(
            verifier.verify(
                clientPath: "\(badUUIDDir)/Xrash.app/Xrash",
                installedExecutablePath: installedExecutablePath
            )
        )

        // Symlink at the UUID directory pointing at a real container UUID.
        let symlinkUUID = "44444444-4444-4444-8444-444444444444"
        try FileManager.default.createSymbolicLink(
            atPath: "\(containerAppsRoot!)/\(symlinkUUID)",
            withDestinationPath: "\(containerAppsRoot!)/\(validUUID)"
        )
        XCTAssertFalse(
            verifier.verify(
                clientPath: "\(containerAppsRoot!)/\(symlinkUUID)/Xrash.app/Xrash",
                installedExecutablePath: installedExecutablePath
            )
        )

        // Symlink at Xrash.app pointing at the installed bundle.
        let symlinkAppUUID = "55555555-5555-4555-8555-555555555555"
        try FileManager.default.createDirectory(
            atPath: "\(containerAppsRoot!)/\(symlinkAppUUID)",
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: "\(containerAppsRoot!)/\(symlinkAppUUID)/Xrash.app",
            withDestinationPath: installedBundlePath
        )
        XCTAssertFalse(
            verifier.verify(
                clientPath: "\(containerAppsRoot!)/\(symlinkAppUUID)/Xrash.app/Xrash",
                installedExecutablePath: installedExecutablePath
            )
        )
    }

    // MARK: Symlink & Special File Safety

    func testUnsafeSymlinksAndMismatchedSymlinksAreRejected() throws {
        let verifier = makeVerifier()

        // 1. Mismatched symlink target between installed and container.
        let mirror1 = try mirrorInstalledBundle(to: "66666666-6666-4666-8666-666666666666")
        let linkPath = "\(mirror1.bundlePath)/Frameworks/Sample.framework/Versions/Current"
        try FileManager.default.removeItem(atPath: linkPath)
        try createSymlink(at: linkPath, target: "./A")
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror1.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )

        // 2. Absolute symlink target rejected even if identical on both sides.
        try createSymlink(at: "\(installedBundlePath!)/Resources/abs", target: "/etc/hosts")
        let mirror2 = try mirrorInstalledBundle(to: "77777777-7777-4777-8777-777777777777")
        try createSymlink(at: "\(mirror2.bundlePath)/Resources/abs", target: "/etc/hosts")
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror2.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        try FileManager.default.removeItem(atPath: "\(installedBundlePath!)/Resources/abs")

        // 3. Relative symlink escaping the bundle via `..` rejected even if identical on both sides.
        try createSymlink(at: "\(installedBundlePath!)/Resources/escape", target: "../../outside")
        let mirror3 = try mirrorInstalledBundle(to: "88888888-8888-4888-8888-888888888888")
        try createSymlink(at: "\(mirror3.bundlePath)/Resources/escape", target: "../../outside")
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror3.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        try FileManager.default.removeItem(atPath: "\(installedBundlePath!)/Resources/escape")

        // 4. Chained symlink escaping via another symlink (`a -> ..`, `chain -> a/..`).
        try createSymlink(at: "\(installedBundlePath!)/Resources/a", target: "..")
        try createSymlink(at: "\(installedBundlePath!)/Resources/chain", target: "a/..")
        let mirror4 = try mirrorInstalledBundle(to: "99999999-9999-4999-8999-999999999999")
        try createSymlink(at: "\(mirror4.bundlePath)/Resources/a", target: "..")
        try createSymlink(at: "\(mirror4.bundlePath)/Resources/chain", target: "a/..")
        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror4.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
        try FileManager.default.removeItem(atPath: "\(installedBundlePath!)/Resources/a")
        try FileManager.default.removeItem(atPath: "\(installedBundlePath!)/Resources/chain")
    }

    func testSpecialFileTypeFIFORejectedWithoutBlocking() throws {
        let mirror = try mirrorInstalledBundle()
        let verifier = makeVerifier()

        let installedFIFO = "\(installedBundlePath!)/Resources/pipe"
        let containerFIFO = "\(mirror.bundlePath)/Resources/pipe"
        XCTAssertEqual(mkfifo(installedFIFO, 0o644), 0)
        XCTAssertEqual(mkfifo(containerFIFO, 0o644), 0)

        XCTAssertFalse(
            verifier.verify(
                clientPath: mirror.executablePath,
                installedExecutablePath: installedExecutablePath
            )
        )
    }
}
