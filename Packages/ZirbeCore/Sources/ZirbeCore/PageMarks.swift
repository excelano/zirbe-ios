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
    public typealias Inserter = (_ html: String, _ source: String, _ href: String, _ text: String) throws -> String

    public static func page(
        _ html: String,
        marks: LinkMarks,
        codes: [ImageCodes] = [],
        inserter: Inserter = { try Klartext.insertLink(in: $0, afterImageWithSource: $1, href: $2, text: $3) },
        rewriter: Rewriter = { try Klartext.rewriteAnchors(in: $0, $1) }
    ) -> MarkedPage {
        do {
            var html = html
            for code in codes {
                for link in code.links.reversed() {
                    guard let chip = marks.qrChip(link) else { continue }
                    html = try inserter(html, code.source, link, chip.text)
                }
            }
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
