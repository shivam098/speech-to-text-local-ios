import ActivityKit
import DictationStatusKit
import Foundation

/// The flow session's Live Activity (Lock Screen and Dynamic Island): shown while a session is on, so the control and
/// the Action button can record with the iPhone locked or another app open. iOS stops an audio-recording intent that
/// records without one. Its state is the session as the control sees it.
struct DictationActivityAttributes: ActivityAttributes {
    typealias ContentState = DictationStatus
}

enum DictationControlKind {
    /// The "Dictation session" control (Control Center, the Lock Screen, the Action button).
    static let session = "com.speechtotextlocal.app.control.session"
}
