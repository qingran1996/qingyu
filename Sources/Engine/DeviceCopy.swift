import Darwin
import Foundation

/// Counts files, not exclusive bytes. Shared APFS blocks cannot be measured by summing file sizes.
public struct DeviceCopyResult: Sendable {
    public fileprivate(set) var cloned = 0
    public fileprivate(set) var copied = 0
}

struct DeviceCopier {
    typealias Clone = (URL, URL) throws -> Void
    let clone: Clone
    private(set) var result = DeviceCopyResult()

    // Recheck the same files and directories before publishing, including a
    // source that was started and stopped during a slow cross-volume copy.
    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: time_t
        let nanos: Int

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw Issue("无法核对源文件：\(url.lastPathComponent)") }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }
    private var originals = [URL: Stamp]()

    init(clone: @escaping Clone) { self.clone = clone }

    mutating func track(_ url: URL) throws {
        originals[url] = try Stamp(url)
    }

    func verifySource() throws {
        for (url, original) in originals {
            guard try Stamp(url) == original else { throw Issue("源设备文件已变化，已取消复制：\(url.lastPathComponent)") }
        }
    }

    static func cloneFile(_ source: URL, _ destination: URL) throws {
        guard clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // Staging is private and owned by AVDStore. Never retry a collision, permission
    // failure or exhausted volume as an ordinary copy.
    mutating func copy(_ source: URL, to destination: URL) throws {
        try Task.checkCancellation()
        try track(source)
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: source.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeDirectory:
            try fm.createDirectory(at: destination, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try copy(child, to: destination.appendingPathComponent(child.lastPathComponent))
            }
        case .typeRegular:
            do {
                try clone(source, destination)
                result.cloned += 1
            } catch let error as POSIXError where [.EXDEV, .ENOTSUP, .EOPNOTSUPP, .ENOSYS].contains(error.code) {
                var flags = COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW
                // Seeking for every tiny hole in a fragmented QCOW2 overlay can
                // dominate cross-volume copies. Preserve substantial sparse regions.
                var info = stat()
                if lstat(source.path, &info) == 0 && info.st_blocks * 512 < info.st_size - info.st_size / 100 {
                    flags |= COPYFILE_DATA_SPARSE
                }
                guard copyfile(source.path, destination.path, nil, copyfile_flags_t(flags)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                result.copied += 1
            }
            let output = try fm.attributesOfItem(atPath: destination.path)
            guard output[.type] as? FileAttributeType == .typeRegular,
                  output[.size] as? NSNumber == attributes[.size] as? NSNumber else {
                throw Issue("复制文件校验失败：\(source.lastPathComponent)")
            }
        default:
            throw Issue("设备含外链或特殊文件，已取消复制：\(source.lastPathComponent)")
        }
    }
}
