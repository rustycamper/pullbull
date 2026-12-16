import Foundation
import Testing
@testable import PullBullKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func pr(
    _ n: Int, author: String = "alice", ci: CIState = .none, comments: Int = 0,
    lastCommenter: String? = nil, reviews: [Review] = [], requests: [Reviewer] = [],
    draft: Bool = false, updated: Date = now, mergeable: Mergeable? = nil,
    headCommitDate: Date? = nil, requestedAt: [String: Date] = [:], dismissals: [ReviewDismissal] = []
) -> PullRequest {
    PullRequest(
        key: PRKey(repo: "r", number: n), title: "t\(n)", url: URL(string: "https://x/\(n)")!,
        author: author, authorAvatarURL: nil, state: .open, isDraft: draft,
        createdAt: now, updatedAt: updated, closedAt: nil, headRef: "h", baseRef: "main", ci: ci,
        headCommitDate: headCommitDate, commentCount: comments, lastCommentAuthor: lastCommenter,
        latestReviews: reviews, reviewRequests: requests, mergeable: mergeable, reviewRequestTimes: requestedAt,
        reviewDismissals: dismissals)
}

private func snap(review: [PullRequest] = [], mine: [PullRequest] = [], at: Date = now) -> Snapshot {
    Snapshot(
        fetchedAt: at,
        org: OrgContext(org: "o", viewer: "me", members: [], myTeams: [], repos: []),
        reviewCandidates: review, mine: mine, team: [], recentlyClosed: [], boardIssues: [])
}

private func events(
    _ old: Snapshot?, _ new: Snapshot, toggles: NotificationToggles = .init(), mergedHere: Set<PRKey> = [],
    readiedHere: Set<PRKey> = [], myTeams: Set<String> = []
) -> [PREvent] {
    ChangeDetector.events(
        old: old, new: new, me: "me", myTeams: myTeams, toggles: toggles, mergedHere: mergedHere,
        readiedHere: readiedHere)
}

@Suite struct ChangeDetectorTests {
    @Test func ownReviewRaisesNothing() {
        let old = snap(mine: [pr(1, author: "me")], at: now.addingTimeInterval(-60))
        let approved = Review(author: "Me", state: .approved, submittedAt: now, commitOid: "abc")
        let changes = Review(author: "me", state: .changesRequested, submittedAt: now, commitOid: "abc")
        #expect(events(old, snap(mine: [pr(1, author: "me", reviews: [approved])])).isEmpty)
        #expect(events(old, snap(mine: [pr(1, author: "me", reviews: [changes])])).isEmpty)
    }

    @Test func firstLoadSilent() {
        let s = snap(review: [pr(1, requests: [.user("me")])], mine: [pr(2, author: "me", ci: .failure)])
        #expect(events(nil, s).isEmpty)
    }

    @Test func reviewRequestedOnce() {
        let empty = snap()
        let s = snap(review: [pr(1, requests: [.user("me")])])
        let first = events(empty, s)
        #expect(first.map(\.kind) == [.reviewRequested])
        #expect(first.first?.actor == "alice")
        #expect(events(s, s).isEmpty)
    }

    @Test func aNewReasonForAPRStillNeedingReviewDoesNotNotifyAgain() {
        let commented = Review(author: "me", state: .commented, submittedAt: now.addingTimeInterval(-60))
        let teamRequested = snap(review: [pr(1, requests: [.team(slug: "core", name: "core")])])
        let reRequested = snap(review: [pr(1, reviews: [commented], requests: [.user("me"), .team(slug: "core", name: "core")])])
        let e = ChangeDetector.events(
            old: teamRequested, new: reRequested, me: "me", myTeams: ["core"], toggles: .init())
        #expect(e.isEmpty)
    }

    // MARK: A PR that comes back

    @Test func aReopenedPRWithAnOldRequestDoesNotNotifyAgain() {
        // Closed, then reopened: absent from the previous poll, requested from me three hours ago.
        let back = pr(1, requests: [.user("me")], requestedAt: ["me": now.addingTimeInterval(-3 * 3600)])
        #expect(events(snap(at: now.addingTimeInterval(-60)), snap(review: [back])).isEmpty)
    }

    @Test func aRequestMadeSinceTheLastPollNotifies() {
        let requested = pr(1, requests: [.user("ME")], requestedAt: ["me": now.addingTimeInterval(-30)])
        #expect(events(snap(at: now.addingTimeInterval(-60)), snap(review: [requested])).map(\.kind) == [.reviewRequested])
    }

    @Test func aRequestTheSearchShowsLateStillNotifies() {
        // Made five minutes before the last poll, which the search index hadn't caught up with.
        let lagged = pr(1, requests: [.user("me")], requestedAt: ["me": now.addingTimeInterval(-360)])
        #expect(events(snap(at: now.addingTimeInterval(-60)), snap(review: [lagged])).map(\.kind) == [.reviewRequested])
    }

    @Test func aRequestOfUnknownTimeStillNotifies() {
        #expect(events(snap(at: now.addingTimeInterval(-60)), snap(review: [pr(1, requests: [.user("me")])])).count == 1)
    }

    @Test func anOldTeamRequestThatComesBackDoesNotNotify() {
        let team = Reviewer.team(slug: "Core", name: "Core")
        let old = pr(1, requests: [team], requestedAt: ["team:core": now.addingTimeInterval(-3600)])
        let fresh = pr(2, requests: [team], requestedAt: ["team:core": now.addingTimeInterval(-10)])
        let e = ChangeDetector.events(
            old: snap(at: now.addingTimeInterval(-60)), new: snap(review: [old, fresh]), me: "me", myTeams: ["core"],
            toggles: .init())
        #expect(e.map(\.pr.key.number) == [2])
    }

    @Test func newCommitsSinceMyReviewDoNotNotify() {
        let reviewed = Review(author: "me", state: .approved, submittedAt: now.addingTimeInterval(-7200))
        let before = pr(1, reviews: [reviewed], headCommitDate: now.addingTimeInterval(-9000))
        let after = pr(1, reviews: [reviewed], headCommitDate: now.addingTimeInterval(-20))
        #expect(events(snap(review: [before], at: now.addingTimeInterval(-60)), snap(review: [after])).isEmpty)
    }

    @Test func theWindowEndsTenMinutesBeforeTheLastPoll() {
        let lastPoll = now.addingTimeInterval(-60)
        let at = { (seconds: TimeInterval) in
            pr(1, requests: [.user("me")], requestedAt: ["me": lastPoll.addingTimeInterval(-seconds)])
        }
        #expect(events(snap(at: lastPoll), snap(review: [at(599)])).count == 1)
        #expect(events(snap(at: lastPoll), snap(review: [at(601)])).isEmpty)
    }

    @Test func aCapitalisedLoginFindsItsRequestTime() {
        let back = pr(1, requests: [.user("pbojkov")], requestedAt: ["pbojkov": now.addingTimeInterval(-3600)])
        let e = ChangeDetector.events(
            old: snap(at: now.addingTimeInterval(-60)), new: snap(review: [back]), me: "PBojkov", myTeams: [],
            toggles: .init())
        #expect(e.isEmpty)
    }

    @Test func anOldReRequestThatComesBackDoesNotNotify() {
        let commented = Review(author: "me", state: .commented, submittedAt: now.addingTimeInterval(-7200))
        let back = pr(1, reviews: [commented], requests: [.user("me")], requestedAt: ["me": now.addingTimeInterval(-3600)])
        #expect(events(snap(at: now.addingTimeInterval(-60)), snap(review: [back])).isEmpty)
    }

    @Test func aNewTeamRequestOnAPRThatComesBackNotifiesBesideAnOldDirectOne() {
        let team = Reviewer.team(slug: "core", name: "Core")
        let back = pr(1, requests: [.user("me"), team], requestedAt: [
            "me": now.addingTimeInterval(-3600), "team:core": now.addingTimeInterval(-10),
        ])
        let e = ChangeDetector.events(
            old: snap(at: now.addingTimeInterval(-60)), new: snap(review: [back]), me: "me", myTeams: ["Core"],
            toggles: .init())
        #expect(e.count == 1)
    }

    @Test func aRemovedTeamRequestDoesNotMakeAnOldOneNew() {
        // The team was asked, then taken off: its newer time no longer stands for a pending request.
        let back = pr(1, requests: [.user("me")], requestedAt: [
            "me": now.addingTimeInterval(-3600), "team:core": now.addingTimeInterval(-10),
        ])
        let e = ChangeDetector.events(
            old: snap(at: now.addingTimeInterval(-60)), new: snap(review: [back]), me: "me", myTeams: ["core"],
            toggles: .init())
        #expect(e.isEmpty)
    }

    @Test func aPRSeenLastPollWithoutAReasonNotifiesWhateverItsTimes() {
        // On the list without needing me (approved), then re-requested: a change seen live, so it counts
        // even though the request's time is older than the window.
        let reviewed = Review(author: "me", state: .approved, submittedAt: now.addingTimeInterval(-7200))
        let before = pr(1, reviews: [reviewed])
        let after = pr(1, reviews: [reviewed], requests: [.user("me")], requestedAt: ["me": now.addingTimeInterval(-3600)])
        #expect(events(snap(review: [before], at: now.addingTimeInterval(-60)), snap(review: [after])).count == 1)
    }

    @Test func approvalFires() {
        let old = snap(mine: [pr(1, author: "me")])
        let review = Review(author: "bob", state: .approved, submittedAt: now)
        let new = snap(mine: [pr(1, author: "me", reviews: [review])])
        let e = events(old, new)
        #expect(e.map(\.kind) == [.approved])
        #expect(e.first?.actor == "bob")
        #expect(events(new, new).isEmpty)
    }

    @Test func changesRequestedFires() {
        let old = snap(mine: [pr(1, author: "me")])
        let review = Review(author: "bob", state: .changesRequested, submittedAt: now)
        let e = events(old, snap(mine: [pr(1, author: "me", reviews: [review])]))
        #expect(e.map(\.kind) == [.changesRequested])
    }

    @Test func ownCommentSilent() {
        let old = snap(mine: [pr(1, author: "me", comments: 1)])
        let own = snap(mine: [pr(1, author: "me", comments: 2, lastCommenter: "ME")])
        #expect(events(old, own).isEmpty)
        let other = snap(mine: [pr(1, author: "me", comments: 2, lastCommenter: "bob")])
        let e = events(old, other)
        #expect(e.map(\.kind) == [.newComment])
        #expect(e.first?.actor == "bob")
    }

    /// A comment PullBull posted comes back in the next poll as the viewer's own: no notification, on a
    /// PR or an issue.
    @Test func ownCommentDoesNotNotify() {
        let reviewed = [Review(author: "me", state: .commented, submittedAt: now.addingTimeInterval(-60))]
        let old = snap(
            review: [pr(1, comments: 2, lastCommenter: "alice", reviews: reviewed)],
            mine: [pr(2, author: "me", comments: 0)])
        let new = snap(
            review: [pr(1, comments: 3, lastCommenter: "me", reviews: reviewed)],
            mine: [pr(2, author: "me", comments: 1, lastCommenter: "me")])
        var toggles = NotificationToggles()
        toggles.commentAfterMyReview = true
        let kinds = events(old, new, toggles: toggles).map(\.kind)
        #expect(!kinds.contains(.newComment) && !kinds.contains(.commentAfterMyReview))
        let before = issueSnap(0, assigned: [commented(1, comments: 1)], created: [commented(2, comments: 0)])
        let after = issueSnap(
            120, assigned: [commented(1, comments: 2, by: "devon")], created: [commented(2, comments: 1, by: "Devon")])
        var issueToggles = NotificationToggles()
        issueToggles.createdIssueComment = true
        let issueEvents = ChangeDetector.issueEvents(old: before, new: after, me: "devon", toggles: issueToggles)
        #expect(!issueEvents.contains { $0.kind == .comment })
    }

    @Test func ciFailureTransitionOnly() {
        let passing = snap(mine: [pr(1, author: "me", ci: .success)])
        let failing = snap(mine: [pr(1, author: "me", ci: .failure)])
        let e = events(passing, failing)
        #expect(e.map(\.kind) == [.ciFailed])
        #expect(e.first?.actor == nil)
        #expect(events(failing, failing).isEmpty)
    }

    @Test func newPRInMineIsSilent() {
        let review = Review(author: "bob", state: .approved, submittedAt: now)
        let new = snap(mine: [pr(1, author: "me", ci: .failure, comments: 3, lastCommenter: "bob", reviews: [review])])
        #expect(events(snap(), new).isEmpty)
    }

    @Test func toggleOffSuppresses() {
        let old = snap(mine: [pr(1, author: "me", ci: .success)])
        let new = snap(review: [pr(2, requests: [.user("me")])], mine: [pr(1, author: "me", ci: .failure)])
        #expect(events(old, new).map(\.kind) == [.reviewRequested, .ciFailed])
        var t = NotificationToggles()
        t.ciFailed = false
        #expect(events(old, new, toggles: t).map(\.kind) == [.reviewRequested])
        t.reviewRequested = false
        #expect(events(old, new, toggles: t).isEmpty)
    }

    @Test func reviewRequestRespectsReviewFilters() {
        let old = now.addingTimeInterval(-90 * 86_400)
        let s = snap(review: [
            pr(1, requests: [.user("me")], draft: true),
            pr(2, requests: [.user("me")], updated: old),
            pr(3, requests: [.user("me")]),
        ])
        var settings = AppSettings()
        settings.hideDrafts = true
        settings.hideOlderThanTwoMonths = true
        let filtered = ChangeDetector.events(
            old: snap(), new: s, me: "me", myTeams: [], toggles: .init(),
            filters: ReviewFilters(settings), now: now)
        #expect(filtered.map(\.pr.key.number) == [3])
        #expect(events(snap(), s).map(\.pr.key.number) == [1, 2, 3])
    }
}

private func mine(_ state: ReviewState, author: String = "me") -> Review {
    Review(author: author, state: state, submittedAt: now.addingTimeInterval(-7200))
}

private func dismissedBy(_ actor: String?, ago: TimeInterval = 30, of author: String = "me") -> ReviewDismissal {
    ReviewDismissal(reviewAuthor: author, actor: actor, at: now.addingTimeInterval(-ago))
}

@Suite struct ReviewDismissedTests {
    private let before = now.addingTimeInterval(-60)

    @Test func aDismissedApprovalNotifiesWithWhoDismissedIt() {
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado")])])
        let e = events(old, new)
        #expect(e.map(\.kind) == [.reviewDismissed])
        #expect(e.first?.actor == "rado")
    }

    @Test func dismissedRequestedChangesNotify() {
        let old = snap(review: [pr(1, reviews: [mine(.changesRequested)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado")])])
        #expect(events(old, new).map(\.kind) == [.reviewDismissed])
    }

    @Test func aReviewAlreadyDismissedStaysSilent() {
        let dismissed = pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado", ago: 3600)])
        #expect(events(snap(review: [dismissed], at: before), snap(review: [dismissed])).isEmpty)
    }

    @Test func someoneElsesDismissedReviewStaysSilent() {
        let old = snap(review: [pr(1, reviews: [mine(.approved), mine(.approved, author: "bob")])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.approved), mine(.dismissed, author: "bob")],
                                   dismissals: [dismissedBy("rado", of: "bob")])])
        #expect(events(old, new).isEmpty)
    }

    @Test func aDismissalOfMyOwnStaysSilent() {
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("ME")])])
        #expect(events(old, new).isEmpty)
    }

    @Test func anUnknownDismisserStillNotifies() {
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let e = events(old, snap(review: [pr(1, reviews: [mine(.dismissed)])]))
        #expect(e.map(\.kind) == [.reviewDismissed])
        #expect(e.first?.actor == nil)
    }

    @Test func theDismissalSaysItInsteadOfAReviewRequest() {
        // Dismissed and re-requested in one go: one banner, the dismissal.
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], requests: [.user("me")],
                                   requestedAt: ["me": now.addingTimeInterval(-20)], dismissals: [dismissedBy("rado")])])
        #expect(events(old, new).map(\.kind) == [.reviewDismissed])
        var off = NotificationToggles()
        off.reviewDismissed = false
        #expect(events(old, new, toggles: off).map(\.kind) == [.reviewRequested])
    }

    @Test func theToggleSilencesIt() {
        var off = NotificationToggles()
        off.reviewDismissed = false
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado")])])
        #expect(events(old, new, toggles: off).isEmpty)
    }

    @Test func aPRBackOnTheListNotifiesOnlyForADismissalSinceThePoll() {
        // Missing from the previous poll's search: the dismissal's time decides.
        let recent = pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado", ago: 30)])
        #expect(events(snap(at: before), snap(review: [recent])).map(\.kind) == [.reviewDismissed])
        let lagged = pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado", ago: 599)])
        #expect(events(snap(at: before), snap(review: [lagged])).map(\.kind) == [.reviewDismissed])
        let old = pr(1, reviews: [mine(.dismissed)], dismissals: [dismissedBy("rado", ago: 3 * 3600)])
        #expect(events(snap(at: before), snap(review: [old])).isEmpty)
        let unknown = pr(1, reviews: [mine(.dismissed)])
        #expect(events(snap(at: before), snap(review: [unknown])).isEmpty)
    }

    @Test func theNewestDismissalOfMyReviewNamesTheActor() {
        let old = snap(review: [pr(1, reviews: [mine(.approved)])], at: before)
        let new = snap(review: [pr(1, reviews: [mine(.dismissed)], dismissals: [
            dismissedBy("anna", ago: 5000), dismissedBy("rado", ago: 30), dismissedBy("zed", ago: 10, of: "bob"),
        ])])
        #expect(events(old, new).first?.actor == "rado")
    }
}

private func merged(
    _ n: Int, author: String = "me", by: String? = "anna", state: PRState = .merged, closed: Date = now
) -> PullRequest {
    PullRequest(
        key: PRKey(repo: "r", number: n), title: "t\(n)", url: URL(string: "https://x/\(n)")!,
        author: author, authorAvatarURL: nil, state: state, isDraft: false,
        createdAt: now, updatedAt: closed, closedAt: closed, headRef: "h", baseRef: "main", ci: .success,
        headCommitDate: nil, commentCount: 0, lastCommentAuthor: nil,
        latestReviews: [], reviewRequests: [], mergedBy: by)
}

private func poll(
    _ offset: TimeInterval, mine: [PullRequest] = [], closed: [PullRequest] = []
) -> Snapshot {
    Snapshot(
        fetchedAt: now.addingTimeInterval(offset),
        org: OrgContext(org: "o", viewer: "me", members: [], myTeams: [], repos: []),
        reviewCandidates: [], mine: mine, team: [], recentlyClosed: closed, boardIssues: [])
}

@Suite struct MergedChangeDetectorTests {
    @Test func openThenMergedNotifiesOnce() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let done = poll(120, closed: [merged(1, closed: now.addingTimeInterval(60))])
        let e = events(open, done)
        #expect(e.map(\.kind) == [.merged])
        #expect(e.first?.actor == "anna")
        #expect(e.first?.pr.state == .merged)
        #expect(events(done, poll(240, closed: done.recentlyClosed)).isEmpty)
    }

    @Test func firstLoadIsSilent() {
        #expect(events(nil, poll(120, closed: [merged(1, closed: now.addingTimeInterval(60))])).isEmpty)
    }

    @Test func alreadyMergedInTheBaselineIsSilent() {
        let pr = merged(1, closed: now.addingTimeInterval(-60))
        #expect(events(poll(0, closed: [pr]), poll(120, closed: [pr])).isEmpty)
    }

    // GitHub reports no difference between auto-merge and a merge by hand, so a merge of my own in the
    // browser notifies too.
    @Test func mergeOfMyOwnHandElsewhereNotifies() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let e = events(open, poll(120, closed: [merged(1, by: "ME", closed: now.addingTimeInterval(60))]))
        #expect(e.map(\.kind) == [.merged])
        #expect(e.first?.actor == "ME")
    }

    // `mergedBy` is whoever set auto-merge, so it reads as me though I was away.
    @Test func ownPRAutoMergedWhileAwayNotifies() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let done = poll(120, closed: [merged(1, by: "me", closed: now.addingTimeInterval(60))])
        #expect(events(open, done, mergedHere: [PRKey(repo: "r", number: 2)]).map(\.kind) == [.merged])
    }

    @Test func aMergeFromPullBullStaysSilent() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let done = poll(120, closed: [merged(1, by: "me", closed: now.addingTimeInterval(60))])
        #expect(events(open, done, mergedHere: [PRKey(repo: "r", number: 1)]).isEmpty)
    }

    @Test func aTeammatesPRStaysSilent() {
        let open = poll(0, mine: [pr(1, author: "bob")])
        let done = poll(120, closed: [merged(1, author: "bob", by: "me", closed: now.addingTimeInterval(60))])
        #expect(events(open, done).isEmpty)
    }

    @Test func unknownMergerStillNotifies() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let e = events(open, poll(120, closed: [merged(1, by: nil, closed: now.addingTimeInterval(60))]))
        #expect(e.map(\.kind) == [.merged])
        #expect(e.first?.actor == nil)
    }

    @Test func closedWithoutMergeIsSilent() {
        let open = poll(0, mine: [pr(1, author: "me")])
        #expect(events(open, poll(120, closed: [merged(1, by: nil, state: .closed)])).isEmpty)
    }

    @Test func someoneElsesPRIsSilent() {
        let open = poll(0, mine: [pr(1, author: "bob")])
        #expect(events(open, poll(120, closed: [merged(1, author: "bob", closed: now.addingTimeInterval(60))])).isEmpty)
    }

    @Test func toggleOffSuppresses() {
        var t = NotificationToggles()
        t.merged = false
        let open = poll(0, mine: [pr(1, author: "me")])
        #expect(events(open, poll(120, closed: [merged(1, closed: now.addingTimeInterval(60))]), toggles: t).isEmpty)
    }

    /// The open search can drop a PR a poll before the closed search returns it.
    @Test func lateClosedSearchStillNotifiesARecentMerge() {
        let gap = poll(0)
        let e = events(gap, poll(120, closed: [merged(1, closed: now.addingTimeInterval(-ChangeDetector.mergeLag))]))
        #expect(e.map(\.kind) == [.merged])
    }

    /// A merge older than the previous poll that reappears (a closed search that briefly dropped it,
    /// or a scope that now includes its repo) was never seen happen.
    @Test func oldMergeReappearingIsSilent() {
        let old = merged(1, closed: now.addingTimeInterval(-ChangeDetector.mergeLag - 1))
        #expect(events(poll(0), poll(120, closed: [old])).isEmpty)
    }

    @Test func duplicateNodesNotifyOnce() {
        let open = poll(0, mine: [pr(1, author: "me")])
        let pr = merged(1, closed: now.addingTimeInterval(60))
        #expect(events(open, poll(120, closed: [pr, pr])).map(\.kind) == [.merged])
    }

    @Test func sortsAfterOtherKinds() {
        let open = poll(0, mine: [pr(1, author: "me"), pr(2, author: "me", ci: .success)])
        let next = poll(120, mine: [pr(2, author: "me", ci: .failure)], closed: [merged(1, closed: now.addingTimeInterval(60))])
        #expect(events(open, next).map(\.kind) == [.ciFailed, .merged])
    }
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func issue(
    _ n: Int, repo: String = "initech/gadgets", open: Bool = true, assignment: Assignment?
) -> BoardIssue {
    BoardIssue(
        key: PRKey(repo: repo, number: n), title: "Issue \(n)", url: URL(string: "https://x/i\(n)")!,
        isOpen: open, myAssignment: assignment)
}

private func issueSnap(_ offset: TimeInterval, assigned: [BoardIssue]?) -> Snapshot {
    Snapshot(
        fetchedAt: t0.addingTimeInterval(offset),
        org: OrgContext(org: "initech", viewer: "devon", members: [], myTeams: [], repos: []),
        reviewCandidates: [], mine: [], team: [], recentlyClosed: [], boardIssues: [],
        assignedIssues: assigned)
}

private var issuesOn: NotificationToggles {
    var t = NotificationToggles()
    t.issueAssigned = true
    return t
}

/// Editing labels in PullBull, or on GitHub, is not news.
@Suite struct LabelChangeDetectorTests {
    @Test func labelChangesDoNotNotify() {
        let before = editSnapshot(board: [editIssue(412)], assigned: [editIssue(412)], mine: [editPR(77)])
        let after = editSnapshot(
            board: [editIssue(412, labels: ["bug"])], assigned: [editIssue(412, labels: ["bug"])],
            mine: [editPR(77, labels: ["docs"])])
        var toggles = NotificationToggles()
        toggles.issueAssigned = true
        #expect(ChangeDetector.events(old: before, new: after, me: "me", myTeams: [], toggles: toggles).isEmpty)
        #expect(ChangeDetector.issueEvents(old: before, new: after, me: "me", toggles: toggles).isEmpty)
    }
}

@Suite struct IssueChangeDetectorTests {
    private let old = issueSnap(0, assigned: [issue(100, assignment: Assignment(actor: "dev-a", at: t0))])
    private func new(_ extra: BoardIssue...) -> Snapshot {
        issueSnap(120, assigned: old.assignedIssues! + extra)
    }
    private func run(_ old: Snapshot?, _ new: Snapshot, toggles: NotificationToggles = issuesOn) -> [IssueEvent] {
        ChangeDetector.issueEvents(old: old, new: new, me: "devon", toggles: toggles)
    }

    @Test func newAssignmentBySomeoneElseNotifies() {
        let next = new(issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))))
        let e = run(old, next)
        #expect(e.map(\.issue.key.number) == [231])
        #expect(e.first?.kind == .assigned)
        #expect(e.first?.actor == "dev-b")
    }

    @Test func offByDefault() {
        let next = new(issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))))
        #expect(run(old, next, toggles: NotificationToggles()).isEmpty)
    }

    @Test func firstLoadPostsNothing() {
        let next = new(issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))))
        #expect(run(nil, next).isEmpty)
    }

    @Test func noEventsWhenOldAssignedNeverFetched() {
        let legacy = issueSnap(0, assigned: nil)
        let next = new(issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))))
        #expect(run(legacy, next).isEmpty)
    }

    @Test func selfAssignDoesNotNotify() {
        let next = new(issue(231, assignment: Assignment(actor: "Devon", at: t0.addingTimeInterval(60))))
        #expect(run(old, next).isEmpty)
    }

    @Test func oldAssignmentDoesNotNotify() {
        let next = new(issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(-30 * 86_400))))
        #expect(run(old, next).isEmpty)
    }

    @Test func alreadyAssignedDoesNotRepeat() {
        let a = issue(231, assignment: Assignment(actor: "dev-b", at: t0.addingTimeInterval(60)))
        let both = issueSnap(0, assigned: [a])
        #expect(run(both, issueSnap(120, assigned: [a])).isEmpty)
    }

    @Test func unknownAssignmentDoesNotNotify() {
        #expect(run(old, new(issue(231, assignment: nil))).isEmpty)
    }

    @Test func nilActorNotifiesAndLagIsAllowed() {
        let lagged = Assignment(actor: nil, at: t0.addingTimeInterval(-ChangeDetector.assignmentLag))
        let e = run(old, new(issue(231, assignment: lagged)))
        #expect(e.map(\.issue.key.number) == [231])
        #expect(e.first?.actor == nil)
        let tooOld = Assignment(actor: "dev-b", at: t0.addingTimeInterval(-ChangeDetector.assignmentLag - 1))
        #expect(run(old, new(issue(232, assignment: tooOld))).isEmpty)
    }

    @Test func closedNodeFromLaggingSearchDoesNotNotify() {
        // Assigned and closed between polls; the lagging is:open search still returns the node, which
        // the Assigned list and badge drop.
        let at = Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))
        #expect(run(old, new(issue(231, open: false, assignment: at), issue(232, assignment: at)))
            .map(\.issue.key.number) == [232])
    }

    @Test func sortsByRepoThenNumber() {
        let at = Assignment(actor: "dev-b", at: t0.addingTimeInterval(60))
        let next = new(
            issue(9, repo: "initech/widgets", assignment: at),
            issue(300, assignment: at),
            issue(231, assignment: at))
        #expect(run(old, next).map { "\($0.issue.key.repo)#\($0.issue.key.number)" } == [
            "initech/gadgets#231", "initech/gadgets#300", "initech/widgets#9",
        ])
    }
}

// MARK: - Ready to merge, comments after my review

@Suite struct ReadyAndReviewCommentTests {
    private let approval = Review(author: "bob", state: .approved, submittedAt: now)
    private let myReview = Review(author: "me", state: .commented, submittedAt: now)

    private var on: NotificationToggles {
        var t = NotificationToggles()
        t.readyToMerge = true
        t.commentAfterMyReview = true
        return t
    }

    @Test func readyToMergeFiresOnceWhenMyPRTurnsReady() {
        let waiting = snap(mine: [pr(1, author: "me", ci: .pending, reviews: [approval])])
        let ready = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval])])
        #expect(events(waiting, ready, toggles: on).map(\.kind) == [.readyToMerge])
        #expect(events(ready, ready, toggles: on).isEmpty)
        // Off by default.
        #expect(events(waiting, ready).isEmpty)
    }

    /// GitHub recomputing mergeability after a push isn't ready: it may still be conflicting.
    @Test func readyToMergeWaitsForMergeability() {
        let conflicting = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval], mergeable: .conflicting)])
        let computing = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval], mergeable: .unknown)])
        let clean = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval], mergeable: .mergeable)])
        #expect(events(conflicting, computing, toggles: on).isEmpty)
        #expect(events(computing, clean, toggles: on).isEmpty)
        #expect(events(conflicting, clean, toggles: on).map(\.kind) == [.readyToMerge])
    }

    /// A push clears the checks until they start; that gap isn't ready, so it doesn't fire a second time.
    @Test func readyToMergeIgnoresChecksNotYetStarted() {
        let passed = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval])])
        let pushed = snap(mine: [pr(1, author: "me", ci: .none, reviews: [approval])])
        let failed = snap(mine: [pr(1, author: "me", ci: .failure, reviews: [approval])])
        #expect(!events(failed, pushed, toggles: on).contains { $0.kind == .readyToMerge })
        #expect(events(passed, pushed, toggles: on).isEmpty)
        // A repo without checks is ready on approval.
        let unapproved = snap(mine: [pr(2, author: "me")])
        let approved = snap(mine: [pr(2, author: "me", reviews: [approval])])
        #expect(events(unapproved, approved, toggles: on).map(\.kind).contains(.readyToMerge))
    }

    @Test func commentAfterMyReviewFiresForOthersComments() {
        let before = snap(review: [pr(1, comments: 2, reviews: [myReview])])
        let after = snap(review: [pr(1, comments: 3, lastCommenter: "alice", reviews: [myReview])])
        let e = events(before, after, toggles: on)
        #expect(e.map(\.kind) == [.commentAfterMyReview])
        #expect(e.first?.actor == "alice")
        #expect(events(before, after).isEmpty)
    }

    @Test func commentAfterMyReviewIgnoresMineAndUnreviewed() {
        // My own comment.
        let before = snap(review: [pr(1, comments: 2, reviews: [myReview])])
        let mine = snap(review: [pr(1, comments: 3, lastCommenter: "me", reviews: [myReview])])
        #expect(events(before, mine, toggles: on).isEmpty)
        // A PR I haven't reviewed (only requested): not "after my review".
        // A draft review of mine I haven't submitted.
        let draft = Review(author: "me", state: .pending, submittedAt: now)
        let drafted = snap(review: [pr(3, comments: 0, reviews: [draft])])
        let replied = snap(review: [pr(3, comments: 1, lastCommenter: "alice", reviews: [draft])])
        #expect(events(drafted, replied, toggles: on).isEmpty)
        let requested = snap(review: [pr(2, comments: 0, requests: [.user("me")])])
        let commented = snap(review: [pr(2, comments: 1, lastCommenter: "alice", requests: [.user("me")])])
        #expect(!events(requested, commented, toggles: on).contains { $0.kind == .commentAfterMyReview })
    }
}

// MARK: - Issue comments

private func commented(_ n: Int, comments: Int, by author: String? = "dev-b") -> BoardIssue {
    BoardIssue(
        key: PRKey(repo: "initech/gadgets", number: n), title: "Issue \(n)", url: URL(string: "https://x/i\(n)")!,
        isOpen: true, commentCount: comments, lastCommentAuthor: author)
}

private func issueSnap(_ offset: TimeInterval, assigned: [BoardIssue]?, created: [BoardIssue]?) -> Snapshot {
    Snapshot(
        fetchedAt: t0.addingTimeInterval(offset),
        org: OrgContext(org: "initech", viewer: "devon", members: [], myTeams: [], repos: []),
        reviewCandidates: [], mine: [], team: [], recentlyClosed: [], boardIssues: [],
        assignedIssues: assigned, createdIssues: created)
}

@Suite struct IssueCommentTests {
    private func run(_ old: Snapshot, _ new: Snapshot, _ toggles: NotificationToggles = .init()) -> [IssueEvent] {
        ChangeDetector.issueEvents(old: old, new: new, me: "devon", toggles: toggles)
    }

    @Test func commentOnAssignedIssueNotifiesByDefault() {
        let old = issueSnap(0, assigned: [commented(1, comments: 1)], created: [])
        let new = issueSnap(120, assigned: [commented(1, comments: 4, by: "dev-b")], created: [])
        let e = run(old, new)
        #expect(e.map(\.kind) == [.comment])
        #expect(e.first?.count == 3)
        #expect(e.first?.actor == "dev-b")
        #expect(e.first?.notificationTitle == "gadgets #1 · 3 new comments")
    }

    @Test func myOwnCommentIsSilent() {
        let old = issueSnap(0, assigned: [commented(1, comments: 1)], created: [])
        let new = issueSnap(120, assigned: [commented(1, comments: 2, by: "devon")], created: [])
        #expect(run(old, new).isEmpty)
    }

    @Test func createdIssueCommentsAreOffByDefault() {
        let old = issueSnap(0, assigned: [], created: [commented(2, comments: 0)])
        let new = issueSnap(120, assigned: [], created: [commented(2, comments: 1)])
        #expect(run(old, new).isEmpty)
        var t = NotificationToggles()
        t.createdIssueComment = true
        #expect(run(old, new, t).map(\.issue.key.number) == [2])
    }

    /// An issue both assigned to me and mine notifies once.
    @Test func assignedAndCreatedNotifyOnce() {
        var t = NotificationToggles()
        t.createdIssueComment = true
        let old = issueSnap(0, assigned: [commented(3, comments: 0)], created: [commented(3, comments: 0)])
        let new = issueSnap(120, assigned: [commented(3, comments: 1)], created: [commented(3, comments: 1)])
        #expect(run(old, new, t).count == 1)
    }

    @Test func searchDecodesTheNewestCommentAuthor() {
        let node: [String: Any] = [
            "number": 7, "title": "t", "url": "https://github.com/o/r/issues/7", "state": "OPEN",
            "repository": ["nameWithOwner": "o/r"], "comments": ["totalCount": 2],
            "lastComment": ["nodes": [["author": ["login": "dev-b"]]]],
        ]
        let issue = Decoding.issue(from: node)
        #expect(issue?.commentCount == 2)
        #expect(issue?.lastCommentAuthor == "dev-b")
        #expect(Queries.issueSearch(withAssignment: false, withActivity: true).contains(Queries.lastCommentAuthor))
        #expect(!Queries.issueSearch(withAssignment: false).contains("lastComment"))
    }

    /// A failed search carries an older list (at launch, the cached one) forward; its counts aren't a baseline.
    @Test func failedPreviousSearchIsNoBaseline() {
        var old = issueSnap(0, assigned: [commented(1, comments: 1)], created: [])
        old.assignedIssuesError = "timed out"
        let new = issueSnap(120, assigned: [commented(1, comments: 6)], created: [])
        #expect(run(old, new).isEmpty)
        let next = issueSnap(240, assigned: [commented(1, comments: 7)], created: [])
        #expect(run(new, next).map(\.count) == [1])
    }

    /// A newly listed issue's comments aren't news, and neither is a list that wasn't fetched.
    @Test func newlyListedOrUnfetchedIsSilent() {
        let old = issueSnap(0, assigned: [], created: nil)
        let new = issueSnap(120, assigned: [commented(4, comments: 5)], created: [commented(5, comments: 2)])
        var t = NotificationToggles()
        t.createdIssueComment = true
        #expect(run(old, new, t).isEmpty)
    }
}

// MARK: - Issue status, closed, reopened

private func tracked(
    _ n: Int, moves: [StatusMove] = [], reopen: IssueStateChange? = nil, close: IssueStateChange? = nil,
    open: Bool = true, reason: IssueStateReason? = nil
) -> BoardIssue {
    BoardIssue(
        key: PRKey(repo: "initech/gadgets", number: n), title: "Issue \(n)", url: URL(string: "https://x/i\(n)")!,
        isOpen: open, stateReason: reason, statusMoves: moves, lastReopen: reopen, lastClose: close)
}

private func move(
    _ from: String?, _ to: String?, by actor: String? = "dev-b", at offset: TimeInterval = 60, project: Int = 4,
    owner: String = "initech"
) -> StatusMove {
    StatusMove(actor: actor, from: from, to: to, at: t0.addingTimeInterval(offset), project: project, owner: owner)
}

private func boardSnap(
    _ offset: TimeInterval, assigned: [BoardIssue]?, created: [BoardIssue]? = [], closed: [BoardIssue]? = nil
) -> Snapshot {
    var snap = issueSnap(offset, assigned: assigned, created: created)
    snap.boardProject = 4
    snap.closedIssues = closed
    return snap
}

@Suite struct IssueStateTests {
    private func run(_ old: Snapshot, _ new: Snapshot, _ toggles: NotificationToggles = .init()) -> [IssueEvent] {
        ChangeDetector.issueEvents(old: old, new: new, me: "devon", toggles: toggles)
    }

    @Test func statusMoveOnTheBoardNotifiesOnce() {
        let old = boardSnap(0, assigned: [tracked(1, moves: [move(nil, "Todo", at: -500)])])
        let new = boardSnap(120, assigned: [tracked(1, moves: [move(nil, "Todo", at: -500), move("Todo", "In Review")])])
        let e = run(old, new)
        #expect(e.map(\.kind) == [.statusChanged])
        #expect(e.first?.notificationTitle == "gadgets #1 · Todo → In Review")
        #expect(e.first?.actor == "dev-b")
        // The next poll still lists the same move.
        #expect(run(new, boardSnap(240, assigned: new.assignedIssues)).isEmpty)
    }

    @Test func statusMoveIsSilentForMeAutomationOtherBoardsAndNewCards() {
        let old = boardSnap(0, assigned: [tracked(1), tracked(2), tracked(3), tracked(4), tracked(5)])
        let new = boardSnap(120, assigned: [
            tracked(1, moves: [move("Todo", "Done", by: "devon")]),
            tracked(2, moves: [move("In Progress", "Done", by: "github-project-automation")]),
            tracked(5, moves: [StatusMove(
                actor: "board-sync", byBot: true, from: "Todo", to: "Doing", at: t0.addingTimeInterval(60),
                project: 4, owner: "initech")]),
            tracked(3, moves: [move("Todo", "Doing", project: 9)]),
            tracked(4, moves: [move(nil, "Todo")]),
        ])
        #expect(run(old, new).isEmpty)
        // No board at all.
        var unboarded = new
        unboarded.boardProject = nil
        #expect(run(old, unboarded).isEmpty)
    }

    /// A move from before the previous poll (a cache without moves) isn't news.
    @Test func oldMoveIsNotNews() {
        let old = boardSnap(0, assigned: [tracked(1)])
        let new = boardSnap(120, assigned: [tracked(1, moves: [move("Todo", "Doing", at: -3_600)])])
        #expect(run(old, new).isEmpty)
    }

    @Test func createdIssueStatusIsOffByDefault() {
        let old = boardSnap(0, assigned: [], created: [tracked(5)])
        let new = boardSnap(120, assigned: [], created: [tracked(5, moves: [move("Todo", "Doing")])])
        #expect(run(old, new).isEmpty)
        var t = NotificationToggles()
        t.createdIssueStatus = true
        #expect(run(old, new, t).map(\.kind) == [.statusChanged])
    }

    @Test func closedBySomeoneElseNotifies() {
        let old = boardSnap(0, assigned: [tracked(1), tracked(2)], created: [tracked(3)])
        let closer = IssueStateChange(actor: "dev-b", at: t0.addingTimeInterval(60))
        let mine = IssueStateChange(actor: "devon", at: t0.addingTimeInterval(60))
        let new = boardSnap(120, assigned: [], created: [], closed: [
            tracked(1, close: closer, open: false, reason: .notPlanned),
            tracked(2, close: mine, open: false),
            tracked(3, close: closer, open: false, reason: .completed),
        ])
        let e = run(old, new)
        #expect(e.map(\.issue.key.number) == [1, 3])
        #expect(e.map(\.notificationTitle) == ["gadgets #1 · Closed as not planned", "gadgets #3 · Closed"])
        var t = NotificationToggles()
        t.assignedIssueClosed = false
        t.createdIssueClosed = false
        #expect(run(old, new, t).isEmpty)
    }

    @Test func reopenedBySomeoneElseNotifies() {
        let old = boardSnap(0, assigned: [])
        let new = boardSnap(120, assigned: [
            tracked(1, reopen: IssueStateChange(actor: "dev-b", at: t0.addingTimeInterval(60))),
            tracked(2, reopen: IssueStateChange(actor: "devon", at: t0.addingTimeInterval(60))),
            // Reopened long ago, newly assigned now: the assignment's news, not this.
            tracked(3, reopen: IssueStateChange(actor: "dev-b", at: t0.addingTimeInterval(-86_400))),
        ])
        let e = run(old, new)
        #expect(e.map(\.kind) == [.reopened])
        #expect(e.first?.issue.key.number == 1)
    }

    /// Reopened and assigned to me in one go: one banner, the assignment.
    @Test func reopenAndAssignNotifiesOnce() {
        var t = NotificationToggles()
        t.issueAssigned = true
        let old = boardSnap(0, assigned: [])
        let at = t0.addingTimeInterval(60)
        let issue = BoardIssue(
            key: PRKey(repo: "initech/gadgets", number: 8), title: "Issue 8", url: URL(string: "https://x/i8")!,
            isOpen: true, myAssignment: Assignment(actor: "dev-b", at: at),
            lastReopen: IssueStateChange(actor: "dev-b", at: at))
        #expect(run(old, boardSnap(120, assigned: [issue]), t).map(\.kind) == [.assigned])
    }

    @Test func searchDecodesMovesAndReopen() {
        let node: [String: Any] = [
            "number": 7, "title": "t", "url": "https://github.com/o/r/issues/7", "state": "OPEN",
            "repository": ["nameWithOwner": "o/r"],
            "statusMoves": ["nodes": [
                ["createdAt": "2026-10-27T13:53:32Z", "actor": ["__typename": "Bot", "login": "github-project-automation"],
                 "previousStatus": "", "status": "Todo",
                 "project": ["number": 3, "owner": ["login": "o"]]],
                ["createdAt": "2026-10-27T14:00:00Z", "actor": ["login": "dev-b"], "previousStatus": "Todo",
                 "status": "Doing", "project": ["number": 3, "owner": ["login": "o"]]],
            ]],
            "lastReopen": ["nodes": [["createdAt": "2026-10-27T15:00:00Z", "actor": ["login": "dev-c"]]]],
        ]
        let issue = Decoding.issue(from: node)
        #expect(issue?.statusMoves.map(\.from) == [nil, "Todo"])
        #expect(issue?.statusMoves.map(\.byBot) == [true, false])
        #expect(issue?.statusMoves.last?.isOn(project: 3, owner: "O") == true)
        #expect(issue?.lastReopen?.actor == "dev-c")
        #expect(Queries.issueSearch(withAssignment: false, withActivity: true).contains("PROJECT_V2_ITEM_STATUS_CHANGED_EVENT"))
    }
}

// MARK: - Marked ready here

@Suite struct ReadiedHereTests {
    private let key = PRKey(repo: "r", number: 1)
    private var before: Snapshot { snap(review: [pr(1, draft: true)], at: now) }

    private func after(_ request: Reviewer, _ id: String) -> Snapshot {
        let at = now.addingTimeInterval(30)
        return snap(review: [pr(1, requests: [request], requestedAt: [id: at])], at: now.addingTimeInterval(60))
    }

    @Test func aPRMarkedReadyHereRaisesNoReviewRequested() {
        let ready = after(.user("me"), Reviewer.user("me").key)
        #expect(events(before, ready, readiedHere: []).map(\.kind) == [.reviewRequested])
        #expect(events(before, ready, readiedHere: [key]).isEmpty)
    }

    @Test func aTeamRequestOnReadyIsSilencedToo() {
        let team = Reviewer.team(slug: "core", name: "core")
        let ready = after(team, team.key)
        #expect(events(before, ready, myTeams: ["core"]).map(\.kind) == [.reviewRequested])
        #expect(events(before, ready, readiedHere: [key], myTeams: ["core"]).isEmpty)
    }

    @Test func readiedHereWindowIsFifteenMinutes() {
        #expect(ChangeDetector.readiedHereWindow == EditOverrides.lifetime + ChangeDetector.reviewRequestLag)
        #expect(ChangeDetector.readiedHereWindow == 900)
    }

    @Test func readiedHereLeavesReadyToMergeAlone() {
        var on = NotificationToggles()
        on.readyToMerge = true
        let approval = Review(author: "bob", state: .approved, submittedAt: now)
        let waiting = snap(mine: [pr(1, author: "me", ci: .pending, reviews: [approval])])
        let ready = snap(mine: [pr(1, author: "me", ci: .success, reviews: [approval])])
        #expect(events(waiting, ready, toggles: on, readiedHere: [key]).map(\.kind) == [.readyToMerge])
    }
}
