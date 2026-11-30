import Foundation

/// Whether the pull request of an agent tab's branch is ready (plan 050 R42, KTD15): read from `gh pr view --json`, run in
/// the tab's folder with gh's own sign-in. Next Term handles no token. Nothing runs where gh is not installed or the folder
/// is not a git repository with a remote, and any failure reads as no pull request.
public enum PRReadiness: Equatable, Sendable {
    /// No pull request for the branch, or nothing could be read.
    case none
    /// Open, with a check still running.
    case pending(number: Int)
    /// Open, and every check passed (or it has none).
    case ready(number: Int)
    /// Open, and a check failed.
    case checksFailed(number: Int)

    /// The pull request's number, when there is one.
    public var number: Int? {
        switch self {
        case .none: return nil
        case .pending(let number), .ready(let number), .checksFailed(let number): return number
        }
    }

    /// In words, for the queue, the tooltip and the notification: "PR #12 ready", "PR #12 checks failed",
    /// "PR #12 checks running"; nil with no pull request.
    public var words: String? {
        switch self {
        case .none: return nil
        case .pending(let number): return "PR #\(number) checks running"
        case .ready(let number): return "PR #\(number) ready"
        case .checksFailed(let number): return "PR #\(number) checks failed"
        }
    }

    /// The user is told of it: ready, or a check failed.
    public var tells: Bool {
        switch self {
        case .ready, .checksFailed: return true
        case .none, .pending: return false
        }
    }

    /// What gh is asked.
    public static let arguments: [String] = ["pr", "view", "--json", "number,state,reviewDecision,statusCheckRollup"]

    /// A check's conclusion or state that counts as failed.
    static let failed: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
    /// A check's conclusion or state that counts as passed.
    static let passed: Set<String> = ["SUCCESS", "NEUTRAL", "SKIPPED"]

    /// The state `gh pr view --json number,state,reviewDecision,statusCheckRollup` printed. Nil (gh exited non-zero, as
    /// with "no pull requests found"), malformed JSON, or a pull request that is merged or closed reads as none. A failed
    /// check wins over one still running.
    public static func parse(_ data: Data?) -> PRReadiness {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data), let json = object as? [String: Any],
              let number = json["number"] as? Int, (json["state"] as? String)?.uppercased() == "OPEN" else { return .none }
        let checks = json["statusCheckRollup"] as? [[String: Any]] ?? []
        var running = false
        for check in checks {
            // A check run has a status and, once completed, a conclusion; a commit status has a state.
            let status = (check["status"] as? String)?.uppercased()
            let conclusion = ((check["conclusion"] as? String) ?? (check["state"] as? String) ?? "").uppercased()
            if failed.contains(conclusion) { return .checksFailed(number: number) }
            if let status, status != "COMPLETED" { running = true; continue }
            if !passed.contains(conclusion) { running = true }
        }
        return running ? .pending(number: number) : .ready(number: number)
    }

    /// Runs a program in a folder and gives its standard output, or nil when it failed.
    public typealias Runner = @Sendable (_ executable: String, _ arguments: [String], _ directory: String) -> Data?

    /// The state for the branch checked out in `folder`, with gh at `gh` and git at `git`. With no gh, nothing runs. With
    /// git, a folder with no remote runs nothing more. Blocks: call it off the main thread.
    public static func check(folder: String, gh: String?, git: String?, run: Runner) -> PRReadiness {
        guard let gh else { return .none }
        if let git {
            guard let remotes = run(git, ["-C", folder, "remote"], folder),
                  !String(decoding: remotes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .none }
        }
        return parse(run(gh, arguments, folder))
    }

    /// The runner used outside tests: 20 s at most, with `path` as PATH (gh runs git), and gh never asks or updates.
    public static func runner(path: [String]) -> Runner {
        let environment: [String: String] = ["PATH": path.joined(separator: ":"), "GH_PROMPT_DISABLED": "1",
                                             "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]
        return { (executable: String, arguments: [String], directory: String) -> Data? in
            GitRunner.run(executable, arguments, timeout: 20, environment: environment, directory: directory)
        }
    }

    /// gh in the first of `path`'s folders (then Homebrew's) that has it.
    public static func locateGH(path: [String], isExecutable: (String) -> Bool) -> String? {
        var folders: [String] = []
        for folder in path + ["/opt/homebrew/bin", "/usr/local/bin"] where folder.hasPrefix("/") && !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.map { $0 + "/gh" }.first(where: isExecutable)
    }
}

/// When a tab's pull request is read, and what is told (plan 050 KTD15): at each turn's end, then every 5 minutes while
/// its checks run. Only a change is told: running, then ready, tells once.
public struct PRWatch: Equatable, Sendable {
    /// What the last read found.
    public private(set) var state: PRReadiness = .none
    /// When the last read began; nil before the first.
    public private(set) var lastCheck: TimeInterval?
    /// A read is running.
    public private(set) var checking = false

    /// How often a pull request whose checks run is read again.
    public static let interval: TimeInterval = 300

    public init() {}

    /// A read is due: the agent's turn just ended, or the checks were running at the last read 5 minutes ago. Never while
    /// one runs.
    public func isDue(now: TimeInterval, turnEnded: Bool) -> Bool {
        guard !checking else { return false }
        if turnEnded { return true }
        guard case .pending = state, let lastCheck else { return false }
        return now - lastCheck >= Self.interval
    }

    /// A read begins.
    public mutating func began(at now: TimeInterval) {
        checking = true
        lastCheck = now
    }

    /// What a read found; the state to tell, when it changed to ready or to checks failed.
    public mutating func found(_ new: PRReadiness) -> PRReadiness? {
        checking = false
        let before = state
        state = new
        return new != before && new.tells ? new : nil
    }
}
