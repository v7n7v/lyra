#if !canImport(CoreAudio)
import Foundation

// Windows stand-in for the few CoreAudio types LyraDSP uses. Compiles to nothing on macOS.
//
// `AudioBufferList` keeps CoreAudio's memory layout (a 4-byte count, padding, then a variable-length
// array of 16-byte buffers) so the engine's render functions run unchanged.

public typealias OSStatus = Int32
public let noErr: OSStatus = 0

public typealias AudioObjectID = UInt32
public typealias AudioDeviceID = AudioObjectID
public let kAudioObjectUnknown: AudioObjectID = 0

public struct AudioBuffer {
    public var mNumberChannels: UInt32
    public var mDataByteSize: UInt32
    public var mData: UnsafeMutableRawPointer?

    public init() {
        mNumberChannels = 0
        mDataByteSize = 0
        mData = nil
    }

    public init(mNumberChannels: UInt32, mDataByteSize: UInt32, mData: UnsafeMutableRawPointer?) {
        self.mNumberChannels = mNumberChannels
        self.mDataByteSize = mDataByteSize
        self.mData = mData
    }
}

public struct AudioBufferList {
    public var mNumberBuffers: UInt32
    /// The first of `mNumberBuffers` buffers; the rest follow in memory.
    public var mBuffers: AudioBuffer

    public init() {
        mNumberBuffers = 0
        mBuffers = AudioBuffer()
    }

    public init(mNumberBuffers: UInt32, mBuffers: AudioBuffer) {
        self.mNumberBuffers = mNumberBuffers
        self.mBuffers = mBuffers
    }

    /// Allocates a zeroed list with room for `maximumBuffers` buffers and `mNumberBuffers` set to that count
    /// (free it with `free(list.unsafeMutablePointer)`, like CoreAudio's).
    public static func allocate(maximumBuffers: Int) -> UnsafeMutableAudioBufferListPointer {
        let count = max(maximumBuffers, 1)
        let size = MemoryLayout<AudioBufferList>.size + (count - 1) * MemoryLayout<AudioBuffer>.stride
        // calloc so that `free` (what the engine's test hook uses) releases it.
        let raw = calloc(1, size)!
        let pointer = raw.assumingMemoryBound(to: AudioBufferList.self)
        pointer.pointee.mNumberBuffers = UInt32(maximumBuffers)
        return UnsafeMutableAudioBufferListPointer(pointer)
    }
}

public struct UnsafeMutableAudioBufferListPointer: MutableCollection, RandomAccessCollection {
    public let unsafeMutablePointer: UnsafeMutablePointer<AudioBufferList>

    public init(_ pointer: UnsafeMutablePointer<AudioBufferList>) {
        unsafeMutablePointer = pointer
    }

    public init?(_ pointer: UnsafeMutablePointer<AudioBufferList>?) {
        guard let pointer else { return nil }
        unsafeMutablePointer = pointer
    }

    public init(_ pointer: UnsafePointer<AudioBufferList>) {
        unsafeMutablePointer = UnsafeMutablePointer(mutating: pointer)
    }

    public var count: Int {
        get { Int(unsafeMutablePointer.pointee.mNumberBuffers) }
        nonmutating set { unsafeMutablePointer.pointee.mNumberBuffers = UInt32(newValue) }
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }

    private func bufferPointer(_ index: Int) -> UnsafeMutablePointer<AudioBuffer> {
        let offset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers)!
        let first = (UnsafeMutableRawPointer(unsafeMutablePointer) + offset).assumingMemoryBound(to: AudioBuffer.self)
        return first + index
    }

    public subscript(index: Int) -> AudioBuffer {
        get {
            precondition(index >= 0 && index < count, "AudioBufferList index out of range")
            return bufferPointer(index).pointee
        }
        nonmutating set {
            precondition(index >= 0 && index < count, "AudioBufferList index out of range")
            bufferPointer(index).pointee = newValue
        }
    }
}
#endif
