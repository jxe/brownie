import AVFoundation

/// Tracks a step's position within the rendered audio stream.
struct StepMarker {
    let sampleOffset: AVAudioFramePosition
    let stepIndex: Int
    let displayText: String
    /// The script step this came from. A countdown's numbers and pauses share one, so the
    /// lock screen can say "Countdown" through all of it.
    var unit: Int = 0
    /// The innermost repeat round, if any.
    var round: Meditation.Round? = nil
}

/// AVAudioEngine-based player that streams pre-rendered buffers.
class StreamingPlayer {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    let format: AVAudioFormat

    /// Cumulative frames scheduled so far.
    private(set) var scheduledFrames: AVAudioFramePosition = 0

    /// Step markers for mapping playback position to UI state.
    private(set) var stepMarkers: [StepMarker] = []

    /// Every scheduled buffer, parallel to `stepMarkers`, kept so a seek can schedule them again
    /// from any point. 16 kHz mono float is about 4 MB a minute.
    private var buffers: [AVAudioPCMBuffer] = []
    /// Whether the last buffer in `buffers` is the meditation's end.
    private(set) var hasFinalBuffer = false
    /// Where in the stream the player node's own sample time 0 is: a seek restarts the node there.
    private var baseFrame: AVAudioFramePosition = 0
    /// Bumped by each seek so completion callbacks of buffers dropped by it are ignored.
    private var scheduleGeneration = 0
    /// The marker now playing, kept current by buffer completions (which, unlike the position
    /// timer, also run while the app is in the background).
    private(set) var currentMarkerIndex = 0
    /// Called on the main queue when a new step starts playing, foreground or background.
    var onStepStarted: (() -> Void)?

    /// Total duration in seconds (updated as buffers are scheduled).
    var totalDuration: TimeInterval {
        Double(scheduledFrames) / format.sampleRate
    }

    /// Called when the last buffer finishes playing.
    var onPlaybackFinished: (() -> Void)?

    /// Called on the main queue ~10x/sec while playing with the current step marker and elapsed seconds.
    var onPositionUpdate: ((_ stepIndex: Int, _ displayText: String, _ elapsedSeconds: Int) -> Void)?

    private var positionTimer: Timer?
    private var isPlaying = false
    /// Serializes engine setup (which may run off the main thread) against stop().
    private let engineLock = NSLock()

    /// When false the position timer stays off even while audio plays, e.g. while the app is
    /// backgrounded and there is no UI to update. Re-enabling reports the position immediately.
    var isPositionTrackingEnabled = true {
        didSet {
            guard isPositionTrackingEnabled != oldValue else { return }
            updatePositionTracking()
            if isPositionTrackingEnabled && isPlaying { tickPosition() }
        }
    }

    init(format: AVAudioFormat) {
        self.format = format
    }

    // MARK: - Setup

    func setup() throws {
        engineLock.lock()
        defer { engineLock.unlock() }
        if !engine.attachedNodes.contains(playerNode) {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        }
        try engine.start()
    }

    // MARK: - Buffer Scheduling

    /// Schedule a buffer for sequential playback and record its step marker.
    func scheduleBuffer(_ buffer: AVAudioPCMBuffer, marker: StepMarker) {
        stepMarkers.append(marker)
        buffers.append(buffer)
        scheduledFrames += AVAudioFramePosition(buffer.frameLength)
        schedule(at: buffers.count - 1, isFinal: false)
    }

    /// Schedule the final buffer with a completion handler to detect end of playback.
    func scheduleFinalBuffer(_ buffer: AVAudioPCMBuffer, marker: StepMarker) {
        stepMarkers.append(marker)
        buffers.append(buffer)
        hasFinalBuffer = true
        scheduledFrames += AVAudioFramePosition(buffer.frameLength)
        schedule(at: buffers.count - 1, isFinal: true)
    }

    /// Hands buffer `index` to the node, from `fromFrame` within it. When it has played, the next
    /// step has started, or playback has finished if it was the last.
    private func schedule(at index: Int, isFinal: Bool, fromFrame: AVAudioFrameCount = 0) {
        let generation = scheduleGeneration
        var buffer = buffers[index]
        if fromFrame > 0, fromFrame < buffer.frameLength,
           let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength - fromFrame),
           let src = buffer.floatChannelData, let dst = tail.floatChannelData {
            tail.frameLength = buffer.frameLength - fromFrame
            for channel in 0..<Int(format.channelCount) {
                dst[channel].update(from: src[channel] + Int(fromFrame), count: Int(tail.frameLength))
            }
            buffer = tail
        }
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.scheduleGeneration == generation else { return }
                if isFinal {
                    self.onPlaybackFinished?()
                } else if index + 1 < self.stepMarkers.count {
                    self.currentMarkerIndex = index + 1
                    self.onStepStarted?()
                }
            }
        }
    }

    // MARK: - Seeking

    /// Restarts playback at `frame` in the stream, playing on if it was playing. Clamped to what
    /// has been rendered so far: while the rest is still being made, no closer than a second
    /// from its end, so the node never runs dry and loses its place.
    func seek(toFrame frame: AVAudioFramePosition) {
        guard !stepMarkers.isEmpty else { return }
        let limit = hasFinalBuffer
            ? scheduledFrames - 1
            : scheduledFrames - AVAudioFramePosition(format.sampleRate)
        let target = max(0, min(frame, limit))
        guard let index = markerIndex(at: target) else { return }
        scheduleGeneration += 1
        playerNode.stop()
        baseFrame = target
        currentMarkerIndex = index
        let offset = AVAudioFrameCount(target - stepMarkers[index].sampleOffset)
        for i in index..<buffers.count {
            schedule(at: i, isFinal: hasFinalBuffer && i == buffers.count - 1,
                     fromFrame: i == index ? offset : 0)
        }
        if isPlaying {
            playerNode.play()
        }
        tickPosition()
    }

    // MARK: - Playback Controls

    func play() {
        playerNode.play()
        isPlaying = true
        updatePositionTracking()
    }

    func pause() {
        playerNode.pause()
        engine.pause()
        isPlaying = false
        updatePositionTracking()
    }

    func resume() throws {
        try ensureRunning()
        playerNode.play()
        isPlaying = true
        updatePositionTracking()
    }

    /// Restart the audio engine if iOS stopped it (e.g. after interruption or long background pause).
    func ensureRunning() throws {
        if !engine.attachedNodes.contains(playerNode) {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        }
        if !engine.isRunning {
            try engine.start()
        }
    }

    func stop() {
        isPlaying = false
        updatePositionTracking()
        engineLock.lock()
        defer { engineLock.unlock() }
        playerNode.stop()
        engine.stop()
        engine.reset()
        // Re-attach for potential reuse
        if !engine.attachedNodes.contains(playerNode) {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        }
        scheduledFrames = 0
        stepMarkers = []
        buffers = []
        hasFinalBuffer = false
        baseFrame = 0
        currentMarkerIndex = 0
        scheduleGeneration += 1
        onPlaybackFinished = nil
        onPositionUpdate = nil
        onStepStarted = nil
    }

    // MARK: - Position Tracking Timer

    private func updatePositionTracking() {
        if isPlaying && isPositionTrackingEnabled {
            guard positionTimer == nil else { return }
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                self?.tickPosition()
            }
            // Let the system coalesce wakeups; the UI only shows whole seconds.
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            positionTimer = timer
        } else {
            positionTimer?.invalidate()
            positionTimer = nil
        }
    }

    private func tickPosition() {
        let position = currentPlaybackPosition() ?? baseFrame
        let elapsedSecs = Int(Double(position) / format.sampleRate)
        guard let marker = stepMarker(at: position) else { return }
        onPositionUpdate?(marker.stepIndex, marker.displayText, elapsedSecs)
    }

    // MARK: - Position Tracking

    /// Returns the current playback position in frames, or nil if not playing.
    func currentPlaybackPosition() -> AVAudioFramePosition? {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return nil
        }
        return baseFrame + max(playerTime.sampleTime, 0)
    }

    /// Index of the marker playing at `position` (the last one starting at or before it).
    func markerIndex(at position: AVAudioFramePosition) -> Int? {
        guard !stepMarkers.isEmpty else { return nil }
        var low = 0
        var high = stepMarkers.count - 1
        var result = 0
        while low <= high {
            let mid = (low + high) / 2
            if stepMarkers[mid].sampleOffset <= position {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    /// Returns current playback time in seconds.
    func currentTime() -> TimeInterval? {
        guard let frames = currentPlaybackPosition() else { return nil }
        return Double(frames) / format.sampleRate
    }

    /// Finds the step marker for a given frame position via binary search.
    func stepMarker(at position: AVAudioFramePosition) -> StepMarker? {
        markerIndex(at: position).map { stepMarkers[$0] }
    }
}
