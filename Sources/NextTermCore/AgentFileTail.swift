import Darwin
import Foundation

/// What is read from an agent's session file as its records arrive (plan 050 KTD5): the budget's total, the usage
/// line. A projection folds each record into what it shows, and starts again on `reset`.
public protocol AgentRecordProjection: Sendable {
    /// Feeds it one record, in the file's order.
    mutating func take(_ record: AgentRecord)
    /// The file started again (cut short, or replaced): everything taken is forgotten.
    mutating func reset()
    /// Only a line holding one of these bytes can give it a record it takes, so the others need not be decoded; nil
    /// when every line can.
    var markers: [Data]? { get }
}

/// Splits bytes into lines: a line not yet ended waits for the bytes that end it.
struct AgentLineBuffer: Sendable {
    private var pending = Data()

    /// The bytes waiting for their newline.
    var waiting: Int { pending.count }

    /// The whole lines `data` completes, without their newlines, each with how many bytes before it were taken first.
    mutating func lines(_ data: Data) -> [(start: Int, line: Data)] {
        guard !data.isEmpty else { return [] }
        pending.append(data)
        var lines: [(start: Int, line: Data)] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            lines.append((start - pending.startIndex, Data(pending[start..<newline])))
            start = pending.index(after: newline)
        }
        pending = Data(pending[start...])
        return lines
    }

    mutating func clear() { pending = Data() }
}

/// One session file followed as it grows (plan 050 KTD5): where the reading is, the line not yet ended, and which file
/// it is, so a file cut short or replaced by another starts every projection again. Each appended line is decoded once
/// and fed to every projection. Each consumer keeps its own tail, from where it starts reading.
public struct AgentFileTail: Sendable {
    /// Where a file is first read from, and again after it started again.
    public enum Start: Equatable, Sendable {
        /// Its first byte: a total counts the whole session.
        case beginning
        /// This many bytes before its end; the line the start falls in is skipped, never read in part.
        case last(Int)

        public func offset(size: Int) -> Int {
            switch self {
            case .beginning: return 0
            case .last(let bytes): return max(0, size - bytes)
            }
        }
    }

    /// Which file: its device and inode.
    public struct Identity: Equatable, Sendable {
        public var device: Int
        public var inode: UInt64
    }

    /// One decoded line: where it starts in the file, and its records.
    public struct Line: Equatable, Sendable {
        public var offset: Int
        public var records: [AgentRecord]
    }

    /// What one `read` did.
    public struct Read: Equatable, Sendable {
        /// The bytes read.
        public var bytes: Int
        /// The file started again: every projection was reset first.
        public var reset: Bool
    }

    public let format: AgentFormat
    public let start: Start
    /// Where in the file the next bytes start.
    public private(set) var offset: Int
    /// The file read, once one has been.
    public private(set) var identity: Identity?
    public private(set) var projections: [any AgentRecordProjection]
    private var buffer = AgentLineBuffer()
    /// Started inside the file: the line the start falls in is dropped.
    private var skipFirst: Bool
    /// The bytes a decoded line must hold, nil for every line: the union of the projections' markers.
    private let markers: [Data]?

    /// `offset`: where the first `feed` starts, for bytes handed in rather than read; `read` sets it from `start`.
    public init(format: AgentFormat, start: Start = .beginning, offset: Int = 0, projections: [any AgentRecordProjection]) {
        self.format = format
        self.start = start
        self.offset = offset
        self.skipFirst = offset > 0
        self.projections = projections
        if projections.contains(where: { $0.markers == nil }) {
            markers = nil
        } else {
            markers = projections.flatMap { $0.markers ?? [] }
        }
    }

    /// The projection of this type, as fed so far.
    public func projection<P: AgentRecordProjection>(_ type: P.Type) -> P? {
        for projection in projections {
            if let found = projection as? P { return found }
        }
        return nil
    }

    /// Feeds the bytes that follow `offset` in the file: each line they complete is decoded and its records handed to
    /// every projection. Gives the lines decoded.
    @discardableResult
    public mutating func feed(_ data: Data) -> [Line] {
        guard !data.isEmpty else { return [] }
        let lineStart = offset - buffer.waiting
        offset += data.count
        var decoded: [Line] = []
        for (start, line) in buffer.lines(data) {
            if skipFirst {
                skipFirst = false
                continue
            }
            if let markers, !markers.contains(where: { line.range(of: $0) != nil }) { continue }
            let records = AgentRecordDecoder.records(line: line, format: format)
            guard !records.isEmpty else { continue }
            for record in records {
                for index in projections.indices { projections[index].take(record) }
            }
            decoded.append(Line(offset: lineStart + start, records: records))
        }
        return decoded
    }

    /// Forgets the file and what every projection took; the next `read` starts at `start` again.
    public mutating func reset() {
        identity = nil
        offset = 0
        skipFirst = false
        buffer.clear()
        for index in projections.indices { projections[index].reset() }
    }

    /// Reads what the file at `path` gained since the last read. A file shorter than where the reading is, or another
    /// file in its place, starts again: the projections are reset and the reading goes back to `start`. Nothing is read
    /// from a file that cannot be opened.
    @discardableResult
    public mutating func read(path: String) -> Read {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Read(bytes: 0, reset: false) }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return Read(bytes: 0, reset: false) }
        let size = Int(info.st_size)
        let found = Identity(device: Int(info.st_dev), inode: UInt64(info.st_ino))
        var restarted = false
        if identity != found || size < offset {
            restarted = identity != nil
            reset()
            identity = found
            offset = start.offset(size: size)
            skipFirst = offset > 0
        }
        guard size > offset else { return Read(bytes: 0, reset: restarted) }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: size - offset), !data.isEmpty else { return Read(bytes: 0, reset: restarted) }
        feed(data)
        return Read(bytes: data.count, reset: restarted)
    }
}
