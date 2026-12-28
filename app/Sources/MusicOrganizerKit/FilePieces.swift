/// A whole file fetched a piece at a time by a page in the browser window.
public enum FilePieces {
    /// The next piece to ask for, or nil once it's all here. `at`: how much is here; `came`: how much of
    /// that the last piece was. `whole`: the file's size, which a page often isn't let see: then a whole
    /// file (`alone`) is asked on until there's no more, and one of a stream's many small parts only
    /// after a piece that came as big as it was asked for.
    public static func next(at: Int, came: Int, piece: Int, whole: Int?, alone: Bool) -> ClosedRange<Int>? {
        guard let whole else { return alone || came >= piece ? at...(at + piece - 1) : nil }
        return at < whole ? at...(min(at + piece, whole) - 1) : nil
    }

    /// Asked for what comes after a piece, the site refused: is that the file's end? With its size not
    /// known, yes after a piece shorter than it was asked for: the only one, or shorter than the first
    /// (a site may send less at a time than it's asked for, all the way through). After any other, only the
    /// site saying there's nothing there (a 416) is.
    public static func isTheEnd(at: Int, came: Int, first: Int, piece: Int, whole: Int?) -> Bool {
        whole == nil && came < piece && (at == first || came < first)
    }
}
