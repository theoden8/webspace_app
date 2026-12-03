"""What TLA+ text names, read the way SANY reads it: every script under
formal/ that reads a module's text takes its comments out here.
"""


import re

_OUTSIDE = re.compile(r'\(\*|\\\*|"')
_INSIDE = re.compile(r"\(\*|\*\)")
_NOT_BREAK = re.compile(r"[^\n]")


def _blank(text):
    return _NOT_BREAK.sub(" ", text)


def code(text, *, keep_strings):
    """[text] with its comments blanked, every line break and column kept,
    so a position in it is the source's. Block comments nest. A string keeps
    its text when [keep_strings], else only its quotes, so its words name
    nothing."""
    out, i, n = [], 0, len(text)
    while i < n:
        m = _OUTSIDE.search(text, i)
        if not m:
            out.append(text[i:])
            break
        out.append(text[i:m.start()])
        i, tok = m.start(), m.group()
        if tok == "(*":
            depth, j = 0, i
            while depth or j == i:
                c = _INSIDE.search(text, j)
                if not c:
                    j = n
                    break
                depth += 1 if c.group() == "(*" else -1
                j = c.end()
            out.append(_blank(text[i:j]))
            i = j
        elif tok == "\\*":
            j = text.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        else:
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            body = text[i:j + 1]
            out.append(body if keep_strings else
                       '"' + _blank(body[1:-1]) + body[-1:])
            i = j + 1
    return "".join(out)


def line_comment(words):
    """A line of TLA+ that is a comment saying [words]."""
    return "\\* %s\n" % words
