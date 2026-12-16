import Foundation
import Testing
@testable import PullBullKit

private let key = PRKey(repo: "acme/web", number: 412)

@Suite struct OpenTargetsTests {
    static let files = URL(string: "https://github.com/acme/web/pull/412/files")!

    @Test func plainForBareKey() {
        let link = FilesLink.plain(key)
        #expect(link.url == Self.files)
        #expect(link.menuTitle == "Open Files Changed")
    }

    @Test func checkout() {
        #expect(CheckoutCommand.text(for: key) == "gh pr checkout 412 -R acme/web")
    }

    @Test func failingCheck() {
        let checks = [
            Check(name: "lint", state: .success, url: URL(string: "https://ci.example/lint")!),
            Check(name: "build", state: .pending, url: URL(string: "https://ci.example/build")!),
            Check(name: "unit", state: .failure, url: nil),
            Check(name: "ui", state: .failure, url: URL(string: "https://ci.example/ui")!),
            Check(name: "e2e", state: .failure, url: URL(string: "https://ci.example/e2e")!),
        ]
        #expect(FailingCheck.url(in: checks, key: key) == URL(string: "https://ci.example/ui")!)
    }

    @Test func failingCheckFallsBackToChecksPage() {
        let checks = [
            Check(name: "lint", state: .success, url: URL(string: "https://ci.example/lint")!),
            Check(name: "build", state: .pending, url: URL(string: "https://ci.example/build")!),
            Check(name: "unit", state: .failure, url: nil),
        ]
        let page = URL(string: "https://github.com/acme/web/pull/412/checks")!
        #expect(FailingCheck.url(in: checks, key: key) == page)
        #expect(FailingCheck.url(in: [], key: key) == page)
    }

    @Test func hasFailure() {
        #expect(FailingCheck.hasFailure([Check(name: "unit", state: .failure, url: nil)]))
        #expect(!FailingCheck.hasFailure([Check(name: "lint", state: .success, url: nil)]))
        #expect(!FailingCheck.hasFailure([Check(name: "description", state: .cancelled, url: nil)]))
    }

    @Test func failingCheckSkipsCancelledRuns() {
        let checks = [
            Check(name: "description", state: .cancelled, url: URL(string: "https://ci.example/old")!),
            Check(name: "unit", state: .failure, url: URL(string: "https://ci.example/unit")!),
        ]
        #expect(FailingCheck.url(in: checks, key: key) == URL(string: "https://ci.example/unit")!)
        let onlyCancelled = [checks[0]]
        #expect(FailingCheck.url(in: onlyCancelled, key: key) == URL(string: "https://github.com/acme/web/pull/412/checks")!)
    }
}
