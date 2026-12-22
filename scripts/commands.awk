# Reads a shell command and prints the commands guard.sh has rules for, one per
# line, in a common form. Run it with LC_ALL=C and -v dir=DIRECTORY.
#
#   git push -u origin x    a command: no quotes, path, redirections, global
#                           options (git -C, gh -R) or text option values
#   @push BRANCH            a push to BRANCH
#   @push-current DIR<TAB>BRANCH<TAB>FROM
#                           a push of the current branch of DIR; BRANCH is
#                           set when the same command switched to it, as ?NAME
#                           when NAME may be a file (git checkout NAME). FROM is
#                           the directory where it switched
#   @push-all, @push-force  a push of every branch, a forced push
#
# Quoted text and here-document bodies are text, not commands, unless they hold
# a substitution or go to an interpreter in the same pipeline (sh -c, eval,
# python3 -c, a here-document piped to sh or saved to the script it runs...). Inside a quoted word, blanks and
# separators become the byte \002, so a word never looks like two. A
# substitution becomes the byte \003.
#
# It covers the forms an agent writes. It is not a full shell parser: aliases,
# variables that hold commands and script files are out of its reach.

BEGIN {
  B = "\002"; S = "\003"
  runner = "^(sh|bash|zsh|dash|ksh|fish|eval|source|ssh|su|python[0-9.]*|node|perl|ruby|osascript)$"
  files = "^(tee|cp|mv|rm|truncate|chmod|ln|install|dd|sed|gsed)$"
  forges = "^(git|gh|glab)$"
  prefix = "^(sudo|doas|env|command|exec|nohup|time|nice|xargs|if|then|elif|else|while|until|do|!|[{]|[A-Za-z_][A-Za-z0-9_]*=.*)$"
}
{ text = text $0 "\n" }
END {
  tokens(text, 1, 1, 0)
  # Texts found on the way are commands when an interpreter may run them.
  for (q = 1; q <= queued; q++) if (always[q] || interpreted(from[q])) { pipe = from[q]; tokens(queue[q], 1, 1, 0) }
}

function later(s, force, p) { queue[++queued] = s; always[queued] = force; from[queued] = p }
function interpreted(p) { for (; p; p = parent[p]) if (runs[p]) return 1; return 0 }
function pipeline(up) { pipe = ++pipes; parent[pipe] = up }
function inert(s) { gsub(/[ \t\r\n;&|()<>]/, B, s); return s }
function base(w) { sub(/^.*\//, "", w); return w }

function word(d) {
  if (!open[d]) return
  if (cur[d] == "case" && (!count[d] || W[d, count[d]] ~ prefix)) cases[d]++
  if (cur[d] == "esac" && !count[d] && cases[d]) cases[d]--
  if (drop[d]) { drop[d] = 0; written[cur[d]] = pipe }
  else { W[d, ++count[d]] = (cur[d] == "" ? B : cur[d]) }
  cur[d] = ""; open[d] = 0
}
function add(d, s) { cur[d] = cur[d] s; open[d] = 1 }
function finish(d) { word(d); drop[d] = 0; if (count[d]) command(d); count[d] = 0 }

# tokens reads S from I at nesting level D. With SUB it stops at the parenthesis
# that closes the substitution. It returns the position after the last one read.
function tokens(s, i, d, sub_, n, c, c2, j, k, depth, start, dash, quoted, mark, line, body, docs, up, math, first, dir0, branch0, bar) {
  up = pipe; pipeline(up); cases[d] = 0; math = 0; first = i; dir0 = dir; branch0 = branch
  n = length(s); count[d] = 0; cur[d] = ""; open[d] = 0; drop[d] = 0; depth = 0; docs = 0
  while (i <= n) {
    c = substr(s, i, 1); c2 = substr(s, i + 1, 1)
    if (c == "\\") { if (c2 != "\n") add(d, inert(c2)); i += 2; continue }
    if (c == "\047" || (c == "$" && c2 == "\047")) {
      j = i + (c == "$" ? 2 : 1); start = j
      while (j <= n && substr(s, j, 1) != "\047") j += (c == "$" && substr(s, j, 1) == "\\") ? 2 : 1
      body = substr(s, start, j - start); later(body, 0, pipe); add(d, inert(body)); i = j + 1; continue
    }
    if (c == "\"") { i = dquote(s, i + 1, d); continue }
    if (c == "$" && c2 == "(") { add(d, S); i = tokens(s, i + 2, d + 1, 1); continue }
    if (math && (c == "<" || c == ">" || c == "#")) { word(d); i++; continue }
    if (c == "#" && !open[d]) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
    if (c == "<" && c2 == "<" && substr(s, i + 2, 1) != "<") {
      word(d); j = i + 2; dash = 0; quoted = 0; mark = ""
      if (substr(s, j, 1) == "-") { dash = 1; j++ }
      while (substr(s, j, 1) ~ /[ \t]/) j++
      while (j <= n && (c = substr(s, j, 1)) !~ /[ \t\n;&|()<>]/) {
        if (c ~ /["\047\\]/) quoted = 1; else mark = mark c
        j++
      }
      docs++; M[d, docs] = mark; Q[d, docs] = quoted; T[d, docs] = dash; P[d, docs] = pipe; i = j; continue
    }
    if ((c == "&" && c2 == ">") || c == ">" || c == "<") {
      if (c != "&" && c2 == "(") { finish(d); i++; continue }
      if (cur[d] ~ /^[0-9]+$/) { cur[d] = ""; open[d] = 0 }
      word(d); i++
      while (substr(s, i, 1) ~ /[<>&|]/) i++
      drop[d] = 1; continue
    }
    if (c == "\n") {
      if (count[d] || open[d]) bar = 0
      finish(d); i++
      for (k = 1; k <= docs; k++) {
        start = i; body = ""
        while (i <= n) {
          j = i; while (j <= n && substr(s, j, 1) != "\n") j++
          line = substr(s, i, j - i); i = j + 1
          if (T[d, k]) sub(/^\t+/, "", line)
          if (line == M[d, k]) break
        }
        body = substr(s, start, i - start)
        later(body, 0, P[d, k])
        if (!Q[d, k] && (index(body, "$(") || index(body, "`"))) substitutions(body, d)
      }
      docs = 0
      if (!bar) pipeline(up)  # a pipe goes on after the end of its line
      continue
    }
    if (c == "(") {
      depth++; finish(d); pipeline(up); D[d, depth] = dir; R[d, depth] = branch
      if (!math && (c2 == "(" || (sub_ && i == first))) math = depth
      i++; continue
    }
    if (c == ")") {
      finish(d); i++
      if (cases[d] && depth == 0) { pipeline(up); continue }
      if (sub_ && depth == 0) { pipe = up; dir = dir0; branch = branch0; return i }
      if (depth > 0) { dir = D[d, depth]; branch = R[d, depth]; depth--; if (depth < math) math = 0 }
      continue
    }
    if (c == "|" && c2 != "|") { finish(d); bar = 1; i += (c2 == "&") ? 2 : 1; continue }
    if (c == ";" || c == "&" || c == "|" || c == "`") { finish(d); bar = 0; pipeline(up); i += (c == c2 && c != "`") ? 2 : 1; continue }
    if (c == " " || c == "\t" || c == "\r") { word(d); i++; continue }
    j = i + 1
    while (j <= n && substr(s, j, 1) ~ /[A-Za-z0-9_.,:\/=@%+~-]/) j++
    add(d, substr(s, i, j - i)); i = j
  }
  finish(d); pipe = up
  return i
}

# dquote reads a double-quoted string from I (after the quote).
function dquote(s, i, d, n, c, start, j, text_) {
  n = length(s); start = i; text_ = i
  add(d, "")
  while (i <= n) {
    c = substr(s, i, 1)
    if (c == "\\") { i += 2; continue }
    if (c == "\"") break
    if (c == "$" && substr(s, i + 1, 1) == "(") {
      add(d, inert(substr(s, start, i - start)) S); i = tokens(s, i + 2, d + 1, 1); start = i; continue
    }
    if (c == "`") {
      j = i + 1; while (j <= n && substr(s, j, 1) != "`") j += (substr(s, j, 1) == "\\") ? 2 : 1
      later(substr(s, i + 1, j - i - 1), 1, pipe)
      add(d, inert(substr(s, start, i - start)) S); i = j + 1; start = i; continue
    }
    i++
  }
  c = substr(s, start, i - start); gsub(/\\"/, "\"", c); add(d, inert(c))
  c = substr(s, text_, i - text_); gsub(/\\"/, "\"", c); later(c, 0, pipe)
  return i + 1
}

# substitutions reads the substitutions of an unquoted here-document body.
function substitutions(s, d, i, n, c, j) {
  n = length(s); i = 1
  while (i <= n) {
    c = substr(s, i, 1)
    if (c == "\\") { i += 2; continue }
    if (c == "$" && substr(s, i + 1, 1) == "(") { i = tokens(s, i + 2, d + 1, 1); continue }
    if (c == "`") {
      j = i + 1; while (j <= n && substr(s, j, 1) != "`") j++
      later(substr(s, i + 1, j - i - 1), 1, pipe); i = j + 1; continue
    }
    i++
  }
}

# command handles the words of one simple command.
function command(d, k, n, w, b) {
  n = count[d]
  for (k = 1; k <= n; k++) if (base(W[d, k]) ~ runner || (k == 1 && W[d, k] == ".")) runs[pipe] = 1
  if (runs[pipe]) for (k = 1; k <= n; k++) if (W[d, k] in written) runs[written[W[d, k]]] = 1
  if (W[d, 1] == "cd" || W[d, 1] == "pushd") { 
    dir = join(dir, n > 1 ? W[d, 2] : "~")
    return
  }
  # A file command counts as the command itself or after find -exec; its name
  # can also be an argument (npm install).
  for (k = 1; k <= n; k++) {
    w = W[d, k]
    if (k > 1 && w ~ /^-[InPLugds]$/) k++
    else if (w !~ prefix && !(k > 1 && w ~ /^-/)) break
  }
  if (k <= n && base(W[d, k]) ~ files) { print base(W[d, k]) rest(d, k + 1, n); return }
  for (k = 1; k <= n; k++) {
    b = base(W[d, k])
    if (W[d, k] ~ /^-(exec|execdir|ok|okdir)$/ && base(W[d, k + 1]) ~ files) { print base(W[d, k + 1]) rest(d, k + 2, n); return }
    if (b !~ forges || (k < n && base(W[d, k + 1]) ~ forges)) continue
    if (b == "git") git(d, k + 1, n)
    else forge(b, d, k + 1, n)
    return
  }
}
function rest(d, k, n, out) { for (; k <= n; k++) out = out " " W[d, k]; return out }

# join resolves a directory, or gives "" when it depends on a variable.
function join(from, to) {
  gsub(B, " ", to)
  if (to ~ /^~(\/|$)/) to = ENVIRON["HOME"] substr(to, 2)
  if (to ~ /[$~\003]/ || to == "-" || to == " ") return ""
  if (to ~ /^\//) return to
  return from == "" ? "" : from "/" to
}

function git(d, k, n, w, at, cmd, name, args, made, tracks) {
  at = dir
  for (; k <= n; k++) {
    w = W[d, k]
    if (w == "-C") { at = join(at, W[d, ++k]); continue }
    if (w ~ /^(-c|--git-dir|--work-tree|--namespace|--config-env|--super-prefix)$/) { k++; continue }
    if (w ~ /^-/) continue
    break
  }
  if (k > n) return
  cmd = W[d, k]
  if (cmd == "subtree" && W[d, k + 1] == "push" && k < n) { k++; cmd = "push" }
  print "git " cmd rest(d, k + 1, n)
  if (cmd == "push") push(d, k + 1, n, at)
  if (cmd == "switch" || cmd == "checkout") {
    name = ""; args = 0; made = (cmd == "switch")
    for (k++; k <= n; k++) {
      w = W[d, k]
      if (w == "--") return
      if (w ~ /^(-[bB]|--orphan)$/) made = 1
      if (w ~ /^(-t|--track)/) { made = 1; tracks = 1 }
      if (w !~ /^-/ && ++args == 1) name = w
    }
    if (tracks && args == 1) sub(/^[^\/]*\//, "", name)
    if (name != "" && (made || args == 1)) branch = (made ? "" : "?") name "\t" at
  }
  if (cmd == "branch" && W[d, k + 1] ~ /^(-[mM]|--move)$/ && k + 1 < n) branch = W[d, n] "\t" at
}

function push(d, k, n, at, w, seen, refs, dst, tags) {
  seen = 0; refs = 0; tags = 0
  for (; k <= n; k++) {
    w = W[d, k]
    if (w ~ /^(-o|--push-option|--receive-pack|--exec|--repo|--prefix|-P)$/) { k++; continue }
    if (w ~ /^(--all|--branches|--mirror)$/) { print "@push-all"; tags = 1; continue }
    if (w == "--tags") { tags = 1; continue }
    if (w ~ /^--force(-with-lease(=.*)?)?$/ || w ~ /^-[a-zA-Z]*f[a-zA-Z]*$/) { print "@push-force"; continue }
    if (w ~ /^-/) continue
    if (!seen) { seen = 1; continue }
    refs++
    if (w ~ /^\+/) { print "@push-force"; w = substr(w, 2) }
    if (w == ":" || w ~ /\*/) { print "@push-all"; continue }
    dst = w; sub(/^.*:/, "", dst); sub(/^(refs\/)?heads\//, "", dst)
    if (dst == "HEAD" || dst == "@" || dst == S) print "@push-current " at "\t" branch
    else if (dst != "") print "@push " dst
  }
  if (!refs && !tags) print "@push-current " at "\t" branch
}

function forge(cli, d, k, n, out, w, texts, sub1, sub2, j) {
  out = cli; j = 0
  for (; k <= n; k++) {
    w = W[d, k]
    if (w == "-R" || w == "--repo") { k++; continue }
    if (w ~ /^(-R.|--repo=)/) continue
    if (w !~ /^-/ && j < 2) { j++; if (j == 1) sub1 = w; else sub2 = w }
    if (sub1 == "pr" && (sub2 == "merge" || sub2 == "review")) {
      if (w ~ /^(-b|--body|-t|--subject|-F|--body-file|-A|--author-email|--match-head-commit)$/) { k++; continue }
      if (w ~ /^--(body|subject|body-file|author-email|match-head-commit)=/) continue
    }
    out = out " " w
  }
  if (sub1 == "pr" && sub2 == "checkout") branch = S "\t" dir  # its name is not known here
  print out
}
