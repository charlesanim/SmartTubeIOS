import AVFoundation

// MARK: - MP4Muxer

/// Puts the picture of one file and the sound of another into one MP4, without re-encoding.
enum MP4Muxer {
    enum Failure: Error { case missingTrack, notStarted, stopped }

    private struct Track {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
    }

    /// `video` and `audio` may be the same file.
    static func mux(video: URL, audio: URL, to destination: URL) async throws {
        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        // The index goes to the front, which Photos and other players expect.
        writer.shouldOptimizeForNetworkUse = true
        var tracks = [
            try await track(.video, of: video, for: writer),
            try await track(.audio, of: audio, for: writer),
        ]
        guard writer.startWriting(), tracks.allSatisfy({ $0.reader.startReading() }) else {
            throw writer.error ?? tracks.lazy.compactMap(\.reader.error).first ?? Failure.notStarted
        }
        writer.startSession(atSourceTime: .zero)
        do {
            while !tracks.isEmpty {
                var isWaiting = true
                for (index, track) in tracks.enumerated().reversed() where track.input.isReadyForMoreMediaData {
                    isWaiting = false
                    if try !copySamples(of: track, to: writer) { tracks.remove(at: index) }
                }
                // The writer takes a bit of each track at a time, and is busy in between.
                if isWaiting {
                    guard writer.status == .writing else { throw writer.error ?? Failure.stopped }
                    try await Task.sleep(for: .milliseconds(2))
                }
                try Task.checkCancellation()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.stopped }
    }

    private static func track(
        _ type: AVMediaType, of file: URL, for writer: AVAssetWriter
    ) async throws -> Track {
        let asset = AVURLAsset(url: file)
        guard let source = try await asset.loadTracks(withMediaType: type).first,
            let format = try await source.load(.formatDescriptions).first
        else { throw Failure.missingTrack }
        let input = AVAssetWriterInput(mediaType: type, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        if type == .video { input.transform = try await source.load(.preferredTransform) }
        let output = AVAssetReaderTrackOutput(track: source, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        let reader = try AVAssetReader(asset: asset)
        guard reader.canAdd(output), writer.canAdd(input) else { throw Failure.notStarted }
        reader.add(output)
        writer.add(input)
        return Track(reader: reader, output: output, input: input)
    }

    /// Copies until the writer has enough of this track. Returns false at the end of the track.
    private static func copySamples(of track: Track, to writer: AVAssetWriter) throws -> Bool {
        while track.input.isReadyForMoreMediaData {
            guard let sample = track.output.copyNextSampleBuffer() else {
                // The same answer as at the end, so a damaged file would lose its last part unnoticed.
                if track.reader.status != .completed { throw track.reader.error ?? Failure.stopped }
                track.input.markAsFinished()
                return false
            }
            guard track.input.append(sample) else { throw writer.error ?? Failure.stopped }
        }
        return true
    }
}
