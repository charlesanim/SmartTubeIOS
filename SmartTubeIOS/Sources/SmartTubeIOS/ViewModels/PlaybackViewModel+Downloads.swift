import AVFoundation
import SmartTubeIOSCore

#if canImport(UIKit)
import UIKit
#endif

private let playerLog = CrashlyticsLogger(category: "Player")

// MARK: - Downloaded videos

extension PlaybackViewModel {
    /// Whether `video` is a downloaded file, but was last opened as a stream.
    func isStreaming(_ video: Video) -> Bool {
        video.isDownloaded && currentVideo?.localFileURL != video.localFileURL
    }

    /// Plays a downloaded video from its file, without the network. Returns false if the file is gone.
    func playDownload(_ video: Video, from fileURL: URL) async -> Bool {
        guard DownloadStore.shared.destinationURL(for: video.id).path == fileURL.path,
            FileManager.default.fileExists(atPath: fileURL.path)
        else {
            playerLog.notice("[download] file missing, streaming instead: \(fileURL.lastPathComponent)")
            return false
        }
        await loadSavedPosition(for: video)
        guard !Task.isCancelled else { return true }

        // Finding this video's segments needs the network. Those of the previous one would be skipped.
        sponsorBlockManager.reset()
        let item = AVPlayerItem(url: fileURL)
        item.audioTimePitchAlgorithm = .spectral
        duration = video.duration ?? 0
        // YouTube's suggestions need the network. Without this, autoplay would go on with those of
        // the previous video.
        relatedVideos = []
        hasNext = false
        player.replaceCurrentItem(with: item)
        observeDownload(item)
        player.rate = Float(settings.playbackSpeed)
        isPlaying = true
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = true
        updateNowPlayingInfo()
        #endif
        playerLog.notice("[download] playing \(fileURL.lastPathComponent)")
        return true
    }

    private func observeDownload(_ item: AVPlayerItem) {
        itemObserverTask?.cancel()
        itemObserverTask = Task { [weak self] in
            for await status in item.statusStream {
                guard let self, !Task.isCancelled else { return }
                switch status {
                case .readyToPlay:
                    if item.duration.seconds > 0 { self.duration = item.duration.seconds }
                    if let position = self.savedPositionToRestore {
                        self.savedPositionToRestore = nil
                        self.seek(to: position)
                    }
                    self.loadAudioTracks(from: item)
                    self.isLoading = false
                    #if canImport(UIKit)
                    self.updateNowPlayingInfo()
                    #endif
                case .failed:
                    playerLog.error("[download] can't play the file: \(String(describing: item.error))")
                    self.isLoading = false
                    self.error = item.error
                default:
                    break
                }
            }
        }
        endObserverTask?.cancel()
        endObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            {
                guard let self, !Task.isCancelled else { return }
                self.handlePlaybackEnd()
            }
        }
        // It watches the previous item.
        stallObserverTask?.cancel()
        stallObserverTask = nil
    }
}
