/// Whether a group or folder in the project sidebar opened or closed because the person did it, or because Next Term
/// did (a restore, a group showing up, a reveal). Only the person's own opens and closes are kept for the project.
///
/// Next Term announces an item's key just before it opens or closes that item itself, and only when the item will
/// change; the outline's notification for it then uses the announcement up. A notification nobody announced is the
/// person's, except a group that closes along with its project's folder.
public struct SidebarToggleOrigin: Equatable, Sendable {
    private var announced: [String: Int] = [:]

    public init() {}

    /// Next Term is about to open or close `key` itself.
    public mutating func announce(_ key: String) {
        announced[key, default: 0] += 1
    }

    /// `key` opened or closed: true when it was the person. Uses up one announcement of `key`.
    public mutating func isPersons(_ key: String, closingWithParent: Bool = false) -> Bool {
        if let count = announced[key] {
            announced[key] = count > 1 ? count - 1 : nil
            return false
        }
        return !closingWithParent
    }

    /// The sidebar shows another project: what was announced for the last one will never come.
    public mutating func reset() {
        announced = [:]
    }
}
