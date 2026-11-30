import Darwin
import Foundation

/// What is read from an agent's session file as its records arrive (plan 050 KTD5): the budget's total, the usage
/// line. A projection folds each record into what it shows, and starts again on `reset`.
public protocol AgentRecordProjection: Sendable {
    /// Feeds it one record, in the file's order.
    mutating func take(_ record: AgentRecord)
    /// Feeds it one line's records, with where the line starts in the file: what a projection whose items are named by
    /// their place reads. By default each record goes to `take`.
    mutating func take(_ records: [AgentRecord], at offset: Int)
    /// The file started again (cut short, or replaced): everything taken is forgotten.
    mutating func reset()
    /// Only a line holding one of these bytes can give it a record it takes, so the others need not be decoded; nil
    /// when every line can.
    var markers: [Data]? { get }
}

extension AgentRecordProjection {
    public mutating func take(_ records: [AgentRecord], at offset: Int) {
        for record in records { take(record) }
    }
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
    private var markers: [Data]?
    /// How many lines were decoded: each once, whatever number of projections read it.
    public private(set) var decodedLines = 0
    /// Where the first line read starts: 0 from the file's first byte, else just past the line the start fell in (nil
    /// until that line has ended). What comes before it was never read (plan 050 R10).
    public private(set) var windowStart: Int?

    /// `offset`: where the first `feed` starts, for bytes handed in rather than read; `read` sets it from `start`.
    public init(format: AgentFormat, start: Start = .beginning, offset: Int = 0, projections: [any AgentRecordProjection]) {
        self.format = format
        self.start = start
        self.offset = offset
        self.skipFirst = offset > 0
        self.windowStart = offset == 0 ? 0 : nil
        self.projections = projections
        self.markers = Self.markers(projections)
    }

    private static func markers(_ projections: [any AgentRecordProjection]) -> [Data]? {
        if projections.contains(where: { $0.markers == nil }) { return nil }
        return projections.flatMap { $0.markers ?? [] }
    }

    /// The projection of this type, as fed so far.
    public func projection<P: AgentRecordProjection>(_ type: P.Type) -> P? {
        for projection in projections {
            if let found = projection as? P { return found }
        }
        return nil
    }

    /// Changes the projection of this type in place, giving what `body` gives; nil when there is none.
    @discardableResult
    public mutating func update<P: AgentRecordProjection, R>(_ type: P.Type, _ body: (inout P) -> R) -> R? {
        guard let index = projections.firstIndex(where: { $0 is P }), var found = projections[index] as? P else { return nil }
        let result = body(&found)
        projections[index] = found
        return result
    }

    /// Adds a projection that has read the file up to where this tail is: it takes every line from here on. One of
    /// the same type is replaced.
    public mutating func add(_ projection: any AgentRecordProjection) {
        let type = ObjectIdentifier(Swift.type(of: projection))
        projections.removeAll { ObjectIdentifier(Swift.type(of: $0)) == type }
        projections.append(projection)
        markers = Self.markers(projections)
    }

    /// Takes the projection of this type out, giving it as it was.
    @discardableResult
    public mutating func remove<P: AgentRecordProjection>(_ type: P.Type) -> P? {
        guard let index = projections.firstIndex(where: { $0 is P }) else { return nil }
        let found = projections.remove(at: index) as? P
        markers = Self.markers(projections)
        return found
    }

    /// This tail with only the projection of this type: the same file, the same place, the same line not yet ended.
    /// Nil when it has none.
    public func keeping<P: AgentRecordProjection>(only type: P.Type) -> AgentFileTail? {
        guard let found = projection(type) else { return nil }
        var copy = self
        copy.projections = [found]
        copy.markers = Self.markers(copy.projections)
        return copy
    }

    /// Moves `other`'s projection of this type onto this tail, so one read of the file feeds both from here on:
    /// `other` (which started where this one did not, such as the file's first byte) reads the file at `path` up to
    /// where this tail is, and is adopted only if it is then the same file at the same place. False, with nothing
    /// changed here, when it is not.
    public mutating func adopt<P: AgentRecordProjection>(_ type: P.Type, from other: AgentFileTail, path: String) -> Bool {
        guard identity != nil, other.format == format else { return false }
        var other = other
        if other.offset < offset || other.identity != identity { other.read(path: path, upTo: offset) }
        guard other.identity == identity, other.offset == offset, let found = other.projection(type) else { return false }
        add(found)
        return true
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
                windowStart = lineStart + start + line.count + 1
                continue
            }
            if let markers, !markers.contains(where: { line.range(of: $0) != nil }) { continue }
            let records = AgentRecordDecoder.records(line: line, format: format)
            decodedLines += 1
            guard !records.isEmpty else { continue }
            let at = lineStart + start
            for index in projections.indices { projections[index].take(records, at: at) }
            decoded.append(Line(offset: at, records: records))
        }
        return decoded
    }

    /// Forgets the file and what every projection took; the next `read` starts at `start` again.
    public mutating func reset() {
        identity = nil
        offset = 0
        skipFirst = false
        windowStart = 0
        buffer.clear()
        for index in projections.indices { projections[index].reset() }
    }

    /// The most bytes one step of `read` takes from the file: a long file, such as a whole session counted from its first
    /// byte, is read in steps of this many, each fed and let go before the next, never held whole.
    public static let readStep = 262_144

    /// For the tests: the most bytes held at once while reading, the step read plus the line still waiting for its end.
    public private(set) var peakHeld = 0

    /// Reads what the file at `path` gained since the last read. A file shorter than where the reading is, or another
    /// file in its place, starts again: the projections are reset and the reading goes back to `start`. Nothing is read
    /// from a file that cannot be opened. `upTo`: read no further than this byte, for a tail catching up to another.
    /// The bytes are read in steps of `readStep` into one buffer, so a long file is never in memory whole.
    @discardableResult
    public mutating func read(path: String, upTo limit: Int? = nil) -> Read {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Read(bytes: 0, reset: false) }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return Read(bytes: 0, reset: false) }
        let size = min(Int(info.st_size), limit ?? Int.max)
        let found = Identity(device: Int(info.st_dev), inode: UInt64(info.st_ino))
        var restarted = false
        if identity != found || Int(info.st_size) < offset {
            restarted = identity != nil
            reset()
            identity = found
            offset = start.offset(size: size)
            skipFirst = offset > 0
            windowStart = offset == 0 ? 0 : nil
        }
        guard size > offset else { return Read(bytes: 0, reset: restarted) }
        let descriptor = handle.fileDescriptor
        var step = Data(count: min(Self.readStep, size - offset))
        var total = 0
        while offset < size {
            let want = min(step.count, size - offset)
            let at = off_t(offset)
            let got: Int = step.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(descriptor, base, want, at)
            }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            peakHeld = max(peakHeld, got + buffer.waiting)
            feed(step.prefix(got))
            total += got
        }
        return Read(bytes: total, reset: restarted)
    }
}
