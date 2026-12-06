// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Klartext
import ZirbeTrust

public enum MarkedPage: Equatable, Sendable {
    case page(String)
    case refused
}

public enum PageMarks {
    public typealias Rewriter = (String, (AnchorFacts) -> AnchorRewrite) throws -> String

    public static func page(
        _ html: String,
        marks: LinkMarks,
        rewriter: Rewriter = { try Klartext.rewriteAnchors(in: $0, $1) }
    ) -> MarkedPage {
        do {
            return .page(try rewriter(html) { facts in
                rewrite(marks.mark(href: facts.href, text: facts.text, holdsElement: facts.holdsElement, holdsImage: facts.holdsImage))
            })
        } catch {
            return .refused
        }
    }

    public static func rewrite(_ mark: LinkMark) -> AnchorRewrite {
        switch mark {
        case .leave: .leave
        case .red(let host): .mark(after: host.map { " (\($0))" })
        case .lock: .lock
        case .asAddress(let shown, let red): .replaceText(shown, marked: red)
        }
    }
}
