import Foundation
import Observation

/// One page of Discover's picks (What's New, Find, or Covers & Remixes): what was asked for,
/// how the asking is going, and what came back.
@MainActor
@Observable
public final class DiscoverPage {
    public typealias Ask = (
        _ seeds: [DiscoverSeed], _ count: Int, _ shuffle: String, _ token: String,
        _ exclude: [String]
    ) async throws -> DiscoverAnswer

    /// How many more songs Show More asks for.
    public static let moreStep = 25

    /// Names this page's askings in the engine's progress notes, each with a number of its own.
    public let name: String
    public private(set) var picks: [DiscoverPick] = []
    public private(set) var working = false
    /// The songs being asked for are shown as they're found, and some are here (2026-12-23:
    /// Covers & Remixes showed nothing for the half minute its searches take).
    public private(set) var arriving = false
    /// Asked again by itself (`renew`): the songs here stay until the new ones have come.
    public private(set) var renewing = false
    /// Radios asked for so far, and how many are expected to be needed.
    public private(set) var done = 0
    public private(set) var of = 0
    public private(set) var problem: String?
    /// Something the engine wants said about the picks ("Found 37 new songs, not 50…").
    public private(set) var note: String?
    /// The starting points as the engine took them (typed words come back as the genre
    /// or the artist they turned out to be).
    public private(set) var seeds: [DiscoverAnswer.Seed] = []
    /// False until the first request has been made.
    public private(set) var hasAsked = false
    /// Show More is asking for more.
    public private(set) var loadingMore = false
    /// Show More found nothing new: the radios have nothing more to give.
    public private(set) var noMore = false
    /// Why Show More didn't work, said under the songs already found (which stay).
    public private(set) var problemWithMore: String?
    /// The picks ticked for "Download Selected".
    public var selected = Set<String>()

    @ObservationIgnored public var ask: Ask?
    /// The day it is, as a test may say.
    @ObservationIgnored var today: () -> String = { LocalDay.of() }
    @ObservationIgnored var now: () -> Date = { Date() }
    /// How long after an asking that failed the page may ask again by itself. The service may be
    /// refusing us, and each visit to a page would be another question.
    static let quietAfterFailure: TimeInterval = 30 * 60
    @ObservationIgnored private var failedAt: Date?
    @ObservationIgnored private var last: (seeds: [DiscoverSeed], count: Int)?
    /// What the songs on the page were asked for as, and when. Nil until some have come.
    @ObservationIgnored private var asked: PicksAsked?
    /// How many are being asked for just now, and what's to be asked after them.
    @ObservationIgnored private var asking = 0
    @ObservationIgnored private var after: (seeds: [DiscoverSeed], count: Int)?
    /// The newest asking: an answer to one before it is dropped.
    @ObservationIgnored private var newest = NewestAsked()
    /// Goes up for "Different Songs": the engine starts from other songs of the owner's.
    @ObservationIgnored private var round = 0

    public init(named name: String) {
        self.name = name
    }

    /// Ask for picks. `different` starts from other songs than last time; without it the
    /// same request on the same day gives the same picks, at once.
    public func find(_ seeds: [DiscoverSeed], count: Int, different: Bool = false) {
        Task { await run(seeds, count: count, different: different) }
    }

    /// The same, waited for: true if picks came back (the guide asks this way, and
    /// carries on when they have).
    @discardableResult
    public func run(_ seeds: [DiscoverSeed], count: Int, different: Bool = false) async -> Bool {
        guard !working, !seeds.isEmpty, let ask else { return false }
        if different { round += 1 }
        let mine = start(seeds, count)
        hasAsked = true
        working = true
        problem = nil
        let day = today()
        do {
            let answer = try await ask(seeds, count, "\(day) \(round)", token(mine), [])
            guard newest.isNewest(mine) else { return false }
            working = false
            show(answer, PicksAsked(day: day, count: count))
            return true
        } catch {
            guard newest.isNewest(mine) else { return false }
            (working, after, failedAt) = (false, nil, now())
            if arriving {  // what was found before it stays, and isn't all there is
                (arriving, asked, problemWithMore) = (false, nil, error.localizedDescription)
            } else {
                problem = error.localizedDescription
            }
            return false
        }
    }

    /// The page is come to again: asked again, quietly, when what's here is from an earlier day,
    /// was asked for as fewer than `count`, or is only why the last asking failed. The songs here
    /// stay until the new ones come, and one that fails says nothing. Not with songs ticked, which
    /// would be lost, not before the page's own first asking, and not soon after one that failed.
    public func renew(_ seeds: [DiscoverSeed], count: Int) {
        guard hasAsked, !loadingMore, selected.isEmpty, let ask else { return }
        if working || renewing {
            // Fewer are on their way (Home's row asks for twenty): the rest are asked for after.
            if asking < count { after = (seeds, count) }
            return
        }
        if let failedAt, now().timeIntervalSince(failedAt) < Self.quietAfterFailure { return }
        let day = today()
        // Never fewer than the page held: Home's row doesn't shrink What's New.
        let count = max(count, asked?.count ?? 0)
        guard problem != nil || asked?.isOld(on: day, wanting: count) ?? true else { return }
        let mine = start(seeds, count)
        renewing = true
        Task {
            let answer = try? await ask(seeds, count, "\(day) \(round)", token(mine), [])
            guard newest.isNewest(mine) else { return }
            renewing = false
            if answer == nil { failedAt = now() }
            // Ticked meanwhile, or nothing at all came: what's here stays.
            guard let answer, selected.isEmpty, picks.isEmpty || !answer.picks.isEmpty else {
                after = nil
                return
            }
            problem = nil
            show(answer, PicksAsked(day: day, count: count))
        }
    }

    /// A new asking takes over from any before it.
    private func start(_ seeds: [DiscoverSeed], _ count: Int) -> Int {
        (last, asking, after) = ((seeds, count), count, nil)
        (renewing, loadingMore, arriving) = (false, false, false)
        (done, of) = (0, 0)
        return newest.next()
    }

    private func token(_ asking: Int) -> String { "\(name) \(asking)" }

    private func show(_ answer: DiscoverAnswer, _ asked: PicksAsked) {
        (self.asked, failedAt) = (asked, nil)
        picks = answer.picks
        (noMore, problemWithMore) = (false, nil)
        note = answer.note
        seeds = answer.seeds ?? []
        // Ticked while they were arriving: still ticked.
        selected = arriving ? selected.intersection(picks.map(\.id)) : []
        arriving = false
        if let next = after {
            after = nil
            renew(next.seeds, count: next.count)
        }
    }

    /// These songs aren't wanted: their cards go, ticked or not.
    public func remove(_ ids: [String]) {
        picks.removeAll { ids.contains($0.id) }
        selected.subtract(ids)
    }

    /// Back to how the page starts: another profile's library is in use now, and nothing still
    /// on its way for the last one is shown.
    public func reset() {
        newest.putAway()
        (picks, problem, note, seeds, hasAsked, selected, last) = ([], nil, nil, [], false, [], nil)
        (working, arriving, renewing, asked, after, failedAt) = (false, false, false, nil, nil, nil)
        (loadingMore, noMore, problemWithMore) = (false, false, nil)
        (done, of, round) = (0, 0, 0)
    }

    /// Show More: another 25 songs from the same starting points, none of them already
    /// on the page. Each time starts from other songs of the owner's, so the radios
    /// reach further.
    public func more() {
        guard !working, !loadingMore, let last, let ask else { return }
        let mine = newest.next()  // a quiet asking still out isn't wanted: it would take these away
        (loadingMore, renewing, after, noMore, problemWithMore) = (true, false, nil, false, nil)
        (done, of) = (0, 0)
        round += 1
        let shown = picks.map(\.videoId)
        Task {
            do {
                let answer = try await ask(
                    last.seeds, Self.moreStep, "\(today()) \(round)", token(mine), shown)
                guard newest.isNewest(mine) else { return }
                add(answer.picks)
                noMore = Set(picks.map(\.id)).subtracting(shown).isEmpty
                if !noMore { asked?.addedTo = true }
            } catch {
                guard newest.isNewest(mine) else { return }
                problemWithMore = error.localizedDescription
            }
            loadingMore = false
        }
    }

    /// The last request again (after it failed), or with other starting songs.
    public func again(different: Bool = false) {
        guard let last else { return }
        find(last.seeds, count: last.count, different: different)
    }

    /// The engine says how an asking is going, by its token, and may give what it has `found` since
    /// it last did. Only the owner's own askings show it: a quiet one changes nothing till its end.
    public func progress(_ token: String?, done: Int, of: Int, found: [DiscoverPick] = []) {
        guard working || loadingMore, token == self.token(newest.latest) else { return }
        (self.done, self.of) = (done, of)
        guard !found.isEmpty else { return }
        if working, !arriving {  // the first of them take the place of the last asking's
            (arriving, picks, note, selected) = (true, [], nil, [])
            (noMore, problemWithMore) = (false, nil)
        }
        add(found)
    }

    private func add(_ more: [DiscoverPick]) {
        var here = Set(picks.map(\.id))
        picks += more.filter { here.insert($0.id).inserted }
    }
}
