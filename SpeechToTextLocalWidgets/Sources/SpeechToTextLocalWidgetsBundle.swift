import SwiftUI
import WidgetKit

/// The app's widget extension: the "Dictation session" control and the session's Live Activity.
@main
struct SpeechToTextLocalWidgetsBundle: WidgetBundle {
    var body: some Widget {
        DictationSessionControl()
        DictationLiveActivityWidget()
    }
}
