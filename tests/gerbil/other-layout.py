# other-layout.py FILE: the Scheme of FILE laid out otherwise, on standard output: without its comments, and a line break at each place where
# there was a space or a line break, so that nearly each form begins on a line of its own. The same program. Strings keep what they have.
import re, sys

# kept: strings, |symbols|, characters; dropped: comments; the rest of what matches: space and line breaks
token = re.compile(r'("(?:\\.|[^"\\])*"|\|(?:\\.|[^|\\])*\||#\\.)|(#\|.*?\|#|;[^\n]*)|([ \n])', re.S)
text = open(sys.argv[1], encoding="utf-8", errors="surrogateescape", newline="").read()
out = token.sub(lambda m: m[1] if m[1] else "\n" if m[3] else " ", text)
sys.stdout.buffer.write(out.encode("utf-8", "surrogateescape"))
