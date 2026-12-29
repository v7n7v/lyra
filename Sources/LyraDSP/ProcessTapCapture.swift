import Foundation
import CoreAudio
import LyraCore
import Synchronization

/// Real-time capture of a deck helper's process tree via a macOS CoreAudio
/// Process Tap.
///
/// A `CATapDescription` stereo mixdown is created with
/// `muteBehavior = .mutedWhenTapped`, so the tapped processes stay audible
/// until Lyra actually reads the tap through its private aggregate
/// device, at which point their direct hardware output is muted and all
/// audio is routed through the Lyra mixer instead (no doubling).
///
/// The aggregate device's IOProc converts whatever buffer layout the HAL
/// delivers (interleaved or non-interleaved stereo Float32) into interleaved
/// stereo Float32 and pushes it into `ringBuffer`. The IOProc performs no
/// heap allocation: conversion uses a scratch buffer allocated at init.
public final class ProcessTapCapture: @unchecked Sendable {

    public let deck: DeckID
    public let ringBuffer: SPSCRingBuffer

    /// Frames of interleaved stereo scratch available to the IOProc.
    private let scratchFrameCapacity = 16_384
    private let scratch: UnsafeMutableBufferPointer<Float>

    private let stateLock = NSLock()
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var running = false
    private var pids: [Int32] = []
    private let heard = HeardFlag()

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    public var tappedPIDs: [Int32] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pids
    }

    /// Something other than silence has come through since the app started: macOS lets Lyra hear its players.
    public var hasHeardSound: Bool { heard.isSet.load(ordering: .relaxed) }

    /// Set once by the audio thread.
    private final class HeardFlag: Sendable { let isSet = Atomic<Bool>(false) }

    public init(deck: DeckID, ringBuffer: SPSCRingBuffer) {
        self.deck = deck
        self.ringBuffer = ringBuffer
        self.scratch = UnsafeMutableBufferPointer<Float>.allocate(capacity: scratchFrameCapacity * 2)
        scratch.initialize(repeating: 0)
    }

    deinit {
        stop()
        scratch.deallocate()
    }

    // MARK: - Lifecycle

    /// Starts (or restarts) tapping the given CoreAudio process objects.
    ///
    /// - Throws: an `NSOSStatusErrorDomain` error if any HAL call fails.
    ///   Partially created HAL objects are destroyed before rethrowing.
    public func startTapping(processObjectIDs: [AudioObjectID], pids newPIDs: [Int32]) throws {
        guard !processObjectIDs.isEmpty else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareUnspecifiedError), userInfo: [
                NSLocalizedDescriptionKey: "ProcessTapCapture: no process objects to tap"
            ])
        }
        stop()

        // 1. Process tap: stereo mixdown, muted once we actually read it.
        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.isPrivate = true
        tapDescription.isExclusive = false
        tapDescription.name = "Lyra Tap \(deck.rawValue)"
        tapDescription.uuid = UUID()

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard status == noErr, newTapID != kAudioObjectUnknown else {
            throw Self.statusError(status, "AudioHardwareCreateProcessTap")
        }

        do {
            // 2. Tap UID + stream format.
            guard let tapUID = try Self.tapUID(of: newTapID) else {
                throw Self.statusError(kAudioHardwareUnspecifiedError, "kAudioTapPropertyUID")
            }
            _ = Self.tapFormat(of: newTapID) // read for validation; mixdown is stereo Float32

            // 3. Private aggregate device wrapping the tap.
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Lyra Tap \(deck.rawValue)",
                kAudioAggregateDeviceUIDKey: "app.lyra.tap.\(deck.rawValue).\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            var newAggregateID = AudioDeviceID(kAudioObjectUnknown)
            status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregateID)
            guard status == noErr, newAggregateID != kAudioObjectUnknown else {
                throw Self.statusError(status, "AudioHardwareCreateAggregateDevice")
            }

            do {
                // 4. IOProc: convert to interleaved stereo and fill the ring.
                let ring = ringBuffer
                let scratchBase = scratch.baseAddress
                let scratchFrames = scratchFrameCapacity
                let heard = heard
                var newIOProcID: AudioDeviceIOProcID?
                status = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggregateID, nil) {
                    _, inInputData, _, _, _ in
                    if !heard.isSet.load(ordering: .relaxed), Self.isSounding(inInputData) {
                        heard.isSet.store(true, ordering: .relaxed)
                    }
                    Self.writeInterleaved(
                        from: inInputData,
                        ring: ring,
                        scratch: scratchBase,
                        scratchFrameCapacity: scratchFrames
                    )
                }
                guard status == noErr, let createdIOProcID = newIOProcID else {
                    throw Self.statusError(status, "AudioDeviceCreateIOProcIDWithBlock")
                }

                status = AudioDeviceStart(newAggregateID, createdIOProcID)
                guard status == noErr else {
                    AudioDeviceDestroyIOProcID(newAggregateID, createdIOProcID)
                    throw Self.statusError(status, "AudioDeviceStart")
                }

                stateLock.lock()
                tapID = newTapID
                aggregateDeviceID = newAggregateID
                ioProcID = createdIOProcID
                pids = newPIDs
                running = true
                stateLock.unlock()
            } catch {
                AudioHardwareDestroyAggregateDevice(newAggregateID)
                throw error
            }
        } catch {
            AudioHardwareDestroyProcessTap(newTapID)
            throw error
        }
    }

    /// Stops the IOProc and destroys the aggregate device and the tap, in
    /// that order, then clears the ring buffer. Safe to call when stopped.
    public func stop() {
        stateLock.lock()
        let oldTapID = tapID
        let oldAggregateID = aggregateDeviceID
        let oldIOProcID = ioProcID
        tapID = AudioObjectID(kAudioObjectUnknown)
        aggregateDeviceID = AudioDeviceID(kAudioObjectUnknown)
        ioProcID = nil
        pids = []
        running = false
        stateLock.unlock()

        if oldAggregateID != kAudioObjectUnknown, let oldIOProcID {
            AudioDeviceStop(oldAggregateID, oldIOProcID)
            AudioDeviceDestroyIOProcID(oldAggregateID, oldIOProcID)
        }
        if oldAggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(oldAggregateID)
        }
        if oldTapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(oldTapID)
        }
        ringBuffer.clear()
    }

    // MARK: - IOProc conversion (real-time, no allocation)

    /// True when the first channel buffer holds anything but digital silence.
    private static func isSounding(_ inputData: UnsafePointer<AudioBufferList>) -> Bool {
        let buffer = inputData.pointee.mBuffers
        guard let data = buffer.mData else { return false }
        let samples = data.assumingMemoryBound(to: Float.self)
        for i in 0..<(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size) where samples[i] != 0 { return true }
        return false
    }

    /// Converts one HAL input buffer list to interleaved stereo Float32 and
    /// writes it into `ring`. Handles interleaved (`mNumberBuffers == 1`)
    /// and non-interleaved (`mNumberBuffers >= 2`) layouts, chunking through
    /// the pre-allocated `scratch` when a callback exceeds its capacity.
    private static func writeInterleaved(
        from inputData: UnsafePointer<AudioBufferList>,
        ring: SPSCRingBuffer,
        scratch: UnsafeMutablePointer<Float>?,
        scratchFrameCapacity: Int
    ) {
        guard let scratch, scratchFrameCapacity > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: inputData)
        )
        guard !buffers.isEmpty else { return }

        if buffers.count == 1 {
            // Interleaved (or mono) Float32.
            let buffer = buffers[0]
            guard let rawData = buffer.mData, buffer.mNumberChannels > 0 else { return }
            let channels = Int(buffer.mNumberChannels)
            let frameCount = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            guard frameCount > 0 else { return }
            let source = rawData.assumingMemoryBound(to: Float.self)

            if channels == 2 {
                _ = ring.writeInterleaved(source, frameCount: frameCount)
                return
            }
            // Mono -> duplicate; >2 channels -> take the first pair.
            var offset = 0
            while offset < frameCount {
                let chunk = min(scratchFrameCapacity, frameCount - offset)
                for frame in 0..<chunk {
                    let base = (offset + frame) * channels
                    scratch[frame * 2] = source[base]
                    scratch[frame * 2 + 1] = channels == 1 ? source[base] : source[base + 1]
                }
                _ = ring.writeInterleaved(scratch, frameCount: chunk)
                offset += chunk
            }
            return
        }

        // Non-interleaved: buffer 0 = left, buffer 1 = right.
        let leftBuffer = buffers[0]
        let rightBuffer = buffers[1]
        guard let leftRaw = leftBuffer.mData, let rightRaw = rightBuffer.mData else { return }
        let frameCount = min(
            Int(leftBuffer.mDataByteSize) / MemoryLayout<Float>.size,
            Int(rightBuffer.mDataByteSize) / MemoryLayout<Float>.size
        )
        guard frameCount > 0 else { return }
        let left = leftRaw.assumingMemoryBound(to: Float.self)
        let right = rightRaw.assumingMemoryBound(to: Float.self)

        var offset = 0
        while offset < frameCount {
            let chunk = min(scratchFrameCapacity, frameCount - offset)
            for frame in 0..<chunk {
                scratch[frame * 2] = left[offset + frame]
                scratch[frame * 2 + 1] = right[offset + frame]
            }
            _ = ring.writeInterleaved(scratch, frameCount: chunk)
            offset += chunk
        }
    }

    // MARK: - Tap properties

    private static func tapUID(of tapID: AudioObjectID) throws -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(tapID, &address, 0, nil, &dataSize, $0)
        }
        guard status == noErr else { throw statusError(status, "kAudioTapPropertyUID") }
        return uid as String?
    }

    private static func tapFormat(of tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &dataSize, &format) == noErr else {
            return nil
        }
        return format
    }

    private static func statusError(_ status: OSStatus, _ operation: String) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "ProcessTapCapture: \(operation) failed (OSStatus \(status))"
        ])
    }
}
