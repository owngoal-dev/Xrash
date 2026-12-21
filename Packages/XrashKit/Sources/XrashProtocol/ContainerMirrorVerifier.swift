import CommonCrypto
import Darwin
import Foundation

/// Verifies that an on-device peer executable is either the trusted installed
/// app binary itself (fast path) or an exact, trusted-owner whole-bundle mirror
/// hosted under `<containerAppsRoot>/<UUID>/Xrash.app/Xrash`.
///
/// On standard rootless and roothide jailbreaks the app runs in place from
/// `<installRoot>/Applications/Xrash.app/Xrash`, so every connection takes the
/// fast path and never walks or hashes the bundle. On container-hosted
/// environments where the system installer copies the bundle verbatim into a
/// UUID container directory, the fallback verifies that both bundles are owned
/// by `trustedOwner`, non-writable by group/other, free of unsafe symlinks or
/// special files, and byte-for-byte identical across every file.
public final class ContainerMirrorVerifier: @unchecked Sendable {
    public static let defaultContainerAppsRoot = XrashService.containerApplicationsRoot

    private static let maximumDepth = 32
    private static let maximumEntryCount = 50000
    private static let maximumSymlinkHops = 32
    private static let maximumCacheEntries = 16
    private static let hashChunkByteCount = 64 * 1024

    public let trustedOwner: uid_t
    public let containerAppsRoot: String

    private struct CacheKey: Hashable {
        let installedBundlePath: String
        let containerBundlePath: String
    }

    private enum EntryKind: Equatable {
        case directory
        case regularFile
        case symlink(target: String)
    }

    private struct EntryMetadata: Equatable {
        let relativePath: String
        let kind: EntryKind
        let dev: dev_t
        let ino: ino_t
        let mode: mode_t
        let uid: uid_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
    }

    private struct TreeSnapshot: Equatable {
        let entries: [EntryMetadata]
    }

    private struct CacheEntry {
        let installed: TreeSnapshot
        let container: TreeSnapshot
    }

    private let lock = NSLock()
    private var cache = [CacheKey: CacheEntry]()
    private var cacheOrder = [CacheKey]()

    /// Counters exposed to host unit tests for verifying cache hits and
    /// invalidation without relying on wall-clock timing.
    internal var cacheHitCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cacheHitCount
    }

    internal var fullVerificationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _fullVerificationCount
    }

    private var _cacheHitCount = 0
    private var _fullVerificationCount = 0

    public init(
        trustedOwner: uid_t = 0,
        containerAppsRoot: String = ContainerMirrorVerifier.defaultContainerAppsRoot
    ) {
        self.trustedOwner = trustedOwner
        self.containerAppsRoot = containerAppsRoot
    }

    /// Fast path first, then exact whole-bundle container mirror fallback.
    public func verify(clientPath: String, installedExecutablePath: String) -> Bool {
        guard Self.isStrictCanonicalPath(clientPath),
              let canonicalInstalled = PathGuard.canonical(installedExecutablePath),
              isTrustedExecutable(canonicalInstalled)
        else {
            return false
        }

        // Fast path: unchanged for standard rootless and roothide installs.
        if clientPath == canonicalInstalled {
            return true
        }

        return verifyContainerMirror(
            clientPath: clientPath,
            canonicalInstalledExecutablePath: canonicalInstalled
        )
    }

    /// Whether `path` is a regular file owned by `trustedOwner`, executable by
    /// its owner, and not writable by group or others.
    public func isTrustedExecutable(_ path: String) -> Bool {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else { return false }
        return Self.isTrustedExecutableStat(metadata, trustedOwner: trustedOwner)
    }

    /// Validates an RFC 4122 36-character UUID path component (`8-4-4-4-12`
    /// ASCII hex digits, no path separators).
    public static func isValidUUIDComponent(_ value: Substring) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                let isDigit = byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
                let isLowerHex = byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f")
                let isUpperHex = byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F")
                guard isDigit || isLowerHex || isUpperHex else { return false }
            }
        }
        return true
    }

    // MARK: Container mirror fallback

    private func verifyContainerMirror(
        clientPath: String,
        canonicalInstalledExecutablePath: String
    ) -> Bool {
        guard let canonicalContainerRoot = PathGuard.canonical(containerAppsRoot),
              canonicalContainerRoot != "/"
        else {
            return false
        }

        let installedExecutableName = (canonicalInstalledExecutablePath as NSString).lastPathComponent
        let installedBundlePath = (canonicalInstalledExecutablePath as NSString).deletingLastPathComponent
        let installedBundleName = (installedBundlePath as NSString).lastPathComponent
        guard installedBundleName == XrashService.appBundleName,
              installedExecutableName == XrashService.appExecutableName
        else {
            return false
        }

        let prefix = canonicalContainerRoot + "/"
        guard clientPath.hasPrefix(prefix) else { return false }
        let tail = clientPath.dropFirst(prefix.count)
        let components = tail.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 3,
              Self.isValidUUIDComponent(components[0]),
              components[1] == XrashService.appBundleName,
              components[2] == XrashService.appExecutableName
        else {
            return false
        }

        let uuidDirectoryPath = canonicalContainerRoot + "/" + components[0]
        var uuidDirectoryStat = stat()
        guard lstat(uuidDirectoryPath, &uuidDirectoryStat) == 0,
              uuidDirectoryStat.st_mode & S_IFMT == S_IFDIR
        else {
            return false
        }

        // Reject if any component under the container is a symlink or does not
        // resolve back to the exact candidate path.
        guard PathGuard.canonical(clientPath) == clientPath,
              isTrustedExecutable(clientPath)
        else {
            return false
        }

        let containerBundlePath = uuidDirectoryPath + "/" + XrashService.appBundleName
        guard let installedSnapshot = snapshotBundle(at: installedBundlePath),
              let containerSnapshot = snapshotBundle(at: containerBundlePath)
        else {
            return false
        }

        guard Self.snapshotsMatchStructurally(installedSnapshot, containerSnapshot),
              Self.validateSymlinks(in: installedSnapshot)
        else {
            invalidateCache(installedBundlePath: installedBundlePath, containerBundlePath: containerBundlePath)
            return false
        }

        let key = CacheKey(
            installedBundlePath: installedBundlePath,
            containerBundlePath: containerBundlePath
        )
        if isCached(key: key, installed: installedSnapshot, container: containerSnapshot) {
            return true
        }

        invalidateCache(installedBundlePath: installedBundlePath, containerBundlePath: containerBundlePath)

        guard verifyRegularFileDigests(
            installedBundlePath: installedBundlePath,
            installed: installedSnapshot,
            containerBundlePath: containerBundlePath,
            container: containerSnapshot
        ) else {
            return false
        }

        storeCache(key: key, installed: installedSnapshot, container: containerSnapshot)
        return true
    }

    // MARK: Bundle walking

    private func snapshotBundle(at bundlePath: String) -> TreeSnapshot? {
        let rootFD = open(bundlePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return nil }
        var entries = [EntryMetadata]()
        guard walkDirectory(fd: rootFD, relativePrefix: "", depth: 0, into: &entries) else {
            return nil
        }
        entries.sort { $0.relativePath < $1.relativePath }
        return TreeSnapshot(entries: entries)
    }

    private func walkDirectory(
        fd: Int32,
        relativePrefix: String,
        depth: Int,
        into entries: inout [EntryMetadata]
    ) -> Bool {
        guard depth <= Self.maximumDepth else {
            close(fd)
            return false
        }
        guard let directory = fdopendir(fd) else {
            close(fd)
            return false
        }
        defer { closedir(directory) }

        let dirFD = dirfd(directory)
        var dirStat = stat()
        guard fstat(dirFD, &dirStat) == 0,
              isTrustedEntry(dirStat),
              dirStat.st_mode & S_IFMT == S_IFDIR,
              entries.count < Self.maximumEntryCount
        else {
            return false
        }

        entries.append(Self.makeMetadata(relativePath: relativePrefix, kind: .directory, stat: dirStat))

        var childNames = [String]()
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { return false }
                break
            }
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            childNames.append(name)
        }
        childNames.sort()

        for name in childNames {
            guard entries.count < Self.maximumEntryCount else { return false }
            let relativePath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            var childStat = stat()
            guard fstatat(dirFD, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0,
                  isTrustedEntry(childStat)
            else {
                return false
            }

            switch childStat.st_mode & S_IFMT {
            case S_IFDIR:
                let subFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard subFD >= 0 else { return false }
                guard walkDirectory(fd: subFD, relativePrefix: relativePath, depth: depth + 1, into: &entries) else {
                    return false
                }
            case S_IFREG:
                guard childStat.st_size >= 0 else { return false }
                entries.append(Self.makeMetadata(relativePath: relativePath, kind: .regularFile, stat: childStat))
            case S_IFLNK:
                guard let target = Self.readLink(dirFD: dirFD, name: name) else { return false }
                entries.append(Self.makeMetadata(
                    relativePath: relativePath,
                    kind: .symlink(target: target),
                    stat: childStat
                ))
            default:
                // Reject FIFOs, sockets, device nodes, and any other special file types.
                return false
            }
        }
        return true
    }

    // MARK: Structural & digest verification

    private static func snapshotsMatchStructurally(
        _ installed: TreeSnapshot,
        _ container: TreeSnapshot
    ) -> Bool {
        guard installed.entries.count == container.entries.count else { return false }
        var sawMainExecutable = false
        for (lhs, rhs) in zip(installed.entries, container.entries) {
            guard lhs.relativePath == rhs.relativePath,
                  lhs.kind == rhs.kind
            else {
                return false
            }
            if lhs.kind == .regularFile {
                guard lhs.size == rhs.size else { return false }
                if lhs.relativePath == XrashService.appExecutableName {
                    guard lhs.mode & S_IXUSR != 0, rhs.mode & S_IXUSR != 0 else { return false }
                    sawMainExecutable = true
                }
            }
        }
        return sawMainExecutable
    }

    private func verifyRegularFileDigests(
        installedBundlePath: String,
        installed: TreeSnapshot,
        containerBundlePath: String,
        container: TreeSnapshot
    ) -> Bool {
        lock.lock()
        _fullVerificationCount += 1
        lock.unlock()

        var buffer = [UInt8](repeating: 0, count: Self.hashChunkByteCount)
        for (lhs, rhs) in zip(installed.entries, container.entries) where lhs.kind == .regularFile {
            guard let installedDigest = sha256OfRegularFile(
                bundlePath: installedBundlePath,
                expected: lhs,
                buffer: &buffer
            ),
                let containerDigest = sha256OfRegularFile(
                    bundlePath: containerBundlePath,
                    expected: rhs,
                    buffer: &buffer
                ),
                installedDigest == containerDigest
            else {
                return false
            }
        }
        return true
    }

    private func sha256OfRegularFile(
        bundlePath: String,
        expected: EntryMetadata,
        buffer: inout [UInt8]
    ) -> [UInt8]? {
        let fd = Self.openRelativeRegularFile(bundlePath: bundlePath, relativePath: expected.relativePath)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var opened = stat()
        guard fstat(fd, &opened) == 0,
              isTrustedEntry(opened),
              opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == expected.dev,
              opened.st_ino == expected.ino,
              opened.st_size == expected.size
        else {
            return nil
        }

        var context = CC_SHA256_CTX()
        guard CC_SHA256_Init(&context) == 1 else { return nil }

        var totalRead: Int64 = 0
        let expectedSize = Int64(expected.size)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress!, rawBuffer.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 {
                break
            }
            totalRead += Int64(count)
            guard totalRead <= expectedSize else { return nil }
            let updated = buffer.withUnsafeBytes { rawBuffer in
                CC_SHA256_Update(&context, rawBuffer.baseAddress!, CC_LONG(count))
            }
            guard updated == 1 else { return nil }
        }
        guard totalRead == expectedSize else { return nil }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        guard CC_SHA256_Final(&digest, &context) == 1 else { return nil }
        return digest
    }

    private static func openRelativeRegularFile(bundlePath: String, relativePath: String) -> Int32 {
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return -1 }
        var dirFD = open(bundlePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return -1 }
        for directory in components.dropLast() {
            let nextFD = openat(dirFD, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(dirFD)
            guard nextFD >= 0 else { return -1 }
            dirFD = nextFD
        }
        let fileFD = openat(dirFD, components.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        close(dirFD)
        return fileFD
    }

    // MARK: Symlink safety

    private static func validateSymlinks(in snapshot: TreeSnapshot) -> Bool {
        var symlinkTargets = [String: String]()
        for entry in snapshot.entries {
            if case let .symlink(target) = entry.kind {
                symlinkTargets[entry.relativePath] = target
            }
        }
        guard !symlinkTargets.isEmpty else { return true }
        for (relativePath, target) in symlinkTargets {
            guard isSafeBundleSymlink(
                relativePath: relativePath,
                target: target,
                symlinkTargets: symlinkTargets
            ) else {
                return false
            }
        }
        return true
    }

    private static func isSafeBundleSymlink(
        relativePath: String,
        target: String,
        symlinkTargets: [String: String]
    ) -> Bool {
        let parentComponents = relativePath.split(separator: "/").dropLast().map(String.init)
        var resolved = parentComponents
        var remainingHops = maximumSymlinkHops
        return resolveRelativeTarget(
            target,
            from: &resolved,
            symlinkTargets: symlinkTargets,
            remainingHops: &remainingHops
        )
    }

    private static func resolveRelativeTarget(
        _ target: String,
        from current: inout [String],
        symlinkTargets: [String: String],
        remainingHops: inout Int
    ) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.utf8.contains(0) else {
            return false
        }
        for component in target.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                guard !current.isEmpty else { return false }
                current.removeLast()
                continue
            }
            current.append(String(component))
            let candidate = current.joined(separator: "/")
            if let nextTarget = symlinkTargets[candidate] {
                guard remainingHops > 0 else { return false }
                remainingHops -= 1
                current.removeLast()
                guard resolveRelativeTarget(
                    nextTarget,
                    from: &current,
                    symlinkTargets: symlinkTargets,
                    remainingHops: &remainingHops
                ) else {
                    return false
                }
            }
        }
        return true
    }

    // MARK: Cache

    private func isCached(
        key: CacheKey,
        installed: TreeSnapshot,
        container: TreeSnapshot
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = cache[key],
              cached.installed == installed,
              cached.container == container
        else {
            return false
        }
        _cacheHitCount += 1
        return true
    }

    private func storeCache(
        key: CacheKey,
        installed: TreeSnapshot,
        container: TreeSnapshot
    ) {
        lock.lock()
        defer { lock.unlock() }
        if cache[key] == nil {
            if cacheOrder.count >= Self.maximumCacheEntries {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
            cacheOrder.append(key)
        }
        cache[key] = CacheEntry(installed: installed, container: container)
    }

    private func invalidateCache(installedBundlePath: String, containerBundlePath: String) {
        let key = CacheKey(
            installedBundlePath: installedBundlePath,
            containerBundlePath: containerBundlePath
        )
        lock.lock()
        defer { lock.unlock() }
        if cache.removeValue(forKey: key) != nil {
            cacheOrder.removeAll { $0 == key }
        }
    }

    // MARK: Helpers

    private func isTrustedEntry(_ metadata: stat) -> Bool {
        metadata.st_uid == trustedOwner && metadata.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    private static func isTrustedExecutableStat(_ metadata: stat, trustedOwner: uid_t) -> Bool {
        metadata.st_uid == trustedOwner
            && metadata.st_mode & S_IFMT == S_IFREG
            && metadata.st_mode & S_IXUSR != 0
            && metadata.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    private static func isStrictCanonicalPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              !path.hasSuffix("/"),
              !path.utf8.contains(0)
        else {
            return false
        }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    private static func readLink(dirFD: Int32, name: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(dirFD, name, &buffer, buffer.count - 1)
        guard length > 0, length < buffer.count - 1 else { return nil }
        buffer[length] = 0
        if buffer[..<length].contains(0) { return nil }
        return String(cString: buffer)
    }

    private static func makeMetadata(
        relativePath: String,
        kind: EntryKind,
        stat metadata: stat
    ) -> EntryMetadata {
        EntryMetadata(
            relativePath: relativePath,
            kind: kind,
            dev: metadata.st_dev,
            ino: metadata.st_ino,
            mode: metadata.st_mode,
            uid: metadata.st_uid,
            size: metadata.st_size,
            mtimeSec: metadata.st_mtimespec.tv_sec,
            mtimeNsec: metadata.st_mtimespec.tv_nsec,
            ctimeSec: metadata.st_ctimespec.tv_sec,
            ctimeNsec: metadata.st_ctimespec.tv_nsec
        )
    }
}
