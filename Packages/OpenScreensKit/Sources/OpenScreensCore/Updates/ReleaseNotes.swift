import Foundation

/// What changed in a release, as it is written in the change log and in an
/// update's feed, taken apart far enough to be laid out.
///
/// The notes are Markdown of the plainest kind: paragraphs, lists and
/// headings, with emphasis, code and links inside them. That is all the
/// change log uses, and what is not one of those is kept as a paragraph.
public struct ReleaseNotes: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case heading(String)
        case paragraph(String)
        /// One item of a list. The text may still hold emphasis and links.
        case bullet(String)
    }

    public var blocks: [Block]

    public var isEmpty: Bool { blocks.isEmpty }

    public init(blocks: [Block]) {
        self.blocks = blocks
    }

    /// What is written about a change that iPhone and iPad have nothing of,
    /// in a comment anywhere in its text: `<!-- not on iPhone and iPad -->`.
    /// Comments are not shown, here or on GitHub.
    public static let notOnMobile = "not on iPhone and iPad"

    /// The same about what only an app that sells OpenScreens Pro has
    /// something of. Every other build says nothing of Pro.
    public static let onlyWithPro = "only where Pro is sold"

    /// The same about what is no news where Pro is sold: that the other apps
    /// sell nothing. Those say it, so that nobody has to hear from somebody
    /// else that there is something to buy in one of them.
    public static let notWithPro = "not where Pro is sold"

    /// Reads notes written in Markdown.
    ///
    /// - Parameter marks: What is written about the changes to leave out,
    ///   such as ``notOnMobile``.
    public init(markdown: String, leavingOut marks: Set<String> = []) {
        var blocks: [Block] = []
        /// The lines of the paragraph or list item being put together.
        var pending: [String] = []
        var pendingIsBullet = false

        func flush() {
            let (text, comments) = Self.apart(pending.joined(separator: " "))
            if !text.isEmpty, marks.isDisjoint(with: comments) {
                blocks.append(pendingIsBullet ? .bullet(text) : .paragraph(text))
            }
            pending = []
            pendingIsBullet = false
        }

        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
            } else if trimmed.hasPrefix("#") {
                flush()
                let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    blocks.append(.heading(title))
                }
            } else if let item = Self.listItem(trimmed) {
                flush()
                pending = [item]
                pendingIsBullet = true
            } else {
                // A line that goes on from the one before, as a wrapped
                // paragraph or list item does.
                pending.append(trimmed)
            }
        }
        flush()
        self.blocks = blocks
    }

    /// A text without the comments in it, and what they say.
    private static func apart(_ text: String) -> (text: String, comments: [String]) {
        var comments: [String] = []
        let rest = text.replacing(/\s*<!--(.*?)-->/) { match in
            comments.append(match.output.1.trimmingCharacters(in: .whitespaces))
            return ""
        }
        return (rest.trimmingCharacters(in: .whitespaces), comments)
    }

    private static func listItem(_ line: String) -> String? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}

/// The change log that comes with the app: every release and what was
/// written about it.
public struct ChangeLog: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var version: AppVersion
        /// The Markdown under the release's heading.
        public var markdown: String
        /// Whether the app it is shown in sells OpenScreens Pro.
        var sellsPro = false

        /// What there is to say of it in this app, on the device it runs on.
        public var notes: ReleaseNotes {
            var marks: Set<String> = [sellsPro ? ReleaseNotes.notWithPro : ReleaseNotes.onlyWithPro]
            #if os(iOS)
            marks.insert(ReleaseNotes.notOnMobile)
            #endif
            return ReleaseNotes(markdown: markdown, leavingOut: marks)
        }
    }

    /// Newest first, as the file has them.
    public var entries: [Entry]

    /// Reads a change log in which each release is a second-level heading
    /// with its version for a title: `## 1.2.0`.
    ///
    /// - Parameter sellsPro: Whether the app it is shown in sells OpenScreens
    ///   Pro.
    public init(markdown: String, sellsPro: Bool = false) {
        var entries: [Entry] = []
        var version: AppVersion?
        var lines: [Substring] = []

        func close() {
            if let version {
                let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                entries.append(Entry(version: version, markdown: body, sellsPro: sellsPro))
            }
            lines = []
        }

        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") {
                close()
                // The version is the first word: a date or a name may follow.
                version = line.dropFirst(3).split(separator: " ").first.flatMap { AppVersion(String($0)) }
            } else if version != nil {
                lines.append(line)
            }
        }
        close()
        self.entries = entries
    }

    /// Without the releases before `version`, for somebody who can have had
    /// none of them.
    public func starting(with version: AppVersion) -> ChangeLog {
        var log = self
        log.entries.removeAll { $0.version < version }
        return log
    }

    public func entry(for version: AppVersion) -> Entry? {
        entries.first { $0.version == version }
    }

    /// What someone who last ran `previous` has not seen yet: the releases
    /// after it up to and including `current`, newest first.
    public func entries(after previous: AppVersion?, upTo current: AppVersion) -> [Entry] {
        entries.filter { entry in
            entry.version <= current && previous.map { entry.version > $0 } ?? (entry.version == current)
        }
    }
}
