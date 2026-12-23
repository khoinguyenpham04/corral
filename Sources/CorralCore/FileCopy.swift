import Darwin
import Foundation

/// What's at a path, never following a symlink.
enum Found: Equatable {
    case file(FileStamp)
    case link(FileStamp)
    case folder
    /// A socket, a fifo or a device: nothing a copy could keep.
    case other
    case missing
    /// The file system won't say.
    case unreadable

    static func at(_ path: String) -> Found {
        var status = stat()
        guard lstat(path, &status) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
        switch status.st_mode & S_IFMT {
        case S_IFREG: return .file(FileStamp(status))
        case S_IFLNK: return .link(FileStamp(status))
        case S_IFDIR: return .folder
        default: return .other
        }
    }

    /// The stamp of something a copy can keep: a file, or a symlink as a link.
    var stamp: FileStamp? {
        switch self {
        case let .file(stamp), let .link(stamp): stamp
        default: nil
        }
    }

    /// Whether the file found at a path is spelled that way on disk. Most Macs' disks find
    /// "readme.md" at "README.md" too.
    static func isSpelled(_ path: String, in root: String) -> Bool {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_FULLPATH)
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) * 3)
        guard getattrlist(root + "/" + path, &list, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return true }
        let full = buffer.withUnsafeBytes { bytes in
            let start = 4 + Int(bytes.loadUnaligned(fromByteOffset: 4, as: Int32.self))
            let length = Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard start + length <= bytes.count, length > 0 else { return "/" + path }
            return String(decoding: bytes[start..<start + length - 1], as: UTF8.self)
        }
        return full.hasSuffix("/" + path)
    }
}

/// Enough about a file to tell whether it has changed since.
struct FileStamp: Equatable {
    var bytes: UInt64
    var seconds: Int
    var nanoseconds: Int
    var inode: UInt64

    init(_ status: stat) {
        bytes = UInt64(max(0, status.st_size))
        seconds = status.st_mtimespec.tv_sec
        nanoseconds = status.st_mtimespec.tv_nsec
        inode = status.st_ino
    }

    func matches(_ file: SavePlan.File) -> Bool {
        bytes == file.bytes && seconds == file.seconds && nanoseconds == file.nanoseconds
    }
}

/// Copies single files, and makes the folders they need.
enum FileCopy {
    /// Copies a file, or a symlink as a link, with its mode, dates and extended attributes, to a
    /// path nothing is at. On one APFS disk it's a clone, which takes no space until either
    /// changes. False when it couldn't, with nothing left behind.
    static func copy(_ source: String, to destination: String, cloning: Bool = true) -> Bool {
        if !cloning || clonefile(source, destination, UInt32(CLONE_NOFOLLOW)) != 0 {
            if cloning, errno == ENOENT || errno == EEXIST { return false }
            let flags = copyfile_flags_t(COPYFILE_ALL) | copyfile_flags_t(COPYFILE_NOFOLLOW) | copyfile_flags_t(COPYFILE_EXCL)
            guard copyfile(source, destination, nil, flags) == 0 else {
                if errno != EEXIST { unlink(destination) }
                return false
            }
            let file = open(destination, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if file >= 0 {
                fsync(file)
                close(file)
            }
        }
        // A file locked in Finder would make a copy nobody can move or delete.
        var status = stat()
        if lstat(destination, &status) == 0, status.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 {
            lchflags(destination, status.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND))
        }
        return true
    }

    /// "a" and "a/b" for "a/b/c.txt". By bytes, since Swift takes a slash for part of the letter
    /// after it when a name starts with an accent.
    static func folders(above path: String) -> [String] {
        path.utf8.indices.filter { path.utf8[$0] == UInt8(ascii: "/") }.map { String(path[..<$0]) }
    }

    /// Makes the folders a file needs under `root`, each with the mode it has under `original`.
    /// Only ever inside real folders: false when a symlink or a file is in the way.
    static func makeFolders(for path: String, under root: String, like original: String) -> Bool {
        for folder in folders(above: path).map({ "/" + $0 }) {
            switch Found.at(root + folder) {
            case .folder: continue
            case .missing: break
            default: return false
            }
            var status = stat()
            let mode = lstat(original + folder, &status) == 0 ? status.st_mode & 0o777 | 0o700 : 0o755
            guard mkdir(root + folder, mode) == 0, chmod(root + folder, mode) == 0 else { return false }
        }
        return true
    }

    /// Makes a folder and every one above it that's missing. Returns the ones it made, outermost
    /// first, or nil, with none of them left, when it couldn't.
    static func makeFolders(to path: String) -> [String]? {
        var missing: [String] = []
        var folder = path
        while access(folder, F_OK) != 0, errno == ENOENT, folder != "/" {
            missing.append(folder)
            folder = Paths.parent(folder)
        }
        var made: [String] = []
        for folder in missing.reversed() {
            guard mkdir(folder, 0o755) == 0 else {
                removeEmpty(made)
                return nil
            }
            made.append(folder)
        }
        return WorktreeCatalog.isDirectory(path) ? made : nil
    }

    /// Takes away folders `makeFolders(to:)` made, those still empty.
    static func removeEmpty(_ folders: [String]) {
        for folder in folders.reversed() { rmdir(folder) }
    }

    /// Replaces what a small file says in one go, or leaves it as it was: a full disk never
    /// leaves half of it, or an empty one where there was none.
    static func replace(_ path: String, with text: String) -> Bool {
        var status = stat()
        let mode = lstat(path, &status) == 0 ? status.st_mode & 0o777 : 0o644
        if FileManager.default.contents(atPath: path) == Data(text.utf8) { return true }
        let incoming = path + ".corral"
        unlink(incoming)
        guard write(Data(text.utf8), to: incoming, mode: mode) else { return false }
        guard rename(incoming, path) == 0 else {
            unlink(incoming)
            return false
        }
        return true
    }

    /// Writes a new file and makes sure it's on the disk before returning. With `flushed`, the
    /// disk's own cache too, so what was written before it can't be missing after a power cut.
    static func write(_ data: Data, to path: String, mode: mode_t = 0o600, flushed: Bool = false) -> Bool {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard file >= 0 else { return false }
        defer { close(file) }
        let written = data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        // Not every disk can flush its cache; the ordinary way is the best those can do.
        guard written, (flushed && fcntl(file, F_FULLFSYNC) == 0) || fsync(file) == 0 else {
            unlink(path)
            return false
        }
        return true
    }
}
