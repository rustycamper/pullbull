import Foundation

/// ⇧⌘↩ and the row menu's files item: a PR's Files changed page.
public struct FilesLink: Equatable, Sendable {
    public let url: URL

    public var menuTitle: String { "Open Files Changed" }

    /// `…/pull/N/files`.
    public static func plain(_ key: PRKey) -> FilesLink {
        FilesLink(url: OpenTargets.pullPage(key, "files"))
    }
}

/// ⌃⌘C and the row menu's Copy Checkout Command.
public enum CheckoutCommand {
    public static func text(for key: PRKey) -> String {
        "gh pr checkout \(key.number) -R \(key.repo)"
    }
}

/// Open Failing Check: the first failed check's page, else the PR's Checks tab.
public enum FailingCheck {
    /// The first `.failure` check with a URL; `…/pull/N/checks` when none has one.
    public static func url(in checks: [Check], key: PRKey) -> URL {
        checks.first { $0.state == .failure && $0.url != nil }?.url ?? OpenTargets.pullPage(key, "checks")
    }

    /// Whether any of `checks` failed, which shows the detail's Open Failing Check.
    public static func hasFailure(_ checks: [Check]) -> Bool {
        checks.contains { $0.state == .failure }
    }
}

enum OpenTargets {
    /// A tab of the PR's page: `…/pull/N/<tab>`.
    static func pullPage(_ key: PRKey, _ tab: String) -> URL {
        GitHubLinks.pullRequest(key).appendingPathComponent(tab)
    }
}
