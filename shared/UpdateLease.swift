import Foundation
import Darwin

/// The lock is a stable inode OUTSIDE both packages.
/// The viewer creates it before launch, never renames it, and replaces the
/// generation file atomically under an exclusive lock. Missing state fails closed.
final class UpdateLease: @unchecked Sendable {
    enum Issue: String, Error, CustomStringConvertible {
        case busy = "An update is in progress. Retry after it finishes."
        case stale = "IVGobo was updated. Reconnect this client."
        case unfinished = "Resume or cancel unfinished batches before updating."
        case unavailable = "Cannot verify the local update state."
        var description: String { rawValue }
    }
    private let fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func work(_ engine: URL) throws -> UpdateLease? {
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        return try acquire(engine, exclusive:false)
        #else
        return nil
        #endif
    }

    #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
    #if IVGOBO_SPARKLE
    static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support",isDirectory:true)
    }
    static var directory: URL { support.appendingPathComponent("com.ivvideo.ivgobo/Updates",isDirectory:true) }
    #endif
    static func acquire(_ engine:URL, exclusive:Bool) throws -> UpdateLease {
        #if IVGOBO_SPARKLE
        let root=directory
        let path=root.path
        #else
        guard let path=ProcessInfo.processInfo.environment["IVGOBO_UPDATE_LAB_ROOT"],
              path.hasPrefix("/") else { throw Issue.unavailable }
        let root=URL(fileURLWithPath:path,isDirectory:true)
        #endif
        let fd=open(root.appendingPathComponent("gate").path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd >= 0 else { throw Issue.unavailable }
        let lease=UpdateLease(fd)
        var st=stat()
        guard fstat(fd,&st)==0, st.st_mode & S_IFMT == S_IFREG, st.st_uid==getuid(),
              st.st_nlink==1 else { throw Issue.unavailable }
        guard flock(fd,(exclusive ? LOCK_EX : LOCK_SH)|LOCK_NB)==0 else {
            if errno == EWOULDBLOCK { throw Issue.busy }
            throw Issue.unavailable
        }
        let build=engine.resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/BuildID.txt")
        guard let current=try? String(contentsOf:root.appendingPathComponent("generation"),encoding:.utf8),
              let installed=try? String(contentsOf:build,encoding:.utf8),
              let expected=UUID(uuidString:installed.trimmingCharacters(in:.whitespacesAndNewlines))
              else { throw Issue.unavailable }
        guard UUID(uuidString:current.trimmingCharacters(in:.whitespacesAndNewlines))==expected else {
            throw Issue.stale
        }
        if exclusive {
            let names = try FileManager.default.contentsOfDirectory(atPath:path)
            if names.contains(where:{ $0.hasPrefix("batch-") }) { throw Issue.unfinished }
        }
        return lease
    }
    #endif
}
