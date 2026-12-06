import Foundation

/// When the opened card is closed after the TF Card page is left: at once
/// when nothing is running, else as soon as the running operation ends, so
/// the helper, the raw descriptor and the blocked mounts never outlive the page.
public struct DeferredCardClose: Equatable, Sendable {
    public private(set) var pending = false

    public init() {}

    /// The page was left; true when the card is to be closed now.
    public mutating func pageLeft(busy: Bool) -> Bool {
        pending = busy
        return !busy
    }

    /// The page was opened again before the operation ended: the card stays open.
    public mutating func pageOpened() {
        pending = false
    }

    /// An operation ended; true when the card is to be closed now.
    public mutating func operationEnded(busy: Bool, onPage: Bool) -> Bool {
        guard pending, !busy else { return false }
        pending = false
        return !onPage
    }
}

/// The folder the file browser shows and what it lists. Moving to another
/// folder clears the entries at once; a listing counts only for the folder it
/// was asked for, the newest asking; and actions act on the folder the entries
/// came from, never one moved to since.
public struct CardFolderListing: Equatable, Sendable {
    /// The folder shown, relative to the data partition.
    public private(set) var path: String?
    public private(set) var entries: [CardFileEntry] = []
    /// The folder `entries` were listed from; nil while a listing is pending.
    public private(set) var listedPath: String?
    private var request = 0

    public init() {}

    /// Whether the entries are the shown folder's, so actions may use them.
    public var isReady: Bool { path != nil && listedPath == path }

    /// Shows `path`, without entries until its listing arrives; returns the
    /// token that listing is applied with.
    public mutating func show(_ path: String?) -> Int {
        self.path = path
        entries = []
        listedPath = nil
        request += 1
        return request
    }

    /// Applies a listing asked for with `token`; false, changing nothing, when
    /// another folder or a newer listing was asked for since.
    @discardableResult
    public mutating func apply(_ entries: [CardFileEntry], token: Int) -> Bool {
        guard token == request, let path else { return false }
        self.entries = entries
        listedPath = path
        return true
    }

    /// Whether `token` is the newest listing asked for.
    public func isCurrent(_ token: Int) -> Bool { token == request }

    /// A listing that failed: the folder stays without entries.
    public mutating func fail(token: Int) {
        guard token == request else { return }
        entries = []
        listedPath = nil
    }

    /// The full paths of the selected entries in the folder they were listed
    /// from; nil while that is not the folder shown.
    public func targets(_ selection: Set<String>) -> (folder: String, paths: [String])? {
        guard isReady, let folder = listedPath else { return nil }
        let names = entries.map(\.name).filter(selection.contains)
        guard !names.isEmpty else { return nil }
        return (folder, names.map { "\(folder)/\($0)" })
    }

    /// The subfolder `entry` opens, when it is a folder of this listing.
    public func subfolder(_ entry: CardFileEntry) -> String? {
        guard isReady, let folder = listedPath, entry.isDirectory, entries.contains(entry) else { return nil }
        return "\(folder)/\(entry.name)"
    }
}
