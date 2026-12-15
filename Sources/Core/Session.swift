import Foundation

/// session.json: open tabs, closed tabs, folded groups and the split layout. Same format on every system.
struct SessionTab: Codable {
    var url: String
    var title: String
    /// Last seen Jira status and its colour, so suspended tabs still show it after a restart.
    var jiraStatus: String?
    var jiraColor: String?
    /// Group the tab was dragged into, if it is not the one its address belongs to.
    var group: String?
    /// Kind of tabs (see `clusterTabs`) the tab was put next to by hand, if not its own.
    var kind: String?
    /// Opened behind another tab and not looked at yet; nil for every other tab.
    var unseen: Bool?
    /// Where a longer video in the tab was (seconds), with its address and length to recognise it.
    var mediaURL: String?
    var mediaTime: Double?
    var mediaDuration: Double?
}

struct Session: Codable {
    var tabs: [SessionTab]
    var current: Int
    var collapsed: [String]?
    /// Recently closed tabs, oldest first, so they can be reopened after a restart.
    var closed: [SessionTab]?
    /// Split layout of the page area; nil while there is a single pane.
    var layout: PaneNode?
    /// Name of the workspace the fields above belong to, and its place among all workspaces;
    /// nil in a session without workspaces.
    var workspace: String?
    var workspaceIndex: Int?
    /// Whether that workspace is left out of the tab search of the other workspaces.
    var workspaceHidden: Bool?
    /// The workspaces that were not on screen, in order.
    var workspaces: [SessionSpace]?
    /// Order of the sidebar groups after groups were moved by hand; nil for the usual order.
    var groupOrder: [String]?
}

/// A workspace that was not on screen when the session was saved.
struct SessionSpace: Codable {
    var name: String
    var tabs: [SessionTab]
    var current: Int
    var collapsed: [String]?
    var layout: PaneNode?
    /// Left out of the tab search of the other workspaces.
    var hidden: Bool?
}

/// Saved pane layout: a leaf shows the tab at index `tab`; a split has `parts` side by side or
/// stacked, with each part's share of the space in `sizes`.
struct PaneNode: Codable {
    var tab: Int?
    var focused: Bool?
    var sideBySide: Bool?
    var parts: [PaneNode]?
    var sizes: [Double]?
}
