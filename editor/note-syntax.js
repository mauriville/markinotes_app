export const inlineMath = /^\$(?![\s$])((?:\\.|[^$\\\n])+?)\$(?![\d$])/;
export const noteTag = /^#[\p{L}\p{N}_/-]*[\p{L}_][\p{L}\p{N}_/-]*/u;
export const noteComment = /^%%[\s\S]*?%%/;
export const wikiLink = /^\[\[([^\]\n]+)\]\]/;
export const fileEmbed = /^!\[\[([^|\]\n]+\.[^./|\]\s]+)(?:\|(\d{1,4})(?:x(\d{1,4}))?)?\]\]/i;
export const imagePath = /\.(?:png|jpe?g|webp|gif|svg|avif|heic|heif|bmp|ico|tiff?)$/i;
export const footnoteRef = /^\[\^([\w-]+)\](?!:)/;

const highlightDelimiter = { resolve: "Highlight", mark: "HighlightMark" };
export const highlightSyntax = {
  defineNodes: ["Highlight", "HighlightMark"],
  parseInline: [{
    name: "Highlight",
    before: "Emphasis",
    parse(context, code, pos) {
      if (code !== 61 || context.char(pos + 1) !== 61) return -1;
      const before = context.slice(pos - 1, pos);
      const after = context.slice(pos + 2, pos + 3);
      return context.addDelimiter(highlightDelimiter, pos, pos + 2, /\S/.test(after), /\S/.test(before));
    }
  }]
};

export const noteSyntax = {
  defineNodes: ["NoteMath", "NoteDisplayMath", "NoteTag", "NoteComment", "NoteCommentBlock", "WikiLink",
    "WikiImage", "WikiAttachment", "FootnoteReference", "NoteInlineHTML"],
  parseInline: [{
    name: "NoteSyntax",
    before: "HTMLTag",
    parse(cx, code, pos) {
      if (![33, 36, 35, 37, 60, 91].includes(code)) return -1;
      const source = cx.slice(pos, cx.end);
      let type, match;
      if (code === 36) {
        match = inlineMath.exec(source);
        if (match && /\s$/.test(match[1])) return -1;
        type = "NoteMath";
      } else if (code === 35) {
        if (pos !== cx.offset && !/\s/.test(cx.slice(pos - 1, pos))) return -1;
        match = noteTag.exec(source);
        type = "NoteTag";
      } else if (code === 37) {
        match = noteComment.exec(source);
        type = "NoteComment";
      } else if (code === 60) {
        match = /^<(u|kbd|sup|sub|mark|small|abbr|span|b|i|strong|em|s|del|ins)\b[^>\n]*>.*?<\/\1\s*>|^<(?:br|img)\b[^>\n]*>/i.exec(source);
        type = "NoteInlineHTML";
      } else if (code === 33) {
        match = fileEmbed.exec(source);
        if (match && /\.md$/i.test(match[1])) return -1;
        type = match && imagePath.test(match[1]) ? "WikiImage" : "WikiAttachment";
      } else {
        match = wikiLink.exec(source) || footnoteRef.exec(source);
        type = source.startsWith("[^") ? "FootnoteReference" : "WikiLink";
      }
      return match ? cx.addElement(cx.elt(type, pos, pos + match[0].length)) : -1;
    }
  }],
  parseBlock: [{
    name: "NoteDelimitedBlock",
    before: "FencedCode",
    parse(cx, line) {
      const opening = line.text.slice(line.pos).trimEnd();
      const delimiter = opening.slice(0, 2);
      if (delimiter !== "$$" && delimiter !== "%%") return false;
      if (delimiter === "%%" && noteComment.test(opening) && !opening.endsWith("%%")) return false;
      const from = cx.lineStart + line.pos;
      if (!(opening.length > 3 && opening.endsWith(delimiter))) {
        while (cx.nextLine() && line.text.slice(line.pos).trim() !== delimiter) {
          // Delimited blocks can include blank lines.
        }
      }
      const to = cx.lineStart + line.text.length;
      cx.addElement(cx.elt(delimiter === "$$" ? "NoteDisplayMath" : "NoteCommentBlock", from, to));
      cx.nextLine();
      return true;
    },
    endLeaf(_cx, line) { return /^(?:\$\$|%%\s*$)/.test(line.text.slice(line.pos)); }
  }]
};
