import ReplayKit

/// iOS's screen recorder runs this extension, in its own process, while the
/// user shares their screen in a Justiceland video call. It hands each frame
/// to the app over a Unix socket in the shared App Group container, where
/// flutter_webrtc (getDisplayMedia with deviceId "broadcast") turns them into
/// the video track the call sends in place of the camera.
///
/// The socket, its file name (rtc_SSFD) and the frame format are
/// flutter_webrtc's; this side follows the Jitsi Meet extension that
/// flutter_webrtc's own documentation points to.
private enum Constants {
    /// Must match RTCAppGroupIdentifier in Runner/Info.plist and both targets'
    /// entitlements.
    static let appGroupIdentifier = "group.com.justiceland.care"

    /// Started from Control Center rather than from a call, nobody is
    /// listening: give up after this many tries (100 ms apart).
    static let maxConnectAttempts = 100
}

class SampleHandler: RPBroadcastSampleHandler {

    private var clientConnection: SocketConnection?
    private var uploader: SampleUploader?
    private var frameCount = 0

    private var socketFilePath: String {
        let sharedContainer = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Constants.appGroupIdentifier)
        return sharedContainer?.appendingPathComponent("rtc_SSFD").path ?? ""
    }

    override init() {
        super.init()
        if let connection = SocketConnection(filePath: socketFilePath) {
            clientConnection = connection
            setupConnection()
            uploader = SampleUploader(connection: connection)
        }
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        frameCount = 0
        DarwinNotificationCenter.shared.postNotification(.broadcastStarted)
        openConnection()
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        DarwinNotificationCenter.shared.postNotification(.broadcastStopped)
        clientConnection?.close()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .video:
            // Every third frame (about 20 a second at most): a shared page
            // needs sharpness more than motion, and the extension has a tight
            // memory and CPU budget.
            frameCount += 1
            if frameCount % 3 == 0 {
                uploader?.send(sample: sampleBuffer)
            }
        default:
            break
        }
    }
}

private extension SampleHandler {

    func setupConnection() {
        clientConnection?.didClose = { [weak self] error in
            if let error = error {
                self?.finishBroadcastWithError(error)
            } else {
                // The app stopped sharing (or the call ended). An NSError gives
                // iOS a readable message to show.
                let stopped = NSError(
                    domain: RPRecordingErrorDomain,
                    code: 10001,
                    userInfo: [NSLocalizedDescriptionKey: "Screen sharing stopped"]
                )
                self?.finishBroadcastWithError(stopped)
            }
        }
    }

    func openConnection() {
        let queue = DispatchQueue(label: "com.justiceland.care.broadcast.connect")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var attempts = 0
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self = self else {
                timer.cancel()
                return
            }
            if self.clientConnection?.open() == true {
                timer.cancel()
                return
            }
            attempts += 1
            if attempts >= Constants.maxConnectAttempts {
                timer.cancel()
                let notInCall = NSError(
                    domain: RPRecordingErrorDomain,
                    code: 10002,
                    userInfo: [NSLocalizedDescriptionKey: "Start screen sharing from a Justiceland video call."]
                )
                self.finishBroadcastWithError(notInCall)
            }
        }
        timer.resume()
    }
}
