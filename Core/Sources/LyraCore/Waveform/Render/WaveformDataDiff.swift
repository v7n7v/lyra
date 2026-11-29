import Foundation

// Overhaul ownership: E4 (wave 1). Cheap change detection for waveforms that grow while a stream is learned.

public extension WaveformData {
    /// The index of the first full-resolution column that differs from `other` (a column count that differs counts
    /// as a difference at the shorter count), or nil when both are identical. Compares 4 KB blocks with `memcmp`,
    /// so a 4-minute song costs microseconds.
    func firstDifferingColumn(from other: WaveformData) -> Int? {
        let a = levels.first?.bytes ?? []
        let b = other.levels.first?.bytes ?? []
        let common = min(a.count, b.count)
        var firstByte: Int? = nil
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return }
                let block = 4096
                var offset = 0
                while offset < common {
                    let n = min(block, common - offset)
                    if memcmp(ba + offset, bb + offset, n) != 0 {
                        var i = offset
                        while i < offset + n, ba[i] == bb[i] { i += 1 }
                        firstByte = i
                        return
                    }
                    offset += n
                }
            }
        }
        if let firstByte { return firstByte / WaveformData.bytesPerColumn }
        if a.count != b.count { return common / WaveformData.bytesPerColumn }
        return nil
    }

    /// The full-resolution columns that differ from `other`: from the first differing column to the last one (a
    /// column count that differs counts as a difference from the shorter count to the longer one), or nil when both
    /// are identical. A stream learned live changes a short run of columns per update, so only the tiles over that
    /// run need redrawing. Compares 4 KB blocks from both ends with `memcmp`.
    func differingColumnRange(from other: WaveformData) -> ClosedRange<Int>? {
        guard let first = firstDifferingColumn(from: other) else { return nil }
        let a = levels.first?.bytes ?? []
        let b = other.levels.first?.bytes ?? []
        if a.count != b.count {
            return first...max(first, max(a.count, b.count) / WaveformData.bytesPerColumn - 1)
        }
        var lastByte = first * WaveformData.bytesPerColumn
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                guard let ba = pa.baseAddress, let bb = pb.baseAddress else { return }
                let block = 4096
                var end = a.count
                let floor = first * WaveformData.bytesPerColumn
                while end > floor {
                    let start = max(floor, end - block)
                    if memcmp(ba + start, bb + start, end - start) != 0 {
                        var i = end - 1
                        while i > start, ba[i] == bb[i] { i -= 1 }
                        lastByte = i
                        return
                    }
                    end = start
                }
            }
        }
        return first...max(first, lastByte / WaveformData.bytesPerColumn)
    }

    /// True when both values share the same level-0 storage (same buffer, same length, same duration): a
    /// constant-time "nothing changed" check for callers that receive the value again on every update.
    func sharesStorage(with other: WaveformData) -> Bool {
        guard duration == other.duration, columnCount == other.columnCount else { return false }
        guard let a = levels.first?.bytes, let b = other.levels.first?.bytes else { return levels.isEmpty && other.levels.isEmpty }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress }
        }
    }
}
