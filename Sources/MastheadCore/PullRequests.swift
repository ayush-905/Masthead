import Foundation

/// An open pull request: one of yours, or one waiting for your review.
public struct PullRequestInfo: Equatable, Sendable, Identifiable {
    public enum Checks: String, Sendable {
        case passing, failing, running, none
    }

    public enum Review: String, Sendable {
        case approved, changesRequested, waiting, none
    }

    public var id: String { url }
    public let repo: String
    public let number: Int
    public let title: String
    public let url: String
    public let isDraft: Bool
    public let checks: Checks
    public let review: Review
    /// Conversation comments plus review threads.
    public let comments: Int
    public let updatedAt: Date?

    public init(repo: String, number: Int, title: String, url: String, isDraft: Bool, checks: Checks, review: Review, comments: Int, updatedAt: Date?) {
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.isDraft = isDraft
        self.checks = checks
        self.review = review
        self.comments = comments
        self.updatedAt = updatedAt
    }

    /// "api-service#1146": the repository without its owner.
    public var shortName: String {
        "\(repo.split(separator: "/").last.map(String.init) ?? repo)#\(number)"
    }

    /// Yours and asking for action: checks failing or changes requested.
    public var needsYou: Bool { checks == .failing || review == .changesRequested }
}

/// One look at GitHub.
public struct PullRequestSnapshot: Equatable, Sendable {
    public var mine: [PullRequestInfo]
    public var toReview: [PullRequestInfo]
    /// Organisations whose pull requests can't be seen from this network (an IP allow list).
    public var blockedOrgs: [String]
    /// Organisations that need single sign-on for the gh command first.
    public var ssoOrgs: [String]

    public init(mine: [PullRequestInfo] = [], toReview: [PullRequestInfo] = [], blockedOrgs: [String] = [], ssoOrgs: [String] = []) {
        self.mine = mine
        self.toReview = toReview
        self.blockedOrgs = blockedOrgs
        self.ssoOrgs = ssoOrgs
    }
}

/// Something worth an alert between two looks.
public struct PullRequestChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case checksFailed, checksPassed, approved, changesRequested, reviewRequested
        case newComments(Int)
    }

    public let kind: Kind
    public let pullRequest: PullRequestInfo

    /// "Checks failed · api-service#1146".
    public var title: String {
        let name = pullRequest.shortName
        switch kind {
        case .checksFailed: return "Checks failed · \(name)"
        case .checksPassed: return "Checks passed · \(name)"
        case .approved: return "Approved · \(name)"
        case .changesRequested: return "Changes requested · \(name)"
        case .reviewRequested: return "Review requested · \(name)"
        case .newComments(let count): return "\(count) new comment\(count == 1 ? "" : "s") · \(name)"
        }
    }
}

/// Your open pull requests and review requests, in one GraphQL call through the gh command.
public enum PullRequestFeed {
    public static let maxMine = 20
    public static let maxToReview = 10

    /// The query. Each organisation is asked about too, because GitHub's search silently leaves out the pull requests
    /// of an organisation that blocks this network; asking about the organisation itself says so.
    public static func query(orgs: [String]) -> String {
        let orgLines = orgs.enumerated().map { "  o\($0.offset): organization(login: \"\($0.element)\") { login }" }.joined(separator: "\n")
        return """
            query {
              mine: search(query: "is:pr is:open author:@me archived:false sort:updated-desc", type: ISSUE, first: \(maxMine)) { nodes { ...pr } }
              review: search(query: "is:pr is:open review-requested:@me archived:false sort:updated-desc", type: ISSUE, first: \(maxToReview)) { nodes { ...pr } }
            \(orgLines)
            }
            fragment pr on PullRequest {
              number title url isDraft updatedAt reviewDecision
              repository { nameWithOwner }
              comments { totalCount }
              reviewThreads { totalCount }
              commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
            }
            """
    }

    /// Organisation logins as GitHub allows them, so one can never change the query.
    public static func safeOrgs(_ orgs: [String]) -> [String] {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        return Array(Set(orgs.filter { !$0.isEmpty && $0.count <= 39 && $0.allSatisfy(allowed.contains) })).sorted()
    }

    /// The owner in a git remote: git@github.com:org/repo.git or https://github.com/org/repo.
    public static func owner(fromRemote remote: String) -> String? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: "github.com[:/]", options: .regularExpression) else { return nil }
        let owner = trimmed[range.upperBound...].split(separator: "/").first.map(String.init)
        return owner.flatMap { safeOrgs([$0]).first }
    }

    /// Nil when the answer isn't GitHub's (no data at all). Partial answers are fine: the gh command exits with an
    /// error when an organisation is blocked, but still prints the rest.
    public static func parse(_ data: Data, orgs: [String]) -> PullRequestSnapshot? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let body = root["data"] as? [String: Any] else { return nil }
        var snapshot = PullRequestSnapshot(mine: pullRequests(body["mine"]), toReview: pullRequests(body["review"]))
        for error in (root["errors"] as? [[String: Any]]) ?? [] {
            guard let alias = (error["path"] as? [Any])?.first as? String, alias.hasPrefix("o"), let index = Int(alias.dropFirst()),
                  orgs.indices.contains(index), let extensions = error["extensions"] as? [String: Any] else { continue }
            if extensions["ip_allow_list_failure"] as? Bool == true { snapshot.blockedOrgs.append(orgs[index]) }
            if extensions["saml_failure"] as? Bool == true { snapshot.ssoOrgs.append(orgs[index]) }
        }
        return snapshot
    }

    private static func pullRequests(_ search: Any?) -> [PullRequestInfo] {
        let nodes = ((search as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
        return nodes.compactMap { node in
            guard let number = node["number"] as? Int, let title = node["title"] as? String, let url = node["url"] as? String,
                  let repo = (node["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
            let rollup = (((node["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.first?["commit"] as? [String: Any])?["statusCheckRollup"] as? [String: Any]
            let checks: PullRequestInfo.Checks
            switch rollup?["state"] as? String {
            case "SUCCESS"?: checks = .passing
            case "FAILURE"?, "ERROR"?: checks = .failing
            case "PENDING"?, "EXPECTED"?: checks = .running
            default: checks = .none
            }
            let review: PullRequestInfo.Review
            switch node["reviewDecision"] as? String {
            case "APPROVED"?: review = .approved
            case "CHANGES_REQUESTED"?: review = .changesRequested
            case "REVIEW_REQUIRED"?: review = .waiting
            default: review = .none
            }
            let comments = (((node["comments"] as? [String: Any])?["totalCount"] as? Int) ?? 0) + (((node["reviewThreads"] as? [String: Any])?["totalCount"] as? Int) ?? 0)
            let updated = (node["updatedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            return PullRequestInfo(repo: repo, number: number, title: title, url: url, isDraft: node["isDraft"] as? Bool ?? false,
                                   checks: checks, review: review, comments: comments, updatedAt: updated)
        }
    }

    /// What changed since the last look, for alerts. The first look sets the baseline and alerts nothing.
    public static func changes(from old: PullRequestSnapshot?, to new: PullRequestSnapshot) -> [PullRequestChange] {
        guard let old else { return [] }
        var changes: [PullRequestChange] = []
        let before = Dictionary(old.mine.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for pr in new.mine {
            guard let was = before[pr.id] else { continue }
            if pr.checks == .failing, was.checks != .failing { changes.append(PullRequestChange(kind: .checksFailed, pullRequest: pr)) }
            if pr.checks == .passing, was.checks == .running { changes.append(PullRequestChange(kind: .checksPassed, pullRequest: pr)) }
            if pr.review == .approved, was.review != .approved { changes.append(PullRequestChange(kind: .approved, pullRequest: pr)) }
            if pr.review == .changesRequested, was.review != .changesRequested { changes.append(PullRequestChange(kind: .changesRequested, pullRequest: pr)) }
            if pr.comments > was.comments { changes.append(PullRequestChange(kind: .newComments(pr.comments - was.comments), pullRequest: pr)) }
        }
        let waiting = Set(old.toReview.map(\.id))
        for pr in new.toReview where !waiting.contains(pr.id) {
            changes.append(PullRequestChange(kind: .reviewRequested, pullRequest: pr))
        }
        return changes
    }
}
