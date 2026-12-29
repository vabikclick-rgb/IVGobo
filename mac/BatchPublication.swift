import Foundation
import Darwin

/// A prepared row is durable before any output becomes visible. A rename
/// preserves the recorded inode, size and modification time. Recovery only
/// accepts the exact files in the original step, in one of the two locations.
enum BatchPublication {
    static func name(_ id: String) throws -> String {
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure("Invalid publication ID") }
        return ".ivgobo-publish-" + id
    }

    private static func existing(_ fd: Int32, _ file: String) throws -> String? {
        if fd < 0 { return nil }
        var value = stat()
        if fstatat(fd, file, &value, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Failure("Cannot inspect output: \(file)")
        }
        return try BatchFiles.stamp(value, file).key
    }

    static func finish(_ row: JSON, step: BatchStep, in directory: URL) throws {
        guard let output = step.output, let token = row["publication_id"] as? String,
              row["output"] as? String == output, row["state"] as? String == "publishing",
              (row["additional"] as? [String] ?? []) == step.additional,
              let main = row["stamp"] as? String else { throw Failure("Invalid prepared output") }
        let folder = try name(token)
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw Failure("Project folder unavailable") }
        defer { close(root) }
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Project busy. Resume this run later.") }
        let staged = openat(root, folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard staged >= 0 || errno == ENOENT else { throw Failure("Unsafe publication folder") }
        defer { if staged >= 0 { close(staged) } }
        var stamps = row["additional_stamps"] as? [String:String] ?? [:]
        stamps[output] = main
        var remaining = [String]()
        for file in step.additional + [output] {
            guard let stamp = stamps[file] else { throw Failure("Missing output stamp") }
            let ready = try existing(staged, file)
            let visible = try existing(root, file)
            if visible == stamp && ready == nil { continue }
            guard visible == nil && ready == stamp else {
                throw Failure("Output changed or name in use: \(file). No replacement was made.")
            }
            remaining.append(file)
        }
        var moved = [String]()
        do {
            for file in remaining {
                guard try existing(staged, file) == stamps[file],
                      renameatx_np(staged, file, root, file, UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure("Cannot publish \(file). \(String(cString: strerror(errno)))")
                }
                moved.append(file)
            }
            try step.verify(row, directory: directory)
        } catch {
            // Never overwrite a file created by another process during a rollback.
            for file in moved.reversed() {
                guard let actual = try? existing(root, file), actual == stamps[file] else { continue }
                _ = renameatx_np(root, file, staged, file, UInt32(RENAME_EXCL))
            }
            throw error
        }
        if staged >= 0 { _ = unlinkat(root, folder, AT_REMOVEDIR) }
    }

    /// Only used with a new in-memory row whose first checkpoint failed.
    /// Restored journals never authorize removal of data.
    static func discardUncommitted(_ row: JSON, step: BatchStep, in directory: URL) {
        guard let token = row["publication_id"] as? String, let folder = try? name(token),
              let output = step.output, let main = row["stamp"] as? String else { return }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { return }
        defer { close(root) }
        let fd = openat(root, folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var stamps = row["additional_stamps"] as? [String:String] ?? [:]
        stamps[output] = main
        for file in step.additional + [output] {
            guard let actual = try? existing(fd, file), actual == stamps[file] else { continue }
            _ = unlinkat(fd, file, 0)
        }
        _ = unlinkat(root, folder, AT_REMOVEDIR)
    }
}
