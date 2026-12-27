import Foundation

/// The owner's own sign-in to the music service, for downloads (2026-12-26, the owner: "Build
/// the sign-in", after a day of the service wanting to check this Mac isn't a bot). Any account
/// does; one with Premium gets songs at 256 kbps as well (`SongQuality`). What Settings →
/// Downloads says of it: the engine does the work (`account.connect`), and nothing here says
/// the service's name, the owner's rule.
public enum DownloadSignIn {
    /// What it's for and when it's used, and the one thing to know first.
    public static let note =
        "Downloads are made without an account until the service asks for one, to check this Mac "
        + "isn't a bot. Then they go on with yours, for six hours, instead of waiting. Songs at "
        + "256 kbps and your own playlists use it every time. The service can limit or close an "
        + "account that's used to download a lot, so use one you could do without."

    /// How it's read, and what the Mac may ask.
    public static let howItsRead =
        "Sign in to the music service in a browser on this Mac first. Bear Media reads that "
        + "browser's sign-in each time it's needed and keeps only which browser it is: nothing of "
        + "the sign-in is copied, kept or shared. Brave, Chrome and the like ask once for your "
        + "Mac's password to read it (their Safe Storage, in the Keychain): choose Always Allow, "
        + "so downloads aren't held up by the question. Safari needs Full Disk Access for Bear "
        + "Media (System Settings → Privacy & Security)."

    /// What the menu says until a browser is picked.
    public static let noneChosen = "Choose a Browser"

    /// The browser the menu stands at: the one in use, else the one the owner has picked, else
    /// none (""). Never the first of the list by itself: from 26 to 27 December it stood at
    /// Safari with nothing in use, and the owner took it that downloads were going through it.
    public static func shown(_ signIn: AccountStatus.MusicService, picked: String) -> String {
        if let inUse = signIn.browser { return inUse }
        return signIn.browsers.contains { $0.id == picked } ? picked : ""
    }

    /// Who's signed in, for the Accounts row and Settings → Downloads.
    public static func state(_ signIn: AccountStatus.MusicService?) -> String {
        guard let signIn else { return "" }
        guard signIn.signedIn, let browser = signIn.browserName else { return "Not signed in" }
        if signIn.works == false { return "Not working, from \(browser)" }
        return signIn.premium == true ? "Signed in with Premium, from \(browser)" : "Signed in, from \(browser)"
    }

    /// What the last check found, with `day` saying a date as the app does.
    public static func checked(
        _ signIn: AccountStatus.MusicService?, day: (Date) -> String
    ) -> String? {
        guard let signIn, signIn.signedIn, let when = engineDate(signIn.checkedAt) else { return nil }
        if signIn.works == false {
            return "Checked \(day(when)): downloads couldn't use it. See that "
                + "\(signIn.browserName ?? "the browser") is signed in to the music service, or try "
                + "another account, then check again."
        }
        switch signIn.premium {
        case true: return "Checked \(day(when)): songs at 128 and 256 kbps"
        // A check from before 26 December said no more than that Premium wasn't there.
        case false where signIn.works == nil: return "Checked \(day(when)): Premium not found"
        case false: return "Checked \(day(when)): songs at 128 kbps (no Premium)"
        default: return nil
        }
    }
}
