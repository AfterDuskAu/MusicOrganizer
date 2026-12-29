import Foundation

/// The app's terms of use and its privacy policy, in plain words (the owner, 2026-10-12:
/// "a basic terms and privacy policy that what this app is used for doesn't fall back to
/// the developer, any irresponsible use is solely on the user"). Shown in Settings →
/// General, and kept word for word in `docs/TERMS.md` and `docs/PRIVACY.md` (a test
/// holds the two together). The privacy policy says what the app really does: a change to
/// what leaves this computer is a change to these words too.
public enum Legal {
    public struct Part: Equatable, Sendable {
        public let heading: String
        public let text: String
    }

    /// The day these words were last changed.
    public static let dated = "30 December 2026"

    public static let terms: [Part] = [
        Part(
            heading: "What this app is",
            text: "Bear Media is a tool for finding, playing and keeping media on your own "
                + "computer. It doesn't host, sell or supply any music, video or film itself: "
                + "what it plays and downloads comes from services and plugins that other "
                + "people run."),
        Part(
            heading: "What you do with it is yours to answer for",
            text: "You choose what to search for, play, download, keep and share, and which "
                + "plugins to add. It's up to you to make sure you're allowed to: music, videos "
                + "and films belong to their owners, the law on copying them differs from "
                + "country to country, and the services the app reaches have terms of their "
                + "own, which you agree to keep. Any use of the app that breaks a law, someone's "
                + "rights or a service's terms is solely the responsibility of the person "
                + "using it, not of the app's developer."),
        Part(
            heading: "Plugins",
            text: "A plugin is made and run by someone else. The developer doesn't make, check "
                + "or answer for what a plugin lists, links to or plays. You decide which ones "
                + "to add, and you answer for what you use them for."),
        Part(
            heading: "No promises",
            text: "The app is given as it is, with no warranty of any kind. The developer "
                + "isn't liable for anything lost or damaged through using it (files, records, "
                + "time or money), or for what anyone does with it. Keep your own copies of "
                + "anything that matters to you."),
        Part(
            heading: "If you don't agree",
            text: "Don't use the app. Using it means you accept these terms."),
    ]

    public static let privacy: [Part] = [
        Part(
            heading: "What the developer collects",
            text: "Nothing. There's no account to make, nothing is measured or tracked, and "
                + "the app sends nothing to its developer."),
        Part(
            heading: "What stays on this computer",
            text: "Your library, playlists, favourites, play counts, listening time, what "
                + "you've watched, your settings and your sign-ins are kept on this computer: "
                + "in your library's folder, and in your own Library folder, where the app has a "
                + "folder in Application Support and its settings in Preferences. Pictures and "
                + "other things it can fetch again are kept for a while in Caches there, and a "
                + "log of what the app did in Logs. Deleting those deletes them. (Films and "
                + "videos you've downloaded are in your Movies folder.)"),
        Part(
            heading: "What leaves this computer",
            text: "Only what it takes to do what you ask, and to keep up with what you follow. "
                + "A search, a song or video played "
                + "or downloaded, lyrics and covers looked up, and a plugin's lists and films "
                + "are each asked of the service or plugin that has them, which sees what was "
                + "asked for and your internet address, as it would in a web browser. "
                + "While the app is open, or in the menu bar, your plugins are asked every few "
                + "hours about the series you follow or have watched, to find their new episodes, "
                + "and once a week what lists they have. "
                + "The names of the video files in your Movies folder are asked of your plugins "
                + "too, to find which film or series each one is, with its picture; never those "
                + "in its 18+ folder, those a camera or a screen recording named, or anything of "
                + "the files themselves. If you've given the app a TMDB key, TMDB is asked for "
                + "its own lists, pages and searches, and about the titles your plugins list and "
                + "those on your Watchlist: their language, their rating and the day they come "
                + "out. "
                + "A song whose lyrics nobody has timed may have a few of the words heard in "
                + "it searched for on the music service, to find which song they're from. A film "
                + "played or downloaded from a torrent is fetched from, and sent on to, other "
                + "people who have it, who can see your internet address, as with any torrent "
                + "program. When a film's ways to play are shown, or one is looked for because "
                + "you clicked to play it, the ids of its torrents are "
                + "sent to public trackers (servers that keep lists of who has a torrent), "
                + "which see them and your internet address, to ask how many people have each "
                + "one; nobody connects to this computer for it, and nothing is downloaded. "
                + "Playing or downloading one tells the same trackers too, to find the people "
                + "who have it, and while it's open they list this computer among them. They're "
                + "looked for in the table torrent programs share among themselves as well (the "
                + "DHT), so computers that don't have the film see its id and your internet "
                + "address too; the app stays in that table for up to half an hour after the "
                + "last film from a torrent is shut. "
                + "When a film or episode you've opened has no subtitles in your standard "
                + "language, those of your plugins that offer subtitles are told which film "
                + "or episode it is, as when they're asked for its ways to play, and never "
                + "the file's name, size or anything else of it; the subtitles shown are "
                + "fetched from where the plugin says they are, and aren't kept. "
                + "A web page whose address you paste on the URL page is read to find "
                + "the videos on it, and a video you download from it is fetched from that "
                + "site, which sees your internet address, as it would in a web browser. "
                + "A page you open in Bear Media's browser window is shown as in any web "
                + "browser, and a video you save from it is fetched from that site by the "
                + "window; the window keeps no history, cookies or sign-ins once it's shut. "
                + "If you connect Spotify or Last.fm, the app reads your playlists "
                + "and lists from them, and changes nothing there. A playlist you bring "
                + "across by its link (from Apple Music, SoundCloud, Deezer or the music "
                + "service) is read from that service, which sees your internet address. "
                + "If you bring a playlist across from the Music app on this Mac, the app "
                + "reads its songs' names from the Music app, on this Mac only, and changes "
                + "nothing there; your own playlists on the music service are read with "
                + "the sign-in already in your browser, which is used there and never "
                + "copied. A file or folder you choose to import from is only read. "
                + "If you choose a browser under Sign-In for Downloads, the music service is "
                + "given that sign-in when you check it, by your downloads when it asks who's "
                + "asking, and always for songs at 256 kbps, so it can tell those downloads are "
                + "your account's; "
                + "no one else is given it, and it isn't kept here. "
                + "If you click Update the Downloader, the newest version of the downloader "
                + "is asked for and fetched from the public site its makers publish it on, "
                + "which sees your internet address; it's never looked for by itself. "
                + "If you import from "
                + "Stremio, the app reads what Stremio on this Mac remembers of what you've "
                + "watched (on this Mac only; Stremio isn't changed, and its sign-in isn't "
                + "read), and asks your plugins for each title's details."),
        Part(
            heading: "Sync with your devices",
            text: "Off until you switch it on. Then a device you've paired with a code can "
                + "copy your library over your home network, and nothing is sent to the "
                + "internet for it. A video app you've paired also sends what you've watched "
                + "on it (your Watchlist, what you've watched, where you got to, the movies and "
                + "series you've given a heart or a thumbs down, and what you've taken out of "
                + "Continue Watching, New Episodes or Recently Watched), which is added to your "
                + "profile here, and is given the same of your profile's. What you take off "
                + "your Watchlist, mark as Not Watched or take a heart or a thumbs down off, on "
                + "one or here, is sent with it, with when, and is taken off on the others too, "
                + "unless it was put back there later; and it can copy its downloaded films into your "
                + "Movies folder. With films shared, it can copy the films in your Movies folder "
                + "too, and is told which film or series each one is, when this Mac knows. It "
                + "tells this Mac which films are downloaded on it (their names, "
                + "sizes and posters), so that you can ask for one here; all of it over your home "
                + "network only. If you've given "
                + "Bear Media your TMDB key, a device you've paired is given it too, over your "
                + "home network, so its own TMDB features use your key. The code Add a "
                + "Device shows pairs a phone player, or one account of a video app, with the "
                + "profile that's open here. A video app set up by it with every profile is told "
                + "each profile's name, whether it's a child's and the ratings a child's may see, "
                + "so that it makes an account for "
                + "each, and is given your plugins' names and addresses, with the set-up an "
                + "address holds, which can include a key of yours; never a plugin for adults "
                + "only. It's told nothing else of a profile: not its library or its sign-ins; "
                + "each account's watching then syncs as any paired device's does. A video app "
                + "you've paired is also given your plugins' names and addresses each time it "
                + "syncs, the same way, so it can keep its plugins in step with yours, with a "
                + "code for each profile here from which nothing about it can be read, and is "
                + "told whether its own profile here is a child's, with the ratings it may see "
                + "and when they were last changed, so that a change made here applies there "
                + "too. While it's switched on, this Mac tells your home network its name, so that "
                + "your devices can find it, and a device there that isn't paired is told the "
                + "library's name, and nothing else of it. With "
                + "Settings → Sync's menu bar switch on, closing Bear Media leaves it in the menu "
                + "bar, where it goes on syncing in the same way until you quit it from there. "
                + "With the switch under it on as well, it starts there by itself when you log in "
                + "to your Mac, its window closed, and syncs from then on."),
        Part(
            heading: "Other people's services",
            text: "Every service and plugin the app reaches has a privacy policy of its own, "
                + "and what it does with a request is up to it, not to this app."),
    ]

    /// The words as a Markdown page, for the file kept in `docs/`.
    public static func page(_ title: String, _ parts: [Part]) -> String {
        var lines = ["# \(title)", "", "Bear Media. Last changed \(dated).", ""]
        for part in parts {
            lines += ["## \(part.heading)", "", part.text, ""]
        }
        return lines.joined(separator: "\n")
    }
}
