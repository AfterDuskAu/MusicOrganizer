/// Songs put in the library's folder by hand, which have no mark of the app's to be remembered by: they
/// can't have a heart or go in a playlist.
public enum PutInByHand {
    /// Said when some of the songs picked are such songs, or all of them; nil when none is.
    public static func leftOut(of tracks: [Track]) -> String? {
        let byHand = tracks.filter { $0.trackId == nil }
        guard let first = byHand.first else { return nil }
        let put = "put in the library's folder by hand"
        if tracks.count == 1 { return "“\(first.title)” was \(put), so it can't have a heart or go in a playlist." }
        if byHand.count == tracks.count {
            return "These songs were \(put), so they can't have a heart or go in a playlist."
        }
        return byHand.count == 1
            ? "“\(first.title)” was left out: it was \(put), so it can't have a heart or go in a playlist."
            : "\(byHand.count) of these \(tracks.count) songs were left out: they were \(put), so they can't "
                + "have a heart or go in a playlist."
    }
}
