import AVFAudio
import Foundation

/// Ensures synthesized audio buffers are dispatched in strict ascending `sequenceID` order,
/// even when concurrent synthesis tasks (e.g., MiMo Voice Clone) finish out of order.
public actor PlaybackQueue {
    private var nextExpectedSequenceID: UInt64 = 1
    private var firstEmission: [UInt64: @Sendable () -> Void] = [:]
    private var pendingChunks: [UInt64: [SendableAudioBuffer]] = [:]
    private var completedSequences: Set<UInt64> = []
    private var skippedSequences: Set<UInt64> = []
    private let onEmitBuffer: @Sendable (SendableAudioBuffer) -> Void
    private let onFlushSink: @Sendable () -> Void

    public init(
        startingSequenceID: UInt64 = 1,
        onEmitBuffer: @escaping @Sendable (SendableAudioBuffer) -> Void,
        onFlushSink: @escaping @Sendable () -> Void
    ) {
        self.nextExpectedSequenceID = startingSequenceID
        self.onEmitBuffer = onEmitBuffer
        self.onFlushSink = onFlushSink
    }

    public func observeFirstEmission(sequenceID: UInt64, action: @escaping @Sendable () -> Void) {
        guard sequenceID >= nextExpectedSequenceID else { return }
        firstEmission[sequenceID] = action
    }

    private func emit(_ buffer: SendableAudioBuffer) {
        firstEmission.removeValue(forKey: nextExpectedSequenceID)?()
        onEmitBuffer(buffer)
    }

    public func enqueueChunk(_ buffer: SendableAudioBuffer, forSequence sequenceID: UInt64) {
        guard !skippedSequences.contains(sequenceID), sequenceID >= nextExpectedSequenceID else {
            return
        }
        if sequenceID == nextExpectedSequenceID {
            emit(buffer)
        } else {
            pendingChunks[sequenceID, default: []].append(buffer)
        }
    }

    public func markCompleted(sequenceID: UInt64) {
        guard sequenceID >= nextExpectedSequenceID else { return }
        completedSequences.insert(sequenceID)
        drainReadySequences()
    }

    public func markSkipped(sequenceID: UInt64) {
        guard sequenceID >= nextExpectedSequenceID else { return }
        firstEmission.removeValue(forKey: sequenceID)
        skippedSequences.insert(sequenceID)
        pendingChunks.removeValue(forKey: sequenceID)
        drainReadySequences()
    }

    public func reset(startingAt sequenceID: UInt64 = 1) {
        firstEmission.removeAll()
        pendingChunks.removeAll()
        completedSequences.removeAll()
        skippedSequences.removeAll()
        nextExpectedSequenceID = sequenceID
        onFlushSink()
    }

    private func drainReadySequences() {
        while true {
            if skippedSequences.contains(nextExpectedSequenceID) {
                skippedSequences.remove(nextExpectedSequenceID)
                pendingChunks.removeValue(forKey: nextExpectedSequenceID)
                nextExpectedSequenceID += 1
                continue
            }

            if let buffered = pendingChunks.removeValue(forKey: nextExpectedSequenceID) {
                for buf in buffered {
                    emit(buf)
                }
            }

            if completedSequences.contains(nextExpectedSequenceID) {
                firstEmission.removeValue(forKey: nextExpectedSequenceID)
                completedSequences.remove(nextExpectedSequenceID)
                nextExpectedSequenceID += 1
                // Emit any chunks already queued for the new current sequence
                if let ready = pendingChunks.removeValue(forKey: nextExpectedSequenceID) {
                    for buf in ready {
                        emit(buf)
                    }
                }
            } else {
                break
            }
        }
    }
}
