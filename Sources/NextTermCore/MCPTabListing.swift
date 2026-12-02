import Foundation

/// list_tabs' `response_format`: `concise`, the default, keeps what an agent acts on (ids, titles, folders, states,
/// programs, questions with their question_id, "you", opened_by and the short flags) and drops what only a closer look
/// needs; `detailed` is the whole answer, as it always was. A busy session's whole answer ran to about 25,000 characters
/// (each tab's command line and context, restore details, every merged window's list repeated per window): concise keeps
/// it to the part an agent orchestrating tabs reads.
public enum MCPTabListing {
    public enum Format: String, Sendable { case concise, detailed }

    /// The format a call asks for; nil for a value list_tabs doesn't take.
    public static func format(_ arguments: [String: Any]) -> Format? {
        guard let raw = arguments["response_format"] else { return .concise }
        return (raw as? String).flatMap(Format.init(rawValue:))
    }

    public static let formatRefusal = "response_format is concise (the default) or detailed."

    /// What concise leaves out of each tab (detailed has them): its command line (program stays), its agent's context
    /// gauge and CLI version, its place in the tab bar, its host's id (its name stays), and its checkout while that is
    /// the folder its window shows (sync: same).
    static let droppedTabFields: Set<String> = ["command", "context", "tab_bar_position", "host_id", "agent_version"]
    /// What concise keeps of a restored tab's details: what the restart did and why (detailed adds the outcome and checks).
    static let keptRestoredFields: Set<String> = ["action", "reason"]
    /// What concise leaves out of a herdr agent: where herdr shows it (its id names the pane).
    static let droppedHerdrFields: Set<String> = ["workspace", "tab", "focused"]

    /// The line a concise answer ends with: how to get the rest.
    public static let more = "concise: response_format detailed adds each tab's command line, context, checkout and restore details, and merged windows' lists"

    /// A list_tabs answer (`{"windows": [...]}`) in `format`.
    public static func shaped(_ answer: [String: Any], _ format: Format) -> [String: Any] {
        guard format == .concise, let windows = answer["windows"] as? [[String: Any]] else { return answer }
        var shaped = answer
        shaped["windows"] = windows.map(concise(window:))
        shaped["format"] = more
        return shaped
    }

    static func concise(window: [String: Any]) -> [String: Any] {
        var window = window
        window["merged_with"] = nil // each merged window's projects, repeated in every one of them; behind stays
        if let tabs = window["tabs"] as? [[String: Any]] { window["tabs"] = tabs.map(concise(tab:)) }
        return window
    }

    static func concise(tab: [String: Any]) -> [String: Any] {
        var tab = tab.filter { (field: (key: String, value: Any)) -> Bool in !droppedTabFields.contains(field.key) }
        if tab["sync"] as? String == "same" { tab["checkout"] = nil }
        if let restored = tab["restored"] as? [String: Any] {
            tab["restored"] = restored.filter { (field: (key: String, value: Any)) -> Bool in keptRestoredFields.contains(field.key) }
        }
        if let agents = tab["herdr_agents"] as? [[String: Any]] {
            tab["herdr_agents"] = agents.map { (agent: [String: Any]) -> [String: Any] in
                agent.filter { (field: (key: String, value: Any)) -> Bool in !droppedHerdrFields.contains(field.key) }
            }
        }
        return tab
    }
}
