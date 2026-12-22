import AppKit

/// Subtle optional system audio cues for recording lifecycle events.
@MainActor
enum SoundFeedback {
    enum Cue {
        case start
        case stop
        case cancel
        case error
    }

    static func play(_ cue: Cue, enabled: Bool) {
        guard enabled else { return }
        let name: NSSound.Name
        switch cue {
        case .start: name = NSSound.Name("Tink")
        case .stop: name = NSSound.Name("Pop")
        case .cancel: name = NSSound.Name("Funk")
        case .error: name = NSSound.Name("Basso")
        }
        if let sound = NSSound(named: name) {
            sound.volume = 0.35
            sound.play()
        }
    }
}
