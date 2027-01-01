# Cut a generated C file into its parts, so that gcc need not read all of it for each of them:
#     FILE=dir/prog.c TO=directory/ awk -f parts.awk dir/prog.c       writes directory/0/prog.c, directory/1/prog.c ...
# They begin with what comes before the first part. By #line, messages and debuggers speak of the one file.
# directory/0/text is the same without what only says where the part is in that file: so gcc makes the same of it, wherever that is.
function line(n) { return "#line " n " \"" file "\"\n" }
function next_part() {
    if (parts) { close(out); close(text) }
    out = ENVIRON["TO"] parts "/" base; text = ENVIRON["TO"] parts++ "/text"
    printf "%s%s", line(1), head > out; printf "%s", head > text
}
BEGIN { parts = 0; file = base = ENVIRON["FILE"]; sub(/.*\//, "", base); gsub(/["\\]/, "\\\\&", file) }
NR == 1 {               # all directories at once, as a process for each took longer than the rest: 0 to n if it begins with "/* PARTS=n.", n > 1
    n = $2 ~ /^PARTS=/ ? substr($2, 7) + 0 : 1; for (i = 0; i == 0 || n > 1 && i <= n; i++) dirs = dirs " " i
    system("cd \"$TO\" && mkdir" dirs)
    sub(/PARTS=[0-9]+\. /, "") }                                   # else one part more would change all the others
/^#if IN_PART\(/ { next_part(); printf "%s%s\n", line(NR), $0 > out; print "#if 1" > text; next }
{ if (parts) { print > out; print > text } else head = head $0 "\n" }
END { if (!parts) next_part() }                                    # all of it is one part
