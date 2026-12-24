import Foundation

/// Only complete formula nodes go to MathJax. Prose, including code and prices,
/// stays literal. Keep an unfinished expression behind the writing caret.
struct TopicMathStream: Encodable, Equatable {
    struct Piece: Encodable, Equatable {
        let text: String
        let math: Bool
    }
    var pieces = [Piece]()
    var caret: Bool
    var still: Bool
    var ink: String
    var hasMath: Bool { pieces.contains(where: \.math) }
    var placeholder: String { pieces.map { $0.math ? "…" : $0.text }.joined() }

    init(_ source: String, writing: Bool, caret: Bool, still: Bool = false, ink: String = "") {
        self.caret = caret
        self.still = still
        self.ink = ink
        let chars = Array(source)
        var start = 0, i = 0
        func has(_ token: String, at index: Int) -> Bool { chars[index...].starts(with: token) }
        while i < chars.count {
            if chars[i] == "\u{60}" {
                let count = chars[i...].prefix(while: { $0 == "\u{60}" }).count
                let fence = String(repeating: "\u{60}", count: count)
                i += count
                while i < chars.count && !has(fence, at: i) { i += 1 }
                i += count
                continue
            }
            let closing: String
            if has(#"\("#, at: i) { closing = #"\)"# }
            else if has(#"\["#, at: i) { closing = #"\]"# }
            else if has("$$", at: i) { closing = "$$" }
            else if chars[i] == "$" { closing = "$" }
            else {
                if chars[i] == "\\" {
                    if writing && i + 1 == chars.count { break }
                    i += 2
                } else { i += 1 }
                continue
            }
            var end = i + closing.count
            var depth = 0
            while end < chars.count {
                if depth == 0 && has(closing, at: end) { break }
                if chars[end] == "\\" { end += 2; continue }
                if chars[end] == "{" { depth += 1 }
                if chars[end] == "}" { depth = max(0, depth - 1) }
                end += 1
            }
            let price = closing == "$" && i + 1 < chars.count && chars[i + 1].isNumber
            if end >= chars.count {
                if price || !writing { i += closing.count; continue }
                break
            }
            let token = String(chars[i..<(end + closing.count)])
            if closing == "$" && (has("$$", at: end) || token.dropFirst().dropLast().contains("$")
                || (price && token.contains(where: \.isWhitespace))) {
                i += 1
                continue
            }
            guard let preview = MathPreviewAnalysis(text: token).mathText else {
                i += closing.count
                continue
            }
            if i > start { pieces.append(.init(text: String(chars[start..<i]), math: false)) }
            pieces.append(.init(text: preview, math: true))
            i = end + closing.count
            start = i
        }
        let visible = min(i, chars.count)
        if visible > start { pieces.append(.init(text: String(chars[start..<visible]), math: false)) }
    }

    var encoded: String { (try? JSONEncoder().encode(self))?.base64EncodedString() ?? "" }

    // Preserve the common DOM prefix across updates. Only newly closed spans are
    // typeset. Superseded work cannot replace a newer field or a different topic.
    static let script = """
    let previous = [], queue = window.MathJax.startup.promise;
    const cursor = document.createElement('span');
    cursor.style.cssText = 'display:inline-block;width:7px;height:14px;margin-left:3px;vertical-align:-2px;border-radius:2px';
    const pulse = cursor.animate([{opacity:1},{opacity:0.25},{opacity:1}],{duration:1000,iterations:Infinity,easing:'ease-in-out'});
    window.updateTopic = encoded => {
      const data = JSON.parse(decode(encoded));
      cursor.remove();
      let keep = 0;
      while (keep < previous.length && keep < data.pieces.length &&
             previous[keep].text === data.pieces[keep].text && previous[keep].math === data.pieces[keep].math) keep++;
      while (content.childNodes.length > keep) {
        const old = content.lastChild;
        old.remove();
      }
      for (const part of data.pieces.slice(keep)) {
        if (!part.math) { content.append(document.createTextNode(part.text)); continue; }
        const node = document.createElement('span');
        node.textContent = '…';
        content.append(node);
        queue = queue.then(async () => {
          if (!node.isConnected) return;
          const display = part.text.startsWith('$$') || part.text.startsWith('\\\\[');
          const width = !display && part.text.startsWith('$') ? 1 : 2;
          const tex = part.text.slice(width, -width);
          let svg;
          try { svg = window.MathJax.tex2svg(tex, {display}); }
          catch (error) {
            if (!error.retry) throw error;
            await error.retry;
            svg = window.MathJax.tex2svg(tex, {display});
          }
          if (node.isConnected) node.replaceChildren(svg);
        }).catch(() => { node.textContent = part.text; }).finally(() => {
          if (!node.isConnected) return;
          window.reportPreviewHeight();
        });
      }
      previous = data.pieces;
      if (data.caret) {
        cursor.style.background = data.ink;
        if (data.still) { pulse.pause(); pulse.currentTime = 0; } else pulse.play();
        content.append(cursor);
      }
      window.reportPreviewHeight();
    };
    """
}
