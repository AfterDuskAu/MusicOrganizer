/// Settings → Player's "Clearer voices" (2026-12-23, the same in every app): in a film with surround
/// sound, the voices have a channel of their own, the centre, and mixed down to two speakers as it
/// comes they're no louder than the rest. On, the centre is lifted against it.
///
/// Measured with made-up sound: the voices 4.3 dB louder than in the plain mix, and the rest 2.2 dB
/// quieter. The parts add up to one, so it can't clip.
public enum ClearerVoices {
    public static let key = "clearerVoices"

    /// What the film player (mpv) is told for sound with this many channels; nil to leave it be. Only
    /// for five or more: on two there's no centre, and it would only make everything quieter. A
    /// channel the film hasn't got (sides in one layout, backs in another) is left out by the filter.
    public static func filter(on: Bool, channels: Int) -> String? {
        guard on, channels >= 5 else { return nil }
        return "lavfi=[pan=stereo"
            + "|FL=0.32*FL+0.48*FC+0.10*SL+0.10*BL"
            + "|FR=0.32*FR+0.48*FC+0.10*SR+0.10*BR]"
    }
}
