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
