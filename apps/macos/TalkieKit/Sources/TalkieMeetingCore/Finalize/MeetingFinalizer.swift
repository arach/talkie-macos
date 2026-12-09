import AVFoundation
import Foundation

/// Converts durable meeting segments into aligned provider tracks and the
/// centered playback canonical described by TLK-039.
public struct MeetingFinalizer: Sendable {
    public enum FinalizeError: Error, LocalizedError, Sendable {
        case sessionMismatch
        case noEnabledFeeds
        case noCommittedAudio
        case missingClockRun(feed: MeetingFeedRole, id: Int)
        case invalidSegmentTime(filename: String)
        case invalidSegmentFrameCount(filename: String)
        case segmentFormatMismatch(filename: String)
        case unsupportedPCMFormat(filename: String)
        case cannotCreateAudioFormat
        case cannotCreateConverter(filename: String)
        case conversionFailed(filename: String, detail: String)
        case conversionProducedTooFewFrames(filename: String)
        case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)

        public var errorDescription: String? {
            switch self {
            case .sessionMismatch:
                "The manifest and storage layout refer to different meeting sessions."
            case .noEnabledFeeds:
                "The meeting manifest does not declare an enabled audio feed."
            case .noCommittedAudio:
                "The meeting has no committed audio to finalize."
            case .missingClockRun(let feed, let id):
                "The \(feed.rawValue) feed segment references missing clock run \(id)."
            case .invalidSegmentTime(let filename):
                "Segment \(filename) starts before the meeting epoch or has an invalid timestamp."
            case .invalidSegmentFrameCount(let filename):
                "Segment \(filename) does not match its committed frame count."
            case .segmentFormatMismatch(let filename):
                "Segment \(filename) does not match its clock run's audio format."
            case .unsupportedPCMFormat(let filename):
                "Segment \(filename) could not be decoded as non-interleaved Float32 PCM."
            case .cannotCreateAudioFormat:
                "A canonical meeting audio format could not be created."
            case .cannotCreateConverter(let filename):
                "A sample-rate converter could not be created for \(filename)."
            case .conversionFailed(let filename, let detail):
                "Conversion failed for \(filename): \(detail)"
            case .conversionProducedTooFewFrames(let filename):
                "Conversion produced fewer canonical frames than required for \(filename)."
            case .insufficientDiskSpace(let requiredBytes, let availableBytes):
                MeetingDiskSpaceShortfall.message(
                    requiredBytes: requiredBytes,
                    availableBytes: availableBytes)
            }
        }
    }

    /// TLK-039 canonical provider-track rate.
    public static let canonicalSampleRate: Double = 16_000

    // TLK-039 requires clipping protection for the centered playback mix.
    // This small amount of headroom also covers lossy AAC reconstruction.
    private static let playbackPeakCeiling: Float = 0.95
    private static let ioChunkFrameCount = 4_096

    public init() {}

    /// Finalizes all enabled feeds in `manifest`.
    ///
    /// Segment filenames are resolved inside the corresponding feed directory
    /// in `layout`. Provider tracks are written to `layout.tracksDirectory`;
    /// the playback mix is written to the explicitly supplied URL.
    @discardableResult
    public func finalize(
        manifest: MeetingManifest,
        layout: MeetingStorageLayout,
        playbackURL: URL
    ) throws -> [MeetingFinalizedTrack] {
        guard manifest.sessionID == layout.sessionID else {
            throw FinalizeError.sessionMismatch
        }

        let roles = finalizedRoles(in: manifest)
        guard !roles.isEmpty else {
            throw FinalizeError.noEnabledFeeds
        }
        guard manifest.segments.contains(where: { $0.frameCount > 0 }) else {
            throw FinalizeError.noCommittedAudio
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: layout.tracksDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: playbackURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var plans = try roles.map { role in
            try makePlan(for: role, manifest: manifest, layout: layout)
        }
        let sessionFrameCount = plans.map(\.frameCount).max() ?? 0

        // Both feeds are rendered to full-length Float32 scratch before any
        // encode starts. Discover a volume that cannot hold that here, where
        // nothing has been written yet, rather than as a CoreAudio -40 halfway
        // through the encode.
        try preflightDiskSpace(
            budget: MeetingFinalizeDiskBudget(
                feedCount: roles.count,
                sessionFrameCount: sessionFrameCount),
            tracksDirectory: layout.tracksDirectory,
            playbackDirectory: playbackURL.deletingLastPathComponent())

        let temporaryPCMURLs = Dictionary(uniqueKeysWithValues: roles.map { role in
            (role.rawValue, layout.tracksDirectory.appending(
                path: ".finalize-\(role.rawValue)-\(UUID().uuidString).caf"
            ))
        })
        defer {
            for url in temporaryPCMURLs.values {
                try? fileManager.removeItem(at: url)
            }
        }

        for index in plans.indices {
            let tailFrames = sessionFrameCount - plans[index].frameCount
            if tailFrames > 0 {
                plans[index].gaps.append(frameRange(
                    start: plans[index].frameCount,
                    end: sessionFrameCount
                ))
                plans[index].tailSilenceFrames = tailFrames
                plans[index].frameCount = sessionFrameCount
            }

            guard let pcmURL = temporaryPCMURLs[plans[index].role.rawValue] else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            try render(plan: plans[index], to: pcmURL)
        }

        var pendingTracks: [(plan: FeedPlan, temporaryURL: URL, destinationURL: URL)] = []
        let temporaryPlaybackURL = temporaryAACURL(beside: playbackURL)
        defer {
            for pending in pendingTracks {
                try? fileManager.removeItem(at: pending.temporaryURL)
            }
            try? fileManager.removeItem(at: temporaryPlaybackURL)
        }
        for plan in plans {
            guard let pcmURL = temporaryPCMURLs[plan.role.rawValue] else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            let destinationURL = layout.trackURL(for: plan.role)
            let temporaryURL = temporaryAACURL(beside: destinationURL)
            try encodeMonoAAC(pcmURL: pcmURL, destinationURL: temporaryURL)
            pendingTracks.append((plan, temporaryURL, destinationURL))
        }

        try encodeCenteredPlaybackAAC(
            pcmURLs: roles.compactMap { temporaryPCMURLs[$0.rawValue] },
            frameCount: sessionFrameCount,
            destinationURL: temporaryPlaybackURL
        )

        for pending in pendingTracks {
            try promote(temporaryURL: pending.temporaryURL, destinationURL: pending.destinationURL)
        }
        try promote(temporaryURL: temporaryPlaybackURL, destinationURL: playbackURL)

        let duration = Double(sessionFrameCount) / Self.canonicalSampleRate
        return pendingTracks.map { pending in
            MeetingFinalizedTrack(
                feed: pending.plan.role,
                trackURL: pending.destinationURL,
                duration: duration,
                filledGaps: mergedGaps(pending.plan.gaps)
            )
        }
    }

    /// Throws `.insufficientDiskSpace` when a destination volume cannot hold
    /// this pass. Directories that resolve to the same volume are charged
    /// together. A volume that will not report its capacity is not treated as
    /// a failure — the preflight only ever turns a late failure into an early
    /// one, never a working finalize into a refused one.
    private func preflightDiskSpace(
        budget: MeetingFinalizeDiskBudget,
        tracksDirectory: URL,
        playbackDirectory: URL
    ) throws {
        var demandByVolume: [URL: Int64] = [:]
        for (directory, bytes) in [
            (tracksDirectory, budget.tracksVolumeBytes),
            (playbackDirectory, budget.playbackVolumeBytes),
        ] {
            guard bytes > 0,
                  let volumeURL = try? directory.resourceValues(
                    forKeys: [.volumeURLKey]
                  ).volume else { continue }
            demandByVolume[volumeURL, default: 0] += bytes
        }

        for (volumeURL, requiredBytes) in demandByVolume {
            guard let availableBytes = try? volumeURL.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ).volumeAvailableCapacityForImportantUsage else { continue }
            guard availableBytes >= requiredBytes else {
                throw FinalizeError.insufficientDiskSpace(
                    requiredBytes: requiredBytes,
                    availableBytes: availableBytes)
            }
        }
    }

    private func finalizedRoles(in manifest: MeetingManifest) -> [MeetingFeedRole] {
        MeetingFeedRole.allCases.filter { role in
            manifest.feeds.contains { $0.feed == role && $0.enabled }
                || manifest.segments.contains { $0.feed == role }
        }
    }

    private func makePlan(
        for role: MeetingFeedRole,
        manifest: MeetingManifest,
        layout: MeetingStorageLayout
    ) throws -> FeedPlan {
        let segments = manifest.segments.filter { $0.feed == role }.sorted {
            if $0.firstHostSeconds == $1.firstHostSeconds {
                return $0.index < $1.index
            }
            return $0.firstHostSeconds < $1.firstHostSeconds
        }

        var items: [SegmentPlan] = []
        var gaps: [MeetingPauseRange] = []
        var cursor = 0
        var cumulativeSourceFramesByRun: [RunKey: Int] = [:]
        var cumulativeOutputFramesByRun: [RunKey: Int] = [:]
        var storedSampleRateByRun: [RunKey: Double] = [:]

        for segment in segments {
            guard segment.frameCount >= 0 else {
                throw FinalizeError.invalidSegmentFrameCount(filename: segment.filename)
            }
            guard let run = manifest.clockRuns.first(where: {
                $0.feed == role && $0.id == segment.clockRunID
            }) else {
                throw FinalizeError.missingClockRun(feed: role, id: segment.clockRunID)
            }
            let mapper = try ClockMapper(run: run)
            let desiredStart = try canonicalFramePosition(
                hostSeconds: segment.firstHostSeconds,
                epochHostSeconds: manifest.epochHostSeconds,
                filename: segment.filename
            )
            let silenceBefore = max(0, desiredStart - cursor)
            if silenceBefore > 0 {
                gaps.append(frameRange(start: cursor, end: cursor + silenceBefore))
                cursor += silenceBefore
            }

            let key = RunKey(feedRawValue: role.rawValue, id: run.id)
            let segmentURL = layout.segmentsDirectory(for: role).appending(path: segment.filename)
            let sourceFile = try AVAudioFile(forReading: segmentURL)
            guard sourceFile.length == Int64(segment.frameCount) else {
                throw FinalizeError.invalidSegmentFrameCount(filename: segment.filename)
            }
            let storedSampleRate = sourceFile.processingFormat.sampleRate
            guard storedSampleRate.isFinite, storedSampleRate > 0,
                  sourceFile.processingFormat.channelCount > 0 else {
                throw FinalizeError.segmentFormatMismatch(filename: segment.filename)
            }
            if let existingRate = storedSampleRateByRun[key],
               abs(existingRate - storedSampleRate) >= 0.5 {
                throw FinalizeError.segmentFormatMismatch(filename: segment.filename)
            }
            storedSampleRateByRun[key] = storedSampleRate

            let previousSourceFrames = cumulativeSourceFramesByRun[key, default: 0]
            let previousOutputFrames = cumulativeOutputFramesByRun[key, default: 0]
            let cumulativeSourceFrames = previousSourceFrames + segment.frameCount
            let cumulativeOutputFrames = canonicalFrameCount(
                sourceFrameCount: cumulativeSourceFrames,
                storedSampleRate: storedSampleRate,
                mapper: mapper
            )
            let outputFrameCount = cumulativeOutputFrames - previousOutputFrames
            cumulativeSourceFramesByRun[key] = cumulativeSourceFrames
            cumulativeOutputFramesByRun[key] = cumulativeOutputFrames

            items.append(SegmentPlan(
                segment: segment,
                url: segmentURL,
                mapper: mapper,
                storedSampleRate: storedSampleRate,
                silenceBeforeFrames: silenceBefore,
                outputFrameCount: outputFrameCount
            ))
            cursor += outputFrameCount
        }

        return FeedPlan(
            role: role,
            items: items,
            frameCount: cursor,
            tailSilenceFrames: 0,
            gaps: gaps
        )
    }

    private func render(plan: FeedPlan, to url: URL) throws {
        guard let format = canonicalFormat(channelCount: 1) else {
            throw FinalizeError.cannotCreateAudioFormat
        }
        let writer = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        for item in plan.items {
            try writeSilence(frameCount: item.silenceBeforeFrames, to: writer, format: format)
            let samples = try resampledSamples(for: item)
            try write(samples: samples, to: writer, format: format)
        }
        try writeSilence(frameCount: plan.tailSilenceFrames, to: writer, format: format)
    }

    private func resampledSamples(for item: SegmentPlan) throws -> [Float] {
        if item.outputFrameCount == 0 {
            return []
        }

        let sourceFile = try AVAudioFile(forReading: item.url)
        let sourceFormat = sourceFile.processingFormat
        guard sourceFile.length == Int64(item.segment.frameCount) else {
            throw FinalizeError.invalidSegmentFrameCount(filename: item.segment.filename)
        }
        guard abs(sourceFormat.sampleRate - item.storedSampleRate) < 0.5,
              Int(sourceFormat.channelCount) > 0 else {
            throw FinalizeError.segmentFormatMismatch(filename: item.segment.filename)
        }
        guard sourceFormat.commonFormat == .pcmFormatFloat32,
              !sourceFormat.isInterleaved else {
            throw FinalizeError.unsupportedPCMFormat(filename: item.segment.filename)
        }

        let sourceSamples = try readDownmixedSamples(
            file: sourceFile,
            filename: item.segment.filename
        )
        guard let effectiveFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: storedEffectiveSampleRate(for: item),
            channels: 1,
            interleaved: false
        ), let canonicalFormat = canonicalFormat(channelCount: 1) else {
            throw FinalizeError.cannotCreateAudioFormat
        }
        guard sourceSamples.count <= Int(AVAudioFrameCount.max),
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: effectiveFormat,
                frameCapacity: AVAudioFrameCount(sourceSamples.count)
              ), let inputChannel = inputBuffer.floatChannelData?[0] else {
            throw FinalizeError.cannotCreateAudioFormat
        }
        inputBuffer.frameLength = AVAudioFrameCount(sourceSamples.count)
        sourceSamples.withUnsafeBytes { bytes in
            if let baseAddress = bytes.baseAddress {
                memcpy(inputChannel, baseAddress, bytes.count)
            }
        }

        guard let converter = AVAudioConverter(from: effectiveFormat, to: canonicalFormat) else {
            throw FinalizeError.cannotCreateConverter(filename: item.segment.filename)
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.primeMethod = .none

        var suppliedInput = false
        var endedInput = false
        var result: [Float] = []
        result.reserveCapacity(item.outputFrameCount)
        var emptyPassCount = 0

        while result.count < item.outputFrameCount {
            let requestedFrames = min(Self.ioChunkFrameCount, item.outputFrameCount - result.count)
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: canonicalFormat,
                frameCapacity: AVAudioFrameCount(requestedFrames)
            ) else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, statusPointer in
                if !suppliedInput {
                    suppliedInput = true
                    statusPointer.pointee = .haveData
                    return inputBuffer
                }
                endedInput = true
                statusPointer.pointee = .endOfStream
                return nil
            }
            if status == .error {
                throw FinalizeError.conversionFailed(
                    filename: item.segment.filename,
                    detail: conversionError?.localizedDescription ?? "unknown converter error"
                )
            }

            let producedFrames = Int(outputBuffer.frameLength)
            if producedFrames > 0, let channel = outputBuffer.floatChannelData?[0] {
                result.append(contentsOf: UnsafeBufferPointer(start: channel, count: producedFrames))
                emptyPassCount = 0
            } else {
                emptyPassCount += 1
            }

            if status == .endOfStream || (endedInput && emptyPassCount > 1) {
                break
            }
        }

        guard result.count >= item.outputFrameCount else {
            throw FinalizeError.conversionProducedTooFewFrames(filename: item.segment.filename)
        }
        if result.count > item.outputFrameCount {
            result.removeLast(result.count - item.outputFrameCount)
        }
        return result
    }

    private func readDownmixedSamples(file: AVAudioFile, filename: String) throws -> [Float] {
        let format = file.processingFormat
        var result: [Float] = []
        result.reserveCapacity(Int(file.length))

        while file.framePosition < file.length {
            let remaining = file.length - file.framePosition
            let capacity = AVAudioFrameCount(min(Int64(Self.ioChunkFrameCount), remaining))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            try file.read(into: buffer, frameCount: capacity)
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0, let channels = buffer.floatChannelData else {
                break
            }

            let channelCount = Int(format.channelCount)
            for frame in 0..<frameCount {
                var sum: Float = 0
                for channel in 0..<channelCount {
                    sum += channels[channel][frame]
                }
                result.append(sum / Float(channelCount))
            }
        }

        guard result.count == Int(file.length) else {
            throw FinalizeError.conversionFailed(
                filename: filename,
                detail: "decoded frame count changed while reading"
            )
        }
        return result
    }

    private func write(
        samples: [Float],
        to writer: AVAudioFile,
        format: AVAudioFormat
    ) throws {
        var offset = 0
        while offset < samples.count {
            let count = min(Self.ioChunkFrameCount, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(count)
            ), let channel = buffer.floatChannelData?[0] else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                if let baseAddress = source.baseAddress {
                    channel.update(from: baseAddress.advanced(by: offset), count: count)
                }
            }
            try writer.write(from: buffer)
            offset += count
        }
    }

    private func writeSilence(
        frameCount: Int,
        to writer: AVAudioFile,
        format: AVAudioFormat
    ) throws {
        var remaining = frameCount
        while remaining > 0 {
            let count = min(Self.ioChunkFrameCount, remaining)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(count)
            ), let channel = buffer.floatChannelData?[0] else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            buffer.frameLength = AVAudioFrameCount(count)
            channel.initialize(repeating: 0, count: count)
            try writer.write(from: buffer)
            remaining -= count
        }
    }

    private func encodeMonoAAC(pcmURL: URL, destinationURL: URL) throws {
        let source = try AVAudioFile(forReading: pcmURL)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.canonicalSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let destination = try AVAudioFile(
            forWriting: destinationURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        while source.framePosition < source.length {
            let count = AVAudioFrameCount(min(
                Int64(Self.ioChunkFrameCount),
                source.length - source.framePosition
            ))
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: source.processingFormat,
                frameCapacity: count
            ) else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            try source.read(into: buffer, frameCount: count)
            try destination.write(from: buffer)
        }
    }

    private func encodeCenteredPlaybackAAC(
        pcmURLs: [URL],
        frameCount: Int,
        destinationURL: URL
    ) throws {
        let peak = try playbackMixPeak(pcmURLs: pcmURLs, frameCount: frameCount)
        let scale = peak > Self.playbackPeakCeiling
            ? Self.playbackPeakCeiling / peak
            : 1
        let readers = try pcmURLs.map { try AVAudioFile(forReading: $0) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.canonicalSampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let destination = try AVAudioFile(
            forWriting: destinationURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let outputFormat = destination.processingFormat

        var cursor = 0
        while cursor < frameCount {
            let count = min(Self.ioChunkFrameCount, frameCount - cursor)
            let mix = try mixedSamples(readers: readers, frameCount: count)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(count)
            ), let channels = buffer.floatChannelData else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            buffer.frameLength = AVAudioFrameCount(count)
            for frame in 0..<count {
                let sample = mix[frame] * scale
                channels[0][frame] = sample
                channels[1][frame] = sample
            }
            try destination.write(from: buffer)
            cursor += count
        }
    }

    private func playbackMixPeak(pcmURLs: [URL], frameCount: Int) throws -> Float {
        let readers = try pcmURLs.map { try AVAudioFile(forReading: $0) }
        var peak: Float = 0
        var cursor = 0
        while cursor < frameCount {
            let count = min(Self.ioChunkFrameCount, frameCount - cursor)
            let mix = try mixedSamples(readers: readers, frameCount: count)
            for sample in mix {
                peak = max(peak, abs(sample))
            }
            cursor += count
        }
        return peak
    }

    private func mixedSamples(readers: [AVAudioFile], frameCount: Int) throws -> [Float] {
        var mix = [Float](repeating: 0, count: frameCount)
        for reader in readers {
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: reader.processingFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
            ) else {
                throw FinalizeError.cannotCreateAudioFormat
            }
            try reader.read(into: buffer, frameCount: AVAudioFrameCount(frameCount))
            guard Int(buffer.frameLength) == frameCount,
                  let channel = buffer.floatChannelData?[0] else {
                throw FinalizeError.conversionFailed(
                    filename: reader.url.lastPathComponent,
                    detail: "canonical PCM track ended early"
                )
            }
            for frame in 0..<frameCount {
                mix[frame] += channel[frame]
            }
        }
        return mix
    }

    private func canonicalFormat(channelCount: AVAudioChannelCount) -> AVAudioFormat? {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.canonicalSampleRate,
            channels: channelCount,
            interleaved: false
        )
    }

    private func canonicalFrameCount(
        sourceFrameCount: Int,
        storedSampleRate: Double,
        mapper: ClockMapper
    ) -> Int {
        guard sourceFrameCount > 0 else { return 0 }
        return max(1, Int((
            Double(sourceFrameCount)
                * mapper.nominalSampleRate
                * mapper.secondsPerSample
                * Self.canonicalSampleRate
                / storedSampleRate
        ).rounded()))
    }

    /// Capture durability may store device-rate WAVs or may make a nominal
    /// conversion before commit. In both cases this recovers the rate of the
    /// stored samples on the host clock, then applies only the measured drift.
    private func storedEffectiveSampleRate(for item: SegmentPlan) -> Double {
        item.storedSampleRate
            / (item.mapper.nominalSampleRate * item.mapper.secondsPerSample)
    }

    private func canonicalFramePosition(secondsFromEpoch: TimeInterval) -> Int {
        max(0, Int((secondsFromEpoch * Self.canonicalSampleRate).rounded()))
    }

    private func canonicalFramePosition(
        hostSeconds: TimeInterval,
        epochHostSeconds: TimeInterval,
        filename: String
    ) throws -> Int {
        let relativeSeconds = hostSeconds - epochHostSeconds
        guard relativeSeconds.isFinite,
              relativeSeconds >= -(0.5 / Self.canonicalSampleRate) else {
            throw FinalizeError.invalidSegmentTime(filename: filename)
        }
        return canonicalFramePosition(secondsFromEpoch: relativeSeconds)
    }

    private func frameRange(start: Int, end: Int) -> MeetingPauseRange {
        MeetingPauseRange(
            start: Double(start) / Self.canonicalSampleRate,
            end: Double(end) / Self.canonicalSampleRate
        )
    }

    private func mergedGaps(_ gaps: [MeetingPauseRange]) -> [MeetingPauseRange] {
        let sorted = gaps.sorted { $0.start < $1.start }
        var result: [MeetingPauseRange] = []
        for gap in sorted {
            guard let end = gap.end, end > gap.start else { continue }
            if let last = result.last,
               let lastEnd = last.end,
               gap.start <= lastEnd + (0.5 / Self.canonicalSampleRate) {
                result[result.count - 1].end = max(lastEnd, end)
            } else {
                result.append(gap)
            }
        }
        return result
    }

    private func temporaryAACURL(beside destinationURL: URL) -> URL {
        destinationURL.deletingLastPathComponent().appending(
            path: ".\(destinationURL.lastPathComponent)-\(UUID().uuidString).tmp.m4a"
        )
    }

    private func promote(temporaryURL: URL, destinationURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destinationURL)
        }
    }
}

private struct RunKey: Hashable {
    let feedRawValue: String
    let id: Int
}

private struct SegmentPlan {
    let segment: MeetingCommittedSegment
    let url: URL
    let mapper: ClockMapper
    let storedSampleRate: Double
    let silenceBeforeFrames: Int
    let outputFrameCount: Int
}

private struct FeedPlan {
    let role: MeetingFeedRole
    let items: [SegmentPlan]
    var frameCount: Int
    var tailSilenceFrames: Int
    var gaps: [MeetingPauseRange]
}
