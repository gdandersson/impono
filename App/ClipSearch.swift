import Foundation
#if SWIFT_PACKAGE
import ImponoCore
#endif

extension Kind {
    var title: String {
        switch self {
        case .text: tr(.text)
        case .image: tr(.image)
        case .code: tr(.code)
        case .link: tr(.link)
        case .color: tr(.color)
        case .file: tr(.file)
        }
    }

    var icon: String {
        switch self {
        case .text: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .color: "paintpalette.fill"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

extension Kind {
    var filterTitle: String {
        switch self {
        case .text: tr(.text)
        case .image: tr(.images)
        case .code: tr(.code)
        case .link: tr(.links)
        case .color: tr(.colors)
        case .file: tr(.files)
        }
    }
}

/// Keep the editor text intact while a category is being typed. "image" can
/// become "images", "images notes" or "imagery" without swallowing keystrokes.
struct ClipSearch {
    let filter: Kind?
    let text: String
    let hasCategory: Bool

    init(_ input: String, selected: Kind?) {
        let tokens = input.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        guard let token = tokens.first else {
            filter = selected
            text = ""
            hasCategory = false
            return
        }
        let first = String(token)
        let locale = Message.locale
        func matches(_ name: String) -> Bool {
            first.compare(name, options: [.caseInsensitive, .widthInsensitive], locale: locale) == .orderedSame
        }

        if matches(tr(.all)) || matches("all") {
            filter = nil
        } else if let kind = Kind.allCases.first(where: { kind in
            matches(kind.filterTitle) || matches(kind.title) || matches(kind.rawValue)
                || matches(kind.rawValue + "s") || (kind == .color && (matches("colour") || matches("colours")))
        }) {
            filter = kind
        } else {
            filter = selected
            text = input
            hasCategory = false
            return
        }
        text = tokens.count > 1 ? String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        hasCategory = true
    }
}
