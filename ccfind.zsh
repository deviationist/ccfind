# Absolute path to this file — captured at source time so the fzf preview
# subshell can source us back in to call _ccfind_preview without hardcoding.
typeset -g _CCFIND_SOURCE="${${(%):-%x}:A}"

# ---- colour ----------------------------------------------------------------
# One seam for every SGR ccfind emits. Colour is OFF when stdout is not a
# terminal, so a piped or redirected run stays byte-plain and greppable (the
# test suite leans on exactly that); $CCFIND_COLOR=always|never forces it
# either way — `always` is what the README-SVG generator uses — and NO_COLOR
# (https://no-color.org) wins over the auto case.
#
# The palette sticks to the 8 basic ANSI colours rather than 256-colour codes,
# so it inherits whatever the terminal theme has decided those mean instead of
# fighting it. Roles, not decoration: the label colour is the one thing that
# says local-profile (cyan) vs remote-host (magenta) at a glance, and the hit
# colour is what makes a snippet show *why* the session matched.
#
# Assigns into its caller's scope: every _CCF_* name is declared `local` in
# ccfind, so nothing here leaks into the interactive shell. Keep that `local`
# list in sync with the names set below.
function _ccfind_colors() {
  local on=0
  case "${CCFIND_COLOR:-auto}" in
    always) on=1 ;;
    never)  on=0 ;;
    *)      [[ -z "${NO_COLOR:-}" && -t 1 ]] && on=1 ;;
  esac
  if (( on )); then
    _CCF_OFF=$'\033[0m'    _CCF_DIM=$'\033[2m'     _CCF_TS=$'\033[1m'
    _CCF_PROF=$'\033[36m'  _CCF_HOST=$'\033[35m'   _CCF_SNIP=$'\033[2m'
    _CCF_HIT=$'\033[1;33m' _CCF_CMD=$'\033[32m'    _CCF_KEY=$'\033[1m'
    _CCF_WARN=$'\033[33m'  _CCF_ERR=$'\033[31m'   _CCF_TITLE=$'\033[1m'
    _CCF_RUN=$'\033[1;32m' _CCF_RECENT=$'\033[1;33m'
  else
    _CCF_OFF='' _CCF_DIM='' _CCF_TS='' _CCF_PROF='' _CCF_HOST='' _CCF_SNIP=''
    _CCF_HIT='' _CCF_CMD='' _CCF_KEY='' _CCF_WARN='' _CCF_ERR='' _CCF_TITLE=''
    _CCF_RUN='' _CCF_RECENT=''
  fi
}

# _ccfind_hl <text> <query> <ctx> [<case-sensitive>] — wrap every occurrence of
# <query> in <text> with the hit colour, restoring <ctx> (the colour the run
# sits inside) after each one, and print the result. Matching folds case unless
# arg 4 is 1, so the highlight marks exactly what the grep matched on.
#
# Literal, not regex — the search itself is literal, and a query may well hold
# glob metacharacters. `${hay%%$q*}` is the trick: a parameter expanded into
# a pattern position is NOT itself re-read as a pattern in zsh, so $q matches
# verbatim while the `*` written here stays a wildcard; `%%` takes the longest
# suffix, leaving the shortest prefix = the first occurrence.
function _ccfind_hl() {
  local s="$1" q="$2" ctx="$3" cs="${4:-0}" out="" pre rest hay lq
  if [[ -z "$s" || -z "$q" || -z "$_CCF_HIT" ]]; then print -rn -- "$s"; return; fi
  (( cs )) && lq="$q" || lq="${(L)q}"
  rest="$s"
  while [[ -n "$rest" ]]; do
    if (( cs )); then
      hay="$rest"
    else
      hay="${(L)rest}"
      (( ${#hay} == ${#rest} )) || break    # a case fold that changed the length
    fi                                      # (non-ASCII) breaks the 1:1 index map
    pre="${hay%%$lq*}"
    (( ${#pre} == ${#hay} )) && break        # no further occurrence
    out+="${rest[1,${#pre}]}${_CCF_HIT}${rest[${#pre}+1,${#pre}+${#lq}]}${_CCF_OFF}${ctx}"
    rest="${rest[${#pre}+${#lq}+1,-1]}"
  done
  print -rn -- "$out$rest"
}

# Strip SGR runs from a string. fzf --ansi returns a selected line with the
# escapes it parsed already removed, so this is a no-op on that path — but the
# picker is fed *coloured* rows, and a row that ever came back carrying escapes
# would turn a profile label into an unknown host (i.e. an ssh attempt at a
# machine named "\033[36mwork"). Cheap enough to rule out rather than trust.
# Written as a loop, not a glob: the `#` quantifier needs extended_glob, which
# ccfind deliberately does not turn on.
function _ccfind_strip_sgr() {
  local s="$1" out="" pre
  while [[ "$s" == *$'\033['* ]]; do
    pre="${s%%$'\033['*}"; out+="$pre"
    s="${s#*$'\033['}"; s="${s#*m}"
  done
  print -rn -- "$out$s"
}

# ---- age -------------------------------------------------------------------
# "when" and "how long ago" are different questions. The mtime answers the
# first and is what you want once you know which session you mean; the age
# answers the second and is what you want while scanning a list, where doing
# date arithmetic in your head is the whole cost. Both come off the epoch the
# record already carries, so showing them together costs nothing but columns.

# _ccfind_now — the clock, as one seam. $CCFIND_NOW freezes it, which is what
# lets the tests and the README-SVG generator produce the same bytes twice.
function _ccfind_now() {
  [[ -n "${CCFIND_NOW:-}" ]] && { print -rn -- "$CCFIND_NOW"; return 0 }
  zmodload -F zsh/datetime p:EPOCHSECONDS 2>/dev/null
  if [[ -n "${EPOCHSECONDS:-}" ]]; then print -rn -- "$EPOCHSECONDS"
  else                                  print -rn -- "$(date +%s)"; fi
}

# _ccfind_rel <epoch> <now> — render an age: "just now", "42m ago", "5h ago".
#
# One unit, always, and truncated rather than rounded: this column is scanned,
# not read, so "1h ago" beats "1h 12m ago" and a row must never claim to be
# newer than it is. Months and years are the average-length kind — an age past
# a month is being read as "ages ago", not as a date.
#
# A remote hit carries the *host's* epoch, so a host whose clock runs fast makes
# the delta negative. No clamp is needed for that: the first bucket is `d < 60`,
# which a negative delta satisfies, so a fast clock reads "just now" — which is
# what it should say — rather than "-1m ago".
function _ccfind_rel() {
  local -i now="$2" d
  [[ "$1" == <-> ]] || return 0        # no epoch (or not a number): no age
  (( d = now - $1 ))
  if   (( d <       60 )); then print -rn -- "just now"
  elif (( d <     3600 )); then print -rn -- "$(( d / 60 ))m ago"
  elif (( d <    86400 )); then print -rn -- "$(( d / 3600 ))h ago"
  elif (( d <   604800 )); then print -rn -- "$(( d / 86400 ))d ago"
  elif (( d <  2592000 )); then print -rn -- "$(( d / 604800 ))w ago"
  elif (( d < 31536000 )); then print -rn -- "$(( d / 2592000 ))mo ago"
  else                          print -rn -- "$(( d / 31536000 ))y ago"
  fi
}

# _ccfind_claude_profiles — print "<label>\t<dir>" for every profile
# claude-profile knows about, or nothing if it is not installed here.
#
# The other way to be multi-profile. `claude-profile list` prints exactly
# "<name>\t<dir>[\tactive]", which is already the shape ccfind wants, and it is
# porcelain claude-profile keeps byte-identical for consumers — so this parses
# the sanctioned interface rather than reaching into its config.json.
#
# Three ways to reach it, in order of how much they can be trusted to exist:
# an explicit $CCFIND_PROFILE_CMD; the command itself, which in an interactive
# shell is the function claude-profile.zsh defines; and finally the .py at the
# conventional install paths — needed because the remote worker runs `zsh -f`,
# where no rc has run and no function exists (the same reason ccfind itself has
# to be found by path out there).
function _ccfind_claude_profiles() {
  local out=""
  if [[ -n "${CCFIND_PROFILE_CMD:-}" ]]; then
    out="$(${(z)CCFIND_PROFILE_CMD} list 2>/dev/null)"
  fi
  if [[ -z "$out" ]] && (( ${+commands[claude-profile]} + ${+functions[claude-profile]} )); then
    out="$(claude-profile list 2>/dev/null)"
  fi
  if [[ -z "$out" ]] && command -v python3 >/dev/null 2>&1; then
    local _c
    for _c in "${CCFIND_PROFILE_PATH:-}" "$HOME/claude-profile/claude-profile.py" \
              "$HOME/.zsh/claude-profile/claude-profile.py" \
              "$HOME/.config/claude-profile/claude-profile.py"; do
      [[ -n "$_c" && -r "$_c" ]] || continue
      out="$(python3 "$_c" list 2>/dev/null)" && [[ -n "$out" ]] && break
    done
  fi
  print -rn -- "$out"
}

# _ccfind_json_str <text> — print <text> as a JSON string literal, quotes and
# all. Everything JSON forbids raw inside a string, escaped in the one order
# that works: backslashes first (or every escape added below would be escaped
# again), then quotes, then the whitespace controls by name, then whatever
# control characters are left dropped — a path may legally contain any of them,
# and one unescaped byte would make the whole document unparseable.
# UTF-8 passes through untouched: JSON strings are Unicode, \u escapes optional.
function _ccfind_json_str() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//[[:cntrl:]]/}"
  print -rn -- "\"$s\""
}

# ---- session title -----------------------------------------------------------
# The name `claude --resume` lists a session under. Claude Code appends it to the
# transcript as a record of its own, re-written as the session goes on, so the
# LAST one is current. Three kinds, most deliberate first:
#
#   {"type":"custom-title","customTitle":"…"}   /rename — what you called it
#   {"type":"ai-title","aiTitle":"…"}           generated, the usual case
#   {"type":"summary","summary":"…"}            what older versions wrote instead
#
# Matching `"type":"ai-title"` unescaped is safe against a transcript that merely
# *mentions* the string: inside a JSON string value its quotes are escaped (\"),
# so only a real top-level record can match.
#
# awk, not jq or python: this also runs in the remote worker's POSIX fallback on
# hosts that have neither, and the selection plus the de-escaping is one pass.
# The value is decoded just far enough to be a single TSV-safe line — the common
# escapes undone, control escapes turned into spaces, \uXXXX dropped (Claude Code
# writes non-ASCII raw, so in practice that is only control characters).
# Kept free of single quotes: the worker receives it ${(qq)}-quoted.
typeset -g _CCFIND_TITLE_AWK='
index($0, "\"type\":\"custom-title\"") { c = $0; next }
index($0, "\"type\":\"ai-title\"")     { a = $0; next }
index($0, "\"type\":\"summary\"")      { s = $0; next }
END {
  if (c != "")      { l = c; k = "customTitle" }
  else if (a != "") { l = a; k = "aiTitle" }
  else if (s != "") { l = s; k = "summary" }
  else exit
  key = "\"" k "\":\""
  p = index(l, key); if (!p) exit
  r = substr(l, p + length(key)); out = ""
  while (length(r) > 0) {
    ch = substr(r, 1, 1)
    if (ch == "\"") break
    if (ch == "\\") {
      n = substr(r, 2, 1)
      if (n == "u")                             { r = substr(r, 7); continue }
      if (n == "n" || n == "t" || n == "r" || n == "b" || n == "f") out = out " "
      else                                        out = out n
      r = substr(r, 3); continue
    }
    out = out ch; r = substr(r, 2)
  }
  gsub(/[[:cntrl:]]/, " ", out)
  print out
}'

# _ccfind_title <file> — print the session's current title, or nothing. The grep
# narrows a multi-megabyte transcript to its handful of title records before awk
# sees a byte of it.
function _ccfind_title() {
  grep -E '"type":"(custom-title|ai-title|summary)"' -- "$1" 2>/dev/null \
    | awk "$_CCFIND_TITLE_AWK"
}

# The directory a session resumes from. Claude Code files a transcript under a
# project dir named after a cwd (every non-alphanumeric character flattened to
# "-"), and `claude --resume` finds it only from a directory with that name. The
# first "cwd" a transcript records is normally that directory. It is not when
# the session changed directory (`/cd`, or the transcript moved after its
# directory was renamed): the transcript now sits under the new name while its
# early records still name the old directory, which may no longer exist. So the
# rule is the first recorded cwd that flattens to the project dir's name, and
# only when none does (a long path Claude Code shortened, say) the first cwd.
#
# Input: grep -o '"cwd":"…"' lines; -v d=<project dir name>. awk, for the same
# reason as the title parser: the remote worker's POSIX fallback runs it too.
# When the first line matches, awk exits there and grep stops on the closed
# pipe, so the usual case reads no further than it did before.
# Kept free of single quotes: the worker receives it ${(qq)}-quoted.
typeset -g _CCFIND_CWD_AWK='
{ v = substr($0, 8, length($0) - 8) }
NR == 1 { first = v }
{ e = v; gsub(/[^a-zA-Z0-9]/, "-", e); if (e == d) { print v; hit = 1; exit } }
END { if (!hit && first != "") print first }'

# _ccfind_cwd <transcript> — print the directory to resume it from (rule above),
# or nothing when the transcript records no cwd.
function _ccfind_cwd() {
  grep -o '"cwd":"[^"]*"' -- "$1" 2>/dev/null | awk -v d="${1:h:t}" "$_CCFIND_CWD_AWK"
}

# Render the last few user/assistant messages of a transcript file for the
# fzf preview pane. Defined at top level (not nested in ccfind) so the
# preview subshell can source-and-call it cleanly.
#
# args: <host> <file>  — host "local" reads the file directly; any other
# host fetches the transcript over ssh into $CCFIND_PV_CACHE (one fetch per
# session per ccfind invocation, then reused while toggling the preview).
# Single-arg form `_ccfind_preview <file>` is accepted and treated as local.
function _ccfind_preview() {
  # <host> <transcript> [<where it is running>] — the third is the picker's
  # field 12, empty unless the session was running when the search ran.
  local host="$1" f="$2" running="${3:-}"
  if [[ -z "$f" ]]; then f="$host"; host="local"; fi
  local label="$f"
  # Local if the host tag is "local" or one of the configured profile labels
  # (passed in via CCFIND_LOCAL_LABELS); otherwise it's a remote host to ssh to.
  local -a _locals=(local ${(s: :)CCFIND_LOCAL_LABELS})
  if [[ -n "$host" && ${_locals[(Ie)$host]} -eq 0 ]]; then
    label="$host:$f"
    local cdir="${CCFIND_PV_CACHE:-${TMPDIR:-/tmp}}"
    local cache="$cdir/ccfind-pv-${host//\//_}-${f:t}"
    if [[ ! -s "$cache" ]]; then
      command ssh -o BatchMode=yes -o ConnectTimeout=6 -- "$host" \
        "cat ${(q)f}" >"$cache" 2>/dev/null
    fi
    [[ -s "$cache" ]] || { echo "preview: cannot fetch $label"; return 0; }
    f="$cache"
  fi
  [[ -r "$f" ]] || { echo "preview: cannot read $label"; return 0; }
  # The preview only ever renders into fzf's pane, so it colours unconditionally
  # (its stdout is a pipe — the -t 1 rule the rest of the tool uses would switch
  # colour off exactly where it is wanted). NO_COLOR is still honoured, here and
  # in the python below.
  if [[ -n "${NO_COLOR:-}" ]]; then
    printf '%s\n' "$label"
    [[ -n "$running" ]] && printf '● %s\n' "$running"
  elif [[ "$label" == *:* && "$label" != "$f" ]]; then
    printf '\033[35m%s\033[0m\033[2m:\033[0m\033[1m%s\033[0m\n' "${label%%:*}" "${label#*:}"
    [[ -n "$running" ]] && printf '\033[1;32m● %s\033[0m\n' "$running"
  else
    printf '\033[1m%s\033[0m\n' "$label"
    [[ -n "$running" ]] && printf '\033[1;32m● %s\033[0m\n' "$running"
  fi
  printf '\n'
  if ! command -v python3 >/dev/null 2>&1; then
    tail -n 40 -- "$f" 2>/dev/null
    return 0
  fi
  python3 - "$f" <<'PYEOF'
import sys, json
try:
    with open(sys.argv[1], encoding='utf-8', errors='replace') as fh:
        lines = fh.readlines()
except Exception as e:
    print(f"preview error: {e}")
    sys.exit(0)

import os

# Colour is on unless NO_COLOR: this renders into fzf's preview pane, never
# into a pipe a script would parse.
_C = "NO_COLOR" not in os.environ
def sgr(code):
    return f"\033[{code}m" if _C else ""
BOLD, DIM, RESET = sgr(1), sgr(2), sgr(0)
USERC, ASSTC = sgr("1;36"), sgr("1;35")   # cyan / magenta role labels
HIT = sgr("1;33")                          # the search term, as in the list

# The query ccfind matched on, so the preview can show *where* it hit rather
# than leaving you to spot it. Empty for a no-query listing. CCFIND_PV_CASE is
# the resolved case mode of the run that produced the hit ("1" = case-sensitive),
# so the preview marks exactly what the grep matched and not a near-miss.
QUERY = os.environ.get("CCFIND_PV_QUERY", "")
CASE = os.environ.get("CCFIND_PV_CASE", "") == "1"


def hl(text, ctx=""):
    """Wrap occurrences of QUERY in the hit colour, restoring `ctx` after each —
    the literal-substring twin of the shell's _ccfind_hl. Folds case unless the
    run was case-sensitive."""
    if not QUERY or not HIT:
        return text
    if CASE:
        hay, lq = text, QUERY
    else:
        hay, lq = text.lower(), QUERY.lower()
        if len(hay) != len(text) or len(lq) != len(QUERY):
            return text        # a case fold changed the length: indices no longer map
    out, i = [], 0
    while True:
        j = hay.find(lq, i)
        if j < 0:
            break
        out.append(text[i:j])
        out.append(HIT + text[j:j + len(lq)] + RESET + ctx)
        i = j + len(lq)
    out.append(text[i:])
    return "".join(out)


MAX_MSGS = 8       # show this many most-recent user+assistant messages
MAX_CHARS = 1200   # per-message text cap

records = []
for line in lines:
    try:
        m = json.loads(line)
    except Exception:
        continue
    t = m.get("type")
    if t not in ("user", "assistant"):
        continue
    msg = m.get("message") if isinstance(m.get("message"), dict) else {}
    content = msg.get("content")
    parts = []
    if isinstance(content, str):
        parts.append(content)
    elif isinstance(content, list):
        for b in content:
            if not isinstance(b, dict):
                continue
            bt = b.get("type")
            if bt == "text":
                parts.append(b.get("text", ""))
            elif bt == "tool_use":
                parts.append(f"{DIM}[tool: {b.get('name','?')}]{RESET}")
            elif bt == "tool_result":
                parts.append(f"{DIM}[tool result]{RESET}")
            elif bt == "thinking":
                continue  # internal reasoning — skip
            else:
                parts.append(f"{DIM}[{bt}]{RESET}")
    text = "\n".join(p for p in parts if p).strip()
    if not text:
        continue
    if len(text) > MAX_CHARS:
        text = text[:MAX_CHARS] + f"{DIM}…[truncated]{RESET}"
    records.append((t, text))

# The session's name, as `claude --resume` lists it: the last title record of
# the most deliberate kind (/rename, then generated, then legacy summary) — the
# same choice _CCFIND_TITLE_AWK makes for the list.
title = ""
for kind, key in (("custom-title", "customTitle"), ("ai-title", "aiTitle"), ("summary", "summary")):
    for line in reversed(lines):
        if f'"type":"{kind}"' not in line:
            continue
        try:
            title = json.loads(line).get(key) or ""
        except Exception:
            continue
        if title:
            break
    if title:
        break
if title:
    print(f"{BOLD}{hl(' '.join(str(title).split()), BOLD)}{RESET}\n")

total = len(records)
records = records[-MAX_MSGS:]
if not records:
    print(f"{DIM}(no user/assistant messages with text content){RESET}")
    sys.exit(0)

# How much of the session you are actually looking at — without this the pane
# reads like the whole transcript.
shown = f"last {len(records)} of {total} messages" if total > len(records) \
        else f"{total} message" + ("s" if total != 1 else "")
print(f"{DIM}{shown}{RESET}\n")

for t, text in records:
    label, col = ("USER", USERC) if t == "user" else ("ASSISTANT", ASSTC)
    print(f"{col}── {label} ──{RESET}")
    print(hl(text))
    print()
PYEOF
}

# Tab-bar helpers for the optional per-host picker views (CCFIND_TABS=1,
# multi-host mode, fzf ≥ 0.45). fzf has no native tabs — this emulates them
# with transform bindings: Tab/Shift-Tab rotate a 1-based index in a state
# dir and emit a reload(...)+change-header{...} action chain back to fzf.
# State dir layout: views (one name per line), cur (current index), help
# (static key-hint text), view-<i>.rows (per-view fzf input, same TSV).
function _ccfind_tab_header() {
  local dir="$1"
  local -a v; v=("${(@f)$(<"$dir/views")}")
  local cur; cur="$(<"$dir/cur")"
  local out="" i
  for (( i = 1; i <= ${#v}; i++ )); do
    if (( i == cur )); then
      out+=$'\033[1;7m '"${v[i]}"$' \033[0m '
    else
      out+=$'\033[2m '"${v[i]}"$' \033[0m '
    fi
  done
  print -rn -- "$out $(<"$dir/help")"
}

function _ccfind_tab_shift() {
  local dir="$1" step="${2:-1}"
  local -a v; v=("${(@f)$(<"$dir/views")}")
  local n=${#v}
  local cur; cur="$(<"$dir/cur")"
  cur=$(( (cur - 1 + step + n) % n + 1 ))
  print -r -- "$cur" >"$dir/cur"
  print -rn -- "reload(cat -- ${(q)dir}/view-$cur.rows)+change-header{$(_ccfind_tab_header "$dir")}+first"
}

# ccfind — search Claude Code session transcripts across working dirs.
#
# `claude --resume` only lists sessions whose cwd matches the current dir, so
# past conversations feel siloed. Every session is actually a .jsonl transcript
# under ~/.claude/projects/<encoded-cwd>/<session-id>.jsonl — this greps the
# whole tree (or a chosen subtree), newest first, and either drops into an
# fzf picker (default when fzf + TTY are available) or prints the exact
# resume command for each hit.
#
#   ccfind <text...>            literal, case-insensitive search of all sessions
#   ccfind -d <dir> <text...>   only sessions whose cwd is <dir> or below it
#   ccfind -d . <text...>       scope to the current directory's subtree
#   ccfind -x <text...>         only sessions whose cwd is EXACTLY $PWD —
#                               no subdirectories (`-x -d <dir>` for another dir)
#   ccfind -s <text...>         match case-sensitively; -I forces insensitive
#   ccfind -S <text...>         smart-case: sensitive only if <text> has a capital
#   ccfind [-d <dir>]           no query → list the most recent sessions
#   ccfind -N <text...>         force the flat-list output (skip the picker)
#   ccfind -t <text...>         resume inside a tmux session (-T: in this
#                               terminal; CCFIND_TMUX=1 makes -t the default)
#   ccfind -r <text...>         also search the configured remote hosts
#   ccfindr <text...>           alias for `ccfind -r` (defined in ~/.zshrc)
#   ccfind -l <text...>         force local only (trumps -r / -H)
#   ccfind -H "host-a host-b" ... search these ssh hosts (implies remote,
#                               overrides CCFIND_HOSTS)
#   ccfind -R <text...>         search the hosts INSTEAD of local, not as well
#                               (`ccfind -R -H box1` → that one host alone)
#   ccfind <profile> <text...>  scope the LOCAL search to one CCFIND_PROFILES
#   ccfind -p <profile> <text>  profile (e.g. `ccfind work foo`); omit it to
#                               search every configured profile at once
#
# Case matching (CCFIND_CASE, env or the .env beside this file) picks the
# default the flags then override per call: `insensitive` (the default, and what
# ccfind has always done), `sensitive`, or `smart` — insensitive until the query
# itself carries a capital, the convention rg/fzf/vim share. Smart is resolved
# once, against the query, BEFORE any host is dialled, so every machine in a
# fan-out matches identically instead of each re-reading the query for itself.
#
# Multi-host search (opt-in per call): set CCFIND_HOSTS to a space/comma-
# separated list of ssh aliases (exported, or in the .env beside this file), then pass
# -r/--remote — or use the ccfindr alias — to fan the same search out to
# each host's ~/.claude/projects in parallel — the grep runs remotely, only
# per-hit metadata comes back. Remote hits are merged newest first with the
# local ones and get a host column; Enter resumes over `ssh -t <host>`, asking
# that host's own ccfind to --resume it (via an interactive shell, so PATH and
# any `claude` wrapper apply), and the → preview fetches the remote transcript
# on demand.
# Without -r/-H (the default) the search is purely local. Those two WIDEN the
# search — the hosts are added to it, never substituted for it — so the third
# scope, "that machine and not this one", is -R/--remote-only: it takes the same
# host list from -H or CCFIND_HOSTS and drops the local half. -R and -l are the
# two exclusions and cannot be combined; -R with no host to dial is an error, not
# an empty list.
# Remote resume is overridable: set CCFIND_REMOTE_RESUME to a command/function and
# ccfind calls `<cmd> <host> <cwd> <session-id>` instead of its built-in ssh — e.g.
# to attach the session inside tmux/screen so it survives a dropped connection.
# Bonus (multi-host + picker only): CCFIND_TABS=1 adds per-host tab views —
# Tab/Shift-Tab cycle All → local → <host>, shown as a bar in the header
# (needs fzf ≥ 0.45; silently ignored below that).
#
# Resuming never starts a second claude on a session that is already running:
# ccfind offers to attach to its tmux pane, or refuses (-f overrides). And with
# -t, or CCFIND_TMUX=1 as the machine's default, a session that is not running
# opens in a tmux session named after the hit. tmux is optional throughout; a
# session on another machine follows that machine's setting. `ccfind --resume
# <id>` does all of this for one session without a search.
#
# In the picker: ↑/↓ navigates, Enter cds to the session's recorded cwd
# (when different from $PWD) and runs `claude --resume <id>`, → opens a
# preview of the session's last user+assistant messages (← / Esc-the-preview
# hides it again), Esc cancels.
# Set CCFIND_INTERACTIVE=0 to make the flat list the persistent default.
function ccfind() {
  emulate -L zsh   # consistent zsh defaults (glob qualifiers) regardless of caller
  setopt local_options no_notify no_monitor   # silent background ssh fan-out
  local max="${CCFIND_MAX:-10}"
  local scope="" exact=0
  local interactive="${CCFIND_INTERACTIVE:-1}" interactive_forced=0
  local hosts_override="" local_only=0 remote=0 remote_only=0 prof_filter="" color_override=""
  local emit="" verbose=0 case_override="" tmux_override=""
  # `--resume <id>`: skip the search and resume that one session (see the
  # resuming section). --cfgdir/--cwd/--as/--from-tmux are what a machine that
  # found the session hands the machine it lives on; a person needs none of them.
  local resume_id="" resume_cfgdir="" resume_cwd="" resume_as="" from_tmux=0 resume_force=0
  local running_only=0
  # -a/--all: also list Remote Control server sessions (see anchors below).
  # Resolved after the config is read: -a, else what the caller said over ssh
  # (CCFIND_SHOW_ALL), else this machine's CCFIND_HIDE_RC (default 1 = hide).
  local show_all=0 show_all_flag=0
  # A real tab for building run_info keys: zsh does NOT expand $'\t' inside an
  # associative-array subscript, so a key spelled with it would hold the six
  # characters $'\t' instead (it still "works" until anything splits the key).
  local _T=$'\t'
  # Every colour slot _ccfind_colors fills. Declared local here (it assigns into
  # its caller's scope) so no SGR variable ever leaks into the interactive shell.
  local _CCF_OFF _CCF_DIM _CCF_TS _CCF_PROF _CCF_HOST _CCF_SNIP _CCF_HIT \
        _CCF_CMD _CCF_KEY _CCF_WARN _CCF_ERR _CCF_TITLE _CCF_RUN _CCF_RECENT
  # The fields a parsed row unpacks into, and the search scope — declared here
  # because the parser and the emitter below close over them and are defined
  # (and called) before the code that fills them in.
  local _f _id _cwd _ts _snippet _host _profile _cfgdir _path _epoch _title _rest
  local abs="" enc="" query=""

  while [[ "$1" == -* ]]; do
    case "$1" in
      -d|--dir) scope="$2"; shift 2 ;;
      -x|--exact) exact=1; shift ;;
      -n|--max) max="$2"; shift 2 ;;
      -i|--interactive) interactive=1; interactive_forced=1; shift ;;
      -N|--no-interactive) interactive=0; shift ;;
      -r|--remote) remote=1; shift ;;
      -R|--remote-only) remote=1; remote_only=1; shift ;;
      -l|--local) local_only=1; shift ;;
      -H|--hosts) hosts_override="$2"; shift 2 ;;
      -p|--profile) prof_filter="$2"; shift 2 ;;
      -s|--case-sensitive) case_override=sensitive; shift ;;
      -I|--ignore-case) case_override=insensitive; shift ;;
      -S|--smart-case) case_override=smart; shift ;;
      -t|--tmux) tmux_override=1; shift ;;
      -T|--no-tmux) tmux_override=0; shift ;;
      --resume) resume_id="$2"; shift 2 ;;
      --cfgdir) resume_cfgdir="$2"; shift 2 ;;
      --cwd) resume_cwd="$2"; shift 2 ;;
      --as) resume_as="$2"; shift 2 ;;
      --from-tmux) from_tmux=1; shift ;;
      -f|--force) resume_force=1; shift ;;
      --running) running_only=1; shift ;;
      -a|--all) show_all_flag=1; shift ;;
      # Asked by another machine before it hands this one a --resume: a ccfind
      # too old to know the option rejects this one too, exits non-zero, and the
      # caller falls back to the resume command it always used.
      --capabilities) print -r -- resume; return 0 ;;
      -C|--no-color|--no-colour) color_override=never; shift ;;
      -j|--json) emit=json; shift ;;
      --tsv) emit=tsv; shift ;;
      -v|--verbose) verbose=1; shift ;;
      -h|--help)
        echo "usage: ccfind [-d <dir>] [-x] [-n <max>] [-i|-N] [-s|-I|-S] [-t|-T] [-r|-R|-l] [-H <hosts>] [-p <profile>] [-a] [-C] [-v] [-j|--tsv] [<profile>] [text...]"
        echo "       ccfind [-H <host>] [-t|-T] [-f] --resume <session-id>"
        echo "       ccfind --running [-r|-H <hosts>] [text...]"
        echo "  -d <dir> scopes to that dir AND everything below it; -x/--exact narrows to"
        echo "  that one dir only (no subdirectories), and defaults the dir to \$PWD"
        echo "  matching is case-insensitive by default: -s/--case-sensitive forces case to"
        echo "  matter, -I/--ignore-case forces it not to, -S/--smart-case makes it matter"
        echo "  only when the query itself has a capital (CCFIND_CASE sets the default)"
        echo "  -t/--tmux resumes inside a tmux session, -T/--no-tmux in the current terminal"
        echo "  (CCFIND_TMUX=1 makes -t the default; tmux is optional and never assumed)"
        echo "  --resume <id> resumes that session without searching (-H <host> --resume <id>"
        echo "  asks that host). A session that is already running is never started twice:"
        echo "  ccfind offers to attach to its tmux pane, or refuses; -f/--force starts it anyway"
        echo "  markers: green ● = running right now, yellow ● (○ without colour) = active in the"
        echo "  last CCFIND_RECENT minutes (default 15; 0 = off). --running lists only running sessions"
        echo "  the session a \`claude remote-control\` server keeps for itself is hidden; -a/--all shows it"
        echo "  remote search is opt-in: -r (or the ccfindr alias) uses CCFIND_HOSTS"
        echo "  (env or the .env beside ccfind.zsh); -H <hosts> searches an explicit list; -l forces local"
        echo "  -r/-H ADD the hosts to the local search; -R/--remote-only searches the hosts"
        echo "  INSTEAD of local (-R -H box1 = that host alone). -R and -l are exclusive"
        echo "  multi-profile (CCFIND_PROFILES): -p <label>, or a leading <label> arg, scopes to one profile"
        echo "  -C/--no-color strips the colour (as do NO_COLOR=1 and CCFIND_COLOR=never); output is"
        echo "  plain whenever stdout is not a terminal, so piping is unaffected either way"
        echo "  -j/--json prints the hits as JSON (--tsv for the same records tab-separated);"
        echo "  -v/--verbose notes on stderr what each host was actually searched with"
        return 0 ;;
      --) shift; break ;;
      *) echo "ccfind: unknown option $1" >&2; return 2 ;;
    esac
  done

  # Machine-readable output is never a picker and never coloured: it is data.
  if [[ -n "$emit" ]]; then interactive=0; interactive_forced=0; color_override=never; fi

  # Resolve the palette once the flags are known: -C is the loudest voice, then
  # $CCFIND_COLOR / NO_COLOR, then whether stdout is a terminal at all.
  [[ -n "$color_override" ]] && local CCFIND_COLOR="$color_override"
  _ccfind_colors

  # ---- Config. Exported env wins over the repo's .env (ccfind-only, so it is
  # safe to source on every call). Keys read: CCFIND_PROFILES/HOSTS/TABS; they
  # are pre-declared local before sourcing so nothing leaks to the shell.
  local _cfg_profiles="${CCFIND_PROFILES-}" _cfg_hosts="${CCFIND_HOSTS-}" _cfg_tabs="${CCFIND_TABS-}" _cfg_remote_resume="${CCFIND_REMOTE_RESUME-}" _cfg_remote_path="${CCFIND_REMOTE_PATH-}" _cfg_profile_path="${CCFIND_PROFILE_PATH-}" _cfg_time="${CCFIND_TIME-}" _cfg_case="${CCFIND_CASE-}" _cfg_tmux="${CCFIND_TMUX-}" _cfg_recent="${CCFIND_RECENT-}" _cfg_hide_rc="${CCFIND_HIDE_RC-}"
  if [[ -z "$_cfg_profiles" || -z "$_cfg_hosts" || -z "$_cfg_tabs" || -z "$_cfg_remote_resume" || -z "$_cfg_remote_path" || -z "$_cfg_profile_path" || -z "$_cfg_time" || -z "$_cfg_case" || -z "$_cfg_tmux" || -z "$_cfg_recent" || -z "$_cfg_hide_rc" ]]; then
    local _envf="${_CCFIND_SOURCE:h}/.env"
    if [[ -r "$_envf" ]]; then
      typeset CCFIND_PROFILES="" CCFIND_HOSTS="" CCFIND_TABS="" CCFIND_REMOTE_RESUME="" CCFIND_REMOTE_PATH="" CCFIND_PROFILE_PATH="" CCFIND_TIME="" CCFIND_CASE="" CCFIND_TMUX="" CCFIND_RECENT="" CCFIND_HIDE_RC=""
      source "$_envf"
      [[ -z "$_cfg_profiles" ]]      && _cfg_profiles="$CCFIND_PROFILES"
      [[ -z "$_cfg_hosts" ]]         && _cfg_hosts="$CCFIND_HOSTS"
      [[ -z "$_cfg_tabs" ]]          && _cfg_tabs="$CCFIND_TABS"
      [[ -z "$_cfg_remote_resume" ]] && _cfg_remote_resume="$CCFIND_REMOTE_RESUME"
      [[ -z "$_cfg_remote_path" ]]   && _cfg_remote_path="$CCFIND_REMOTE_PATH"
      [[ -z "$_cfg_profile_path" ]]  && _cfg_profile_path="$CCFIND_PROFILE_PATH"
      [[ -z "$_cfg_time" ]]          && _cfg_time="$CCFIND_TIME"
      [[ -z "$_cfg_case" ]]          && _cfg_case="$CCFIND_CASE"
      [[ -z "$_cfg_tmux" ]]          && _cfg_tmux="$CCFIND_TMUX"
      [[ -z "$_cfg_recent" ]]        && _cfg_recent="$CCFIND_RECENT"
      [[ -z "$_cfg_hide_rc" ]]       && _cfg_hide_rc="$CCFIND_HIDE_RC"
    fi
  fi

  # ---- tmux. Resume a session that lives on THIS machine inside a tmux session
  # instead of in this terminal: -t turns it on for the call, -T off, and
  # CCFIND_TMUX=1 makes it the default. It is opt-in and never assumed: without
  # it, or without tmux installed, ccfind resumes in the terminal as it always
  # has. A session on another machine follows THAT machine's setting (it is
  # resumed by that machine's own ccfind); -t/-T travel with it as overrides.
  # Already inside tmux, nothing is nested: see _ccfind_tmux_line and
  # _ccfind_resume_local. A typo falls back to off, but says so, like
  # CCFIND_CASE and CCFIND_TIME.
  local use_tmux=0
  case "${tmux_override:-${_cfg_tmux:-0}}" in
    1|on|yes|true) use_tmux=1 ;;
    0|off|no|false) ;;
    *) print -u2 -r -- "${_CCF_WARN}ccfind: CCFIND_TMUX=${_cfg_tmux} is not one of 1|0 — not using tmux${_CCF_OFF}" ;;
  esac

  # ---- Case matching. The flags are the loudest voice, then CCFIND_CASE, then
  # the historical default: fold case. `smart` cannot be resolved yet — it reads
  # the query, which the option loop has not reached — so this settles the MODE
  # here and the boolean further down, once $query exists. A typo falls back to
  # the default but says so: silently ignoring the setting looks identical to
  # the feature not working.
  local _case_mode="${case_override:-${_cfg_case:-insensitive}}"
  if [[ "$_case_mode" != (sensitive|insensitive|smart) ]]; then
    print -u2 -r -- "${_CCF_WARN}ccfind: CCFIND_CASE=${_cfg_case} is not one of sensitive|insensitive|smart — using insensitive${_CCF_OFF}"
    _case_mode=insensitive
  fi

  # ---- Time column. `both` (the default) prints the mtime and its age; `abs`
  # is the mtime alone, as ccfind printed it before ages existed; `rel` is the
  # age alone, for a narrow terminal where the snippet is worth more than the
  # date. A typo falls back to `both` — but says so, because silently ignoring
  # the setting looks identical to the feature not working.
  local _time_mode="${_cfg_time:-both}"
  if [[ "$_time_mode" != (abs|rel|both) ]]; then
    print -u2 -r -- "${_CCF_WARN}ccfind: CCFIND_TIME=${_cfg_time} is not one of abs|rel|both — using both${_CCF_OFF}"
    _time_mode=both
  fi
  # One clock reading for the whole run, so every age on screen is measured
  # from the same instant and a long listing cannot straddle a minute boundary.
  # ---- Remote Control server sessions: hidden unless asked. -a wins; then the
  # caller's choice when this machine is being searched over ssh (it sends
  # CCFIND_SHOW_ALL=0|1, so a fan-out applies ONE rule on every host, as with
  # CCFIND_CASE); then this machine's CCFIND_HIDE_RC (1, the default, hides;
  # 0 lists them). A typo keeps the default, and says so.
  case "${_cfg_hide_rc:-1}" in
    1|on|yes|true)  show_all=0 ;;
    0|off|no|false) show_all=1 ;;
    *) print -u2 -r -- "${_CCF_WARN}ccfind: CCFIND_HIDE_RC=${_cfg_hide_rc} is not one of 1|0 — hiding them${_CCF_OFF}" ;;
  esac
  case "${CCFIND_SHOW_ALL-}" in 1) show_all=1 ;; 0) show_all=0 ;; esac
  (( show_all_flag )) && show_all=1

  # ---- Recent activity: a hit whose transcript changed within the last
  # CCFIND_RECENT minutes (default 15) gets the yellow marker, unless it is
  # running (green wins). 0 turns it off; a typo falls back to 15, and says so.
  local -i recent_secs=900
  if [[ -n "$_cfg_recent" ]]; then
    if [[ "$_cfg_recent" == <-> ]]; then recent_secs=$(( _cfg_recent * 60 ))
    else print -u2 -r -- "${_CCF_WARN}ccfind: CCFIND_RECENT=${_cfg_recent} is not a number of minutes — using 15${_CCF_OFF}"; fi
  fi
  local _now=""
  [[ "$_time_mode" == abs ]] && (( ! recent_secs )) || _now="$(_ccfind_now)"

  # _ccfind_rel_token <epoch> — the row's age as it will be shown, plain: empty
  # in abs mode, bare ("5h ago") when it stands alone, parenthesised when it
  # trails a date. Plain because it gets padded to a column width first, and
  # padding a coloured string counts SGR bytes that draw nothing.
  local _rtok
  _ccfind_rel_token() {
    _rtok=""
    [[ "$_time_mode" == abs || -z "$1" ]] && return 0
    _rtok="$(_ccfind_rel "$1" "$_now")"
    [[ -n "$_rtok" && "$_time_mode" == both ]] && _rtok="($_rtok)"
  }

  # _ccfind_time_cell <width> <abs-colour> — the finished, coloured time cell
  # for the row currently parsed. Ages are right-aligned in <width> so the
  # column after them stays put whatever units the rows happen to land in.
  local _tcell
  _ccfind_time_cell() {
    _ccfind_rel_token "$_epoch"
    case "$_time_mode" in
      abs) _tcell="${2}${_ts}${_CCF_OFF}" ;;
      rel) _tcell="${2}${(l:$1:)_rtok}${_CCF_OFF}" ;;
      *)   _tcell="${2}${_ts}${_CCF_OFF}  ${_CCF_DIM}${(l:$1:)_rtok}${_CCF_OFF}" ;;
    esac
  }

  # _ccfind_rel_width <rows...> — the widest age among the rows about to be
  # shown, i.e. the natural column width, the same first-pass measure the
  # picker already makes for its host and cwd columns.
  integer w_rel=0
  _ccfind_rel_width() {
    w_rel=0
    [[ "$_time_mode" == abs ]] && return 0
    local _rw
    for _rw in "$@"; do
      _ccfind_parse_row "$_rw"; _ccfind_rel_token "$_epoch"
      (( ${#_rtok} > w_rel )) && w_rel=${#_rtok}
    done
  }

  # Sequential field parser for a row:
  #   host \t profile \t cfgdir \t id \t cwd \t ts \t snippet \t path \t epoch \t title
  # Sequential rather than a split so an empty field — an unconfigured machine
  # has no profile label, an untitled session no title — stays an empty field
  # instead of vanishing.
  #
  # The epoch rides near the END rather than the front (where the sortable
  # record keeps it) so that fields 1-8 hold the positions the fzf bindings
  # name; the title came later and goes after it, so nothing older moved. Rows
  # reach here as 10 fields (_ccfind_rec2row's output) or 11 back out of the
  # picker, with the composed display field appended. Path, epoch and title are
  # each taken non-greedily, and a missing field reads as empty rather than as a
  # copy of its neighbour.
  _ccfind_parse_row() {
    _rest="$1"
    [[ "$_rest" == *$'\033['* ]] && _rest="$(_ccfind_strip_sgr "$_rest")"
    _host="${_rest%%$'\t'*}";    _rest="${_rest#*$'\t'}"
    _profile="${_rest%%$'\t'*}"; _rest="${_rest#*$'\t'}"
    _cfgdir="${_rest%%$'\t'*}";  _rest="${_rest#*$'\t'}"
    _id="${_rest%%$'\t'*}";      _rest="${_rest#*$'\t'}"
    _cwd="${_rest%%$'\t'*}";     _rest="${_rest#*$'\t'}"
    _ts="${_rest%%$'\t'*}";      _rest="${_rest#*$'\t'}"
    _snippet="${_rest%%$'\t'*}"; _rest="${_rest#*$'\t'}"
    _path="${_rest%%$'\t'*}"
    _epoch="" _title=""
    [[ "$_rest" == *$'\t'* ]] || return 0
    _rest="${_rest#*$'\t'}"; _epoch="${_rest%%$'\t'*}"
    [[ "$_rest" == *$'\t'* ]] || return 0
    _rest="${_rest#*$'\t'}"; _title="${_rest%%$'\t'*}"
  }

  # _ccfind_rec2row <record> — the sortable record (epoch first, title last)
  # as a row (epoch second-to-last), into $_row. Every record carries the
  # title field, empty or not — remote ones are padded at ingest — so the last
  # tab always splits the title off.
  local _row
  _ccfind_rec2row() {
    local _body="${1#*$'\t'}"
    _row="${_body%$'\t'*}"$'\t'"${1%%$'\t'*}"$'\t'"${_body##*$'\t'}"
  }

  # A row's own machine: "local" is this one, anything else is an ssh alias.
  _ccfind_is_local() { [[ "$1" == local ]] }

  # Whether a hit's config dir has to be named on the resume line. Naming
  # $HOME/.claude — the dir claude falls back to when the variable is unset —
  # is NOT the no-op it looks like: CLAUDE_CONFIG_DIR also relocates the global
  # .claude.json, from $HOME/.claude.json to $CLAUDE_CONFIG_DIR/.claude.json.
  # That second file has never been through onboarding, so pinning the default
  # seat drops you into the first-run setup wizard instead of the session. The
  # default seat therefore resumes with nothing set, exactly as a bare
  # `claude --resume` would — it keeps its label, it just stops being exported.
  _ccfind_pin_cfgdir() {   # <cfgdir> → true when it must be exported
    [[ -n "$1" && "${1%/}" != "${HOME%/}/.claude" ]]
  }

  # ---- machine-readable output ---------------------------------------------
  # Same records the picker and the list are built from, handed over verbatim.
  # --tsv is the wire format the remote worker speaks (and the reason a host
  # with ccfind can report profiles the caller has never heard of); --json is
  # the same thing for human consumption and jq.
  # Called at every exit that produces no rows as well as at the normal one, so
  # a consumer always gets a well-formed document: "No matching sessions." where
  # a document belongs is indistinguishable from a broken run — and the remote
  # worker would happily parse that sentence into a record.
  _ccfind_emit() {
    local _first=1
    # Take the slice once, and drop empties: in zsh — unlike bash — slicing an
    # array that was never assigned yields a single EMPTY element under quotes,
    # which is exactly the shape the no-results exits call this with, and it
    # would emit one blank record into an otherwise empty document.
    local -a _recs
    _recs=("${merged[@]:0:$max}")
    _recs=(${_recs:#})
    if [[ "$emit" == tsv ]]; then
      # epoch first, host dropped: the caller of a remote worker knows which
      # host it dialled, and a machine there cannot know what alias it answers to.
      # The title rides LAST so the wire stays a superset of what it was: a
      # caller that predates titles reads the first 8 fields as it always has.
      for _r in "${_recs[@]}"; do
        _ccfind_rec2row "$_r"; _ccfind_parse_row "$_row"
        print -r -- "$_epoch"$'\t'"$_profile"$'\t'"$_cfgdir"$'\t'"$_id"$'\t'"$_cwd"$'\t'"$_ts"$'\t'"$_snippet"$'\t'"$_path"$'\t'"$_title"
      done
      # What runs here now, for the caller's markers — only when it asked
      # (CCFIND_STATUS=1, set by the remote worker), so a caller that predates
      # these lines never receives one to misread as a record.
      if [[ "${CCFIND_STATUS:-}" == 1 ]]; then
        local _k
        for _k in "${(@k)run_info}"; do
          [[ "$_k" == local$'\t'* ]] && print -r -- "#running"$'\t'"${_k#local$'\t'}"$'\t'"${run_info[$_k]}"
        done
        (( show_all )) && for _k in "${(@k)anchor}"; do
          [[ "$_k" == local$'\t'* ]] && print -r -- "#anchor"$'\t'"${_k#local$'\t'}"
        done
      fi
      return 0
    fi
    print -r -- '{'
    print -r -- '  "version": 1,'
    print -rn -- '  "query": '; _ccfind_json_str "$query"; print -r -- ','
    # The RESOLVED boolean, not the mode: a consumer wants to know how the hits
    # in front of it were matched, and "smart" would leave it re-deriving that
    # from the query. The mode rides along beside it for the same reason a log
    # line does — to explain where the boolean came from.
    print -r -- "  \"case_sensitive\": $( (( csens )) && print -n true || print -n false ),"
    print -rn -- '  "case_mode": '; _ccfind_json_str "$_case_mode"; print -r -- ','
    print -rn -- '  "scope": ';  _ccfind_json_str "$abs";   print -r -- ','
    print -r -- "  \"scope_exact\": $( (( exact )) && print -n true || print -n false ),"
    print -r -- "  \"total\": ${total:-0},"
    print -r -- "  \"shown\": $(( ${total:-0} < max ? ${total:-0} : max )),"
    print -r -- "  \"truncated\": $( (( ${truncated:-0} )) && print -n true || print -n false ),"
    print -r -- '  "results": ['
    for _r in "${_recs[@]}"; do
      _ccfind_rec2row "$_r"; _ccfind_parse_row "$_row"
      (( _first )) || print -r -- ','
      _first=0
      print -rn -- '    {'
      print -rn -- '"epoch": '"$_epoch"', "host": ';      _ccfind_json_str "$_host"
      print -rn -- ', "profile": ';                        _ccfind_json_str "$_profile"
      print -rn -- ', "config_dir": ';                     _ccfind_json_str "$_cfgdir"
      print -rn -- ', "id": ';                             _ccfind_json_str "$_id"
      print -rn -- ', "title": ';                          _ccfind_json_str "$_title"
      print -rn -- ', "cwd": ';                            _ccfind_json_str "$_cwd"
      print -rn -- ', "mtime": ';                          _ccfind_json_str "$_ts"
      print -rn -- ', "snippet": ';                        _ccfind_json_str "$_snippet"
      print -rn -- ', "path": ';                           _ccfind_json_str "$_path"
      # Running right now, as seen when the search ran: null, or where.
      local _rv="${run_info[$_host$_T$_id]-}"
      if [[ -n "$_rv" ]]; then
        local -a _rx=("${(@ps:\t:)_rv}")
        print -rn -- ', "running": {"in_tmux": '"$( [[ "${_rx[1]}" == tmux ]] && print -n true || print -n false )"
        print -rn -- ', "pid": '"${_rx[2]:-null}"', "terminal": ';  _ccfind_json_str "${_rx[3]}"
        print -rn -- ', "tmux_server": ';                       _ccfind_json_str "${_rx[4]}"
        print -rn -- ', "tmux_session": ';                      _ccfind_json_str "${_rx[5]}"
        print -rn -- ', "tmux_window": ';                       _ccfind_json_str "${_rx[6]}"
        print -rn -- ', "tmux_pane": ';                         _ccfind_json_str "${_rx[7]}"
        print -rn -- '}'
      else
        print -rn -- ', "running": null'
      fi
      print -rn -- ', "remote_control_server": '"$( [[ -n "${anchor[$_host$_T$_id]+x}" ]] && print -n true || print -n false )"
      print -rn -- '}'
    done
    (( _first )) || print
    print -r -- '  ]'
    print -r -- '}'
    return 0
  }


  # ---- Local search profiles ----------------------------------------------
  # A machine is multi-profile in one of two ways, and both count:
  #
  #   1. CCFIND_PROFILES — "label:dir …" in the .env or the environment. This
  #      is the explicit answer and wins outright.
  #   2. claude-profile — if it manages the seats on this machine, it already
  #      knows them, and listing them again here is a second copy that drifts.
  #      Asked only when (1) yields nothing, so it costs nothing to anyone who
  #      configured ccfind directly.
  #
  # Either way a profile is only kept if its dir is actually present, so one
  # .env shared across a fleet degrades per host instead of inventing seats.
  # Nothing found → a single nameless profile at ~/.claude, byte-identical to
  # the behaviour before any of this existed.
  local -a prof_labels prof_roots
  local -A prof_cfgdir
  local profiles_on=0 prof_source=""
  local _tok _lbl _dir
  _ccfind_add_profile() {   # <label> <dir>
    _lbl="$1"; _dir="${2/#\~/$HOME}"              # expand a leading ~
    [[ -n "$_lbl" && -n "$_dir" ]] || return 0
    [[ -d "$_dir/projects" ]] || return 0          # not present on this machine
    [[ -n "${prof_cfgdir[$_lbl]+x}" ]] && return 0 # first definition wins
    prof_labels+=("$_lbl"); prof_roots+=("$_dir/projects"); prof_cfgdir[$_lbl]="$_dir"
  }

  if [[ -n "$_cfg_profiles" ]]; then
    for _tok in ${(s: :)${_cfg_profiles//,/ }}; do
      [[ "$_tok" == *:* ]] || continue
      _ccfind_add_profile "${_tok%%:*}" "${_tok#*:}"
    done
    (( ${#prof_labels} > 0 )) && { profiles_on=1; prof_source="CCFIND_PROFILES" }
  fi
  if (( ! profiles_on )); then
    local _cpline
    # .env-configured hint, handed to the helper the way it reads it
    local CCFIND_PROFILE_PATH="$_cfg_profile_path"
    for _cpline in ${(f)"$(_ccfind_claude_profiles)"}; do
      [[ -n "$_cpline" ]] || continue
      _ccfind_add_profile "${_cpline%%$'\t'*}" "${${_cpline#*$'\t'}%%$'\t'*}"
    done
    (( ${#prof_labels} > 0 )) && { profiles_on=1; prof_source="claude-profile" }
  fi
  if (( ! profiles_on )); then
    prof_labels=(local); prof_roots=("${HOME}/.claude/projects"); prof_cfgdir[local]="${HOME}/.claude"
  fi
  (( verbose )) && print -u2 -r -- "${_CCF_DIM}ccfind: profiles: ${prof_source:-none (~/.claude only)}${prof_source:+ → ${(j:, :)prof_labels}}${_CCF_OFF}"

  # ---- Positional profile selector: `ccfind <label> [text...]`. Only fires
  # when profiles are configured AND the first word exactly matches a label
  # (so plain searches are unaffected when multi-profile is off). The explicit
  # -p <label> form is always available and unambiguous.
  local -a _pos=("$@")
  if [[ -z "$prof_filter" ]] && (( profiles_on )) && (( ${#_pos} > 0 )) \
     && [[ -n "${prof_cfgdir[${_pos[1]}]+x}" ]]; then
    prof_filter="${_pos[1]}"; _pos=("${_pos[@]:1}")
  fi
  query="${_pos[*]}"

  # ---- Case, resolved. Now that the query is known, `smart` can collapse into
  # the boolean everything downstream actually uses: grep's -i, the snippet
  # window, the highlighter, the preview, and the flag the remote workers get.
  # Resolving it HERE — once, on the caller — is what keeps a fan-out coherent:
  # every host is told sensitive-or-not rather than re-deciding from a query
  # whose capitals it would read the same way but need not.
  #
  # "Has a capital" is the ASCII test, deliberately: it is the one the fixed
  # A-Z range can answer without a locale, and a query with no ASCII letters at
  # all (a path, an id, a non-Latin script) reads as "no case was expressed",
  # which is exactly when folding is the safe answer.
  local -i csens=0
  case "$_case_mode" in
    sensitive)   csens=1 ;;
    smart)       [[ "$query" == *[A-Z]* ]] && csens=1 ;;
  esac
  # grep's case flag as an array, so "no flag" is genuinely no argument rather
  # than an empty string grep would take for the pattern.
  local -a _gcase=(-i)
  (( csens )) && _gcase=()
  if (( verbose )) && [[ -n "$query" ]]; then
    print -u2 -r -- "${_CCF_DIM}ccfind: case: $( (( csens )) && print -n sensitive || print -n insensitive ) (mode: $_case_mode)${_CCF_OFF}"
  fi

  # A profile filter (from -p or the positional) narrows the local set to one.
  if [[ -n "$prof_filter" ]]; then
    if [[ -z "${prof_cfgdir[$prof_filter]+x}" ]]; then
      print -u2 -r -- "${_CCF_ERR}ccfind: unknown profile '$prof_filter'${_CCF_OFF} (configured: ${prof_labels[*]})"
      return 2
    fi
    # A profile is a LOCAL seat, and -R searches no local seat. Narrowing a set
    # that is not being searched is a no-op the caller cannot see, so name it
    # rather than hand back a host list that quietly ignored the filter.
    (( remote_only )) && print -u2 -r -- "${_CCF_WARN}ccfind: -p '$prof_filter' has no effect with -R${_CCF_OFF} (it scopes the local search; -R searches hosts only)"
    prof_labels=("$prof_filter"); prof_roots=("${prof_cfgdir[$prof_filter]}/projects")
  fi

  # ---- Remote hosts — opt-in per call: -H names an explicit list; -r pulls in
  # the configured CCFIND_HOSTS; neither → local only. -l trumps both.
  # -R drops local, -l drops the hosts: together they drop everything, and no
  # reading of that is worth guessing at. (-l over -r is a different thing and
  # still fine — it is how you take the `ccfindr` alias back for one call.)
  if (( remote_only && local_only )); then
    print -u2 -r -- "${_CCF_ERR}ccfind: -R and -l are mutually exclusive${_CCF_OFF} (-R searches the hosts only, -l searches local only)"
    return 2
  fi
  local hosts_raw="" tabs_cfg="$_cfg_tabs"
  if (( ! local_only )); then
    if [[ -n "$hosts_override" ]]; then
      hosts_raw="$hosts_override"
    elif (( remote )); then
      hosts_raw="$_cfg_hosts"
      [[ -z "$hosts_raw" ]] && (( ! remote_only )) && print -u2 -r -- "${_CCF_WARN}ccfind: -r given but no CCFIND_HOSTS configured${_CCF_OFF} (env or the .env beside ccfind.zsh) — searching locally"
    fi
  fi
  local -a remote_hosts
  remote_hosts=(${(s: :)${hosts_raw//,/ }})

  # -R with no host to fan out to searches precisely nothing. That is a mistyped
  # call, not an empty result — reporting it as "No matching sessions" would read
  # as "the host has none", which is the one conclusion it does not support.
  if (( remote_only && ${#remote_hosts} == 0 )); then
    print -u2 -r -- "${_CCF_ERR}ccfind: -R given but no hosts to search${_CCF_OFF} (name them with -H, or set CCFIND_HOSTS in the env or the .env beside ccfind.zsh)"
    return 2
  fi

  # ==== resuming ============================================================
  # Defined ahead of the search because `ccfind --resume <id>` skips it: that
  # is how the picker's Enter resumes a session on this machine, and how another
  # machine asks this one to resume a session that lives here. What happens
  # depends on the state the session is in RIGHT NOW, checked at the moment of
  # resuming, never at search time:
  #
  #   running in a tmux pane  → offer to attach (or switch, inside that server)
  #   running outside tmux    → refuse; a second claude on one transcript is
  #                             the thing this exists to prevent (-f overrides)
  #   not running             → resume: in tmux if this machine opted in
  #                             (CCFIND_TMUX=1 / -t) and has tmux, else here
  #
  # tmux is never required. Without it a running session simply counts as
  # running outside tmux, and a resume happens in the terminal.

  # ---- tmux naming -------------------------------------------------------------
  # A tmux session is named after the Claude session it runs, never picked
  # fresh, so a session ccfind started can be found again by name. The cwd's
  # last component keeps `tmux ls` readable and the id prefix keeps it unique.
  # tmux will not take `.` or `:` in a name, so everything outside
  # [A-Za-z0-9_-] becomes `-`.
  local _tname
  _ccfind_tmux_name() {   # <cwd> <id> → $_tname
    local _b="${1:t}"
    [[ -z "$_b" || "$1" == "?" ]] && _b=claude
    _tname="cc-${${_b//[^A-Za-z0-9_-]/-}[1,24]}-${2[1,8]}"
  }

  # Whether a session that lives HERE goes into tmux: the mode is on and this
  # machine has tmux. Asked lazily, when a local hit is about to be resumed or
  # printed, so a -R search (which never resumes here) does not warn that tmux
  # is missing. Missing tmux degrades to the plain resume, and says so once.
  local _tmux_here=""
  _ccfind_tmux_here() {
    if [[ -z "$_tmux_here" ]]; then
      _tmux_here=0
      if (( use_tmux )); then
        if command -v tmux >/dev/null 2>&1; then _tmux_here=1
        else print -u2 -r -- "${_CCF_WARN}ccfind: tmux is not installed here — resuming without it${_CCF_OFF}"; fi
      fi
    fi
    (( _tmux_here ))
  }

  # _ccfind_tmux_line <cwd> <id> <cfgdir> → $_tline, the line that opens the
  # session's tmux session, or reattaches to it while it is still running. One
  # string for both paths: the flat list prints it, the resume evals it.
  #
  # The window runs claude through an interactive shell ($SHELL -ic), not bare:
  # `claude` is often a function or alias from the rc (a profile wrapper), which
  # the `sh -c` tmux starts a window with never sees. When claude exits, that
  # shell exits and the tmux session closes with it, so a session by this name
  # always holds a running claude. The seat rule is _ccfind_pin_cfgdir's.
  #
  # Already inside tmux, attaching would nest one tmux in another, which tmux
  # itself refuses ("sessions should be nested with care"). So the session is
  # created detached instead, and this client switches to it: one tmux, one
  # prefix key, and `prefix L` goes back to where you were.
  local _tline
  _ccfind_tmux_line() {
    _ccfind_tmux_name "$1" "$2"
    local _inner="claude --resume $2"
    _ccfind_pin_cfgdir "$3" && _inner="CLAUDE_CONFIG_DIR=${(q)3} $_inner"
    local _run="exec ${(q)${SHELL:-/bin/sh}} -ic ${(qq)_inner}" _c=""
    [[ -n "$1" && "$1" != "?" ]] && _c=" -c ${(q)1}"
    if [[ -n "${TMUX:-}" ]]; then
      _tline="tmux has-session -t ${(qq):-=$_tname} 2>/dev/null || tmux new-session -d -s ${(q)_tname}$_c ${(qqq)_run} && tmux switch-client -t ${(qq):-=$_tname}"
    else
      _tline="tmux new-session -A -s ${(q)_tname}$_c ${(qqq)_run}"
    fi
  }

  # ---- is the session already running here? ------------------------------------
  # Claude Code keeps one record per running session in <config dir>/sessions/
  # <pid>.json, compact JSON with pid, sessionId, cwd, procStart and pidDomain.
  # A crash leaves the record behind and pids get reused, so a live pid alone
  # proves nothing; the record says which process it meant:
  #   pidDomain  "darwin" on macOS; "linux:<machine-id>:pid:[<ns inode>]" on
  #              Linux, so a record from another machine (a shared or copied
  #              config dir) or another pid namespace never matches here.
  #   procStart  when that process started: `ps -o lstart` in UTC on macOS,
  #              field 22 of /proc/<pid>/stat (ticks since boot) on Linux. A
  #              reused pid started at a different moment.
  # Both formats were read off live records on macOS and Ubuntu 26.04
  # (2026-11-26).
  local _run_pid _run_tty _run_sock _run_tsess _run_twin _run_tpane
  _ccfind_proc_domain() {   # → this machine's pidDomain, as Claude Code writes it
    case "$OSTYPE" in
      darwin*) print -rn -- darwin ;;
      linux*)  local _mid=""
               [[ -r /etc/machine-id ]] && _mid="$(</etc/machine-id)"
               print -rn -- "linux:${_mid}:$(readlink /proc/self/ns/pid 2>/dev/null)" ;;
    esac
  }
  _ccfind_proc_start() {    # <pid> → when it started, in procStart's format
    case "$OSTYPE" in
      darwin*) TZ=UTC ps -o lstart= -p "$1" 2>/dev/null ;;
      linux*)  local _st=""
               [[ -r "/proc/$1/stat" ]] && _st="$(<"/proc/$1/stat")"
               _st="${_st##*) }"                 # past "pid (comm) ": comm may hold spaces
               print -rn -- "${${(s: :)_st}[20]}" ;;
    esac
  }
  _ccfind_norm_start() {    # one spelling for both sides: single spaces, no zero padding
    local -a _w; local _x
    for _x in ${=1}; do [[ "$_x" == <-> ]] && _x=$(( 10#$_x )); _w+=("$_x"); done
    print -rn -- "${(j: :)_w}"
  }

  # _ccfind_record <record file> [<id>] → true when that record describes a
  # session running on this machine now (and is that id's, when one is given),
  # with _run_id/_run_pid/_run_tty set. The record is trusted only as far as
  # the process behind it checks out (see above).
  local _run_id _run_bridge _mydom=""
  _ccfind_record() {
    _run_id="" _run_pid="" _run_tty="" _run_bridge=""
    local _j _p _ps _dom
    [[ -z "$_mydom" ]] && _mydom="$(_ccfind_proc_domain)"
    _j="$(<"$1")" 2>/dev/null || return 1
    # The claude.ai session a Remote Control session is bridged to, if any.
    [[ "$_j" =~ '"bridgeSessionId"[[:space:]]*:[[:space:]]*"([^"]*)"' ]] && _run_bridge="${match[1]}"
    if [[ -n "${2:-}" ]]; then
      [[ "$2" =~ '^[A-Za-z0-9_-]+$' ]] || return 1  # an id is safe to put in a regex
      [[ "$_j" =~ '"sessionId"[[:space:]]*:[[:space:]]*"'"$2"'"' ]] || return 1
      _run_id="$2"
    else
      [[ "$_j" =~ '"sessionId"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]+)"' ]] || return 1
      _run_id="${match[1]}"
    fi
    _p="${1:t:r}"
    [[ "$_j" =~ '"pid"[[:space:]]*:[[:space:]]*([0-9]+)' ]] && _p="${match[1]}"
    [[ "$_p" == <-> ]] || return 1
    _ps="" _dom=""
    [[ "$_j" =~ '"procStart"[[:space:]]*:[[:space:]]*"?([^",}]*)' ]] && _ps="${match[1]}"
    [[ "$_j" =~ '"pidDomain"[[:space:]]*:[[:space:]]*"([^"]*)"' ]] && _dom="${match[1]}"
    [[ -n "$_dom" && -n "$_mydom" && "$_dom" != "$_mydom" ]] && return 1   # another machine's pid
    kill -0 "$_p" 2>/dev/null || return 1                                    # gone; the record outlived it
    if [[ -n "$_ps" ]]; then                                                 # reused pid
      [[ "$(_ccfind_norm_start "$(_ccfind_proc_start "$_p")")" == "$(_ccfind_norm_start "$_ps")" ]] || return 1
    fi
    _run_pid="$_p"
    _run_tty="${$(ps -o tty= -p "$_p" 2>/dev/null)//[[:space:]]/}"
    [[ "$_run_tty" == (\?|\?\?|) ]] && _run_tty=""
    return 0
  }

  # _ccfind_running <cfgdir> <id> → true when that session is running on this
  # machine now, with _run_pid/_run_tty set, and _run_sock/_run_tsess/
  # _run_twin/_run_tpane too when it runs in a tmux pane.
  _ccfind_running() {
    _run_sock="" _run_tsess="" _run_twin="" _run_tpane=""
    local _f
    for _f in "$1"/sessions/*.json(N); do
      _ccfind_record "$_f" "$2" || continue
      _ccfind_find_pane "$_run_pid"
      return 0
    done
    return 1
  }

  # _ccfind_pane_table → _panes, one "socket<TAB>pane pid<TAB>session<TAB>
  # window<TAB>pane" line per tmux pane on this machine, read once per run.
  # Every tmux server the user owns is asked, not only the default one: a
  # server started with -L <name> (a service that keeps claude in a tmux
  # server of its own, say) has
  # its own socket beside `default`. A socket whose server is gone answers
  # nothing and is skipped. No tmux installed → no panes.
  local -a _panes; local _panes_read=0
  _ccfind_pane_table() {
    (( _panes_read )) && return 0
    _panes_read=1; _panes=()
    command -v tmux >/dev/null 2>&1 || return 0
    local -a _socks; local -A _seen; local _s _line
    _socks=("${TMUX_TMPDIR:-/tmp}/tmux-$UID"/*(N))
    [[ -n "${TMUX:-}" ]] && _socks=("${TMUX%%,*}" "${_socks[@]}")
    for _s in "${_socks[@]}"; do
      [[ -n "${_seen[${_s:A}]+x}" ]] && continue
      _seen[${_s:A}]=1
      for _line in ${(f)"$(tmux -S "$_s" list-panes -a -F "#{pane_pid}"$'\t'"#{session_name}"$'\t'"#{window_index}"$'\t'"#{pane_index}" 2>/dev/null)"}; do
        [[ -n "$_line" ]] && _panes+=("$_s"$'\t'"$_line")
      done
    done
  }

  # _ccfind_find_pane <pid> → true, with _run_sock/_run_tsess/_run_twin/
  # _run_tpane, when that process runs inside a tmux pane on this machine.
  # A pane's pid is the process tmux started in it, so the claude process or
  # one of its ancestors is a pane pid.
  _ccfind_find_pane() {
    _run_sock="" _run_tsess="" _run_twin="" _run_tpane=""
    _ccfind_pane_table
    (( ${#_panes} )) || return 1
    local -a _anc; local _q="$1" _i _e _rest
    for _i in {1..16}; do
      _anc+=("$_q")
      _q="${$(ps -o ppid= -p "$_q" 2>/dev/null)//[[:space:]]/}"
      [[ -z "$_q" || "$_q" == 0 || "$_q" == 1 ]] && break
    done
    for _e in "${_panes[@]}"; do
      _rest="${_e#*$'\t'}"
      (( ${_anc[(Ie)${_rest%%$'\t'*}]} )) || continue
      _run_sock="${_e%%$'\t'*}"; _rest="${_rest#*$'\t'}"
      _run_tsess="${_rest%%$'\t'*}"; _rest="${_rest#*$'\t'}"
      _run_twin="${_rest%%$'\t'*}"; _run_tpane="${_rest#*$'\t'}"
      return 0
    done
    return 1
  }

  # ---- what is running, for the markers ------------------------------------
  # run_info["<host><TAB><id>"] → "<tmux|term><TAB>pid<TAB>tty<TAB>socket
  # flag<TAB>tmux session<TAB>window<TAB>pane" for every session running right
  # now: this machine's from _ccfind_scan_running, a remote host's from the
  # `#running` lines its own ccfind sends back. A snapshot for display only;
  # resuming re-checks.
  # ---- Remote Control server sessions ("anchors") ---------------------------
  # `claude remote-control` pre-creates one session in its directory when it
  # starts (--create-session-in-dir, on by default), so claude.ai/code has
  # somewhere to land; `--name` titles it there, and only there. It is not
  # meant to be talked to, and its transcript stays empty, so it is hidden
  # from every listing unless -a/--all. Claude Code links it to its server
  # through two of its own files, neither documented:
  #   <cfgdir>/projects/<dir>/bridge-pointer.json  {"sessionId": the claude.ai
  #       session of the server's own session, "source": "standalone", ...}
  #   <cfgdir>/sessions/<pid>.json  the running session, whose
  #       "bridgeSessionId" is that same claude.ai session
  # Only "standalone" pointers count, so a session that merely switched Remote
  # Control on (/remote-control) is never mistaken for a server's. Only a
  # RUNNING anchor can be recognised: its record goes when it exits. Should
  # Claude Code change these files, nothing matches and nothing is hidden.
  # Read off a live server on 2026-11-26 (Claude Code 2.1.330).
  # anchor["<host><TAB><id>"]=1 for each one found, here or reported by a host.
  local -A anchor
  local -i hidden_rc=0
  _ccfind_anchor_ptrs() {   # <cfgdir> → _ptrs[<claude.ai session id>]=1
    local _p _j
    for _p in "$1"/projects/*/bridge-pointer.json(N); do
      _j="$(<"$_p")" 2>/dev/null || continue
      [[ "$_j" =~ '"source"[[:space:]]*:[[:space:]]*"standalone"' ]] || continue
      [[ "$_j" =~ '"sessionId"[[:space:]]*:[[:space:]]*"([^"]+)"' ]] && _ptrs[${match[1]}]=1
    done
  }

  local -A run_info
  _ccfind_scan_running() {   # every running session in every local profile
    local _d _f
    local -A _done _ptrs
    for _d in "${(@v)prof_cfgdir}"; do
      [[ -n "${_done[$_d]+x}" ]] && continue
      _done[$_d]=1
      _ptrs=()
      _ccfind_anchor_ptrs "$_d"
      for _f in "$_d"/sessions/*.json(N); do
        _ccfind_record "$_f" || continue
        [[ -n "$_run_bridge" && -n "${_ptrs[$_run_bridge]+x}" ]] && anchor[local$_T$_run_id]=1
        [[ -n "${run_info[local$_T$_run_id]+x}" ]] && continue
        local _st=term _sf=""
        if _ccfind_find_pane "$_run_pid"; then
          _st=tmux; _ccfind_tmux_sockflag "$_run_sock"; _sf="$_sflag"
        fi
        run_info[local$_T$_run_id]="$_st"$'\t'"$_run_pid"$'\t'"$_run_tty"$'\t'"$_sf"$'\t'"$_run_tsess"$'\t'"$_run_twin"$'\t'"$_run_tpane"
      done
    done
  }

  # _ccfind_run_text <host> <id> → $_rtext, where a running session is, in
  # words ("" when it is not running); $_racmd, the command that reaches it
  # ("" when nothing can: it runs outside tmux).
  local _rtext _racmd
  _ccfind_run_text() {
    _rtext="" _racmd=""
    local _v="${run_info[$1$_T$2]-}"
    [[ -n "$_v" ]] || return 1
    local -a _x=("${(@ps:\t:)_v}")
    local _on="" _ssh=""
    [[ "$1" != local ]] && { _on=" on $1"; _ssh="ssh -t ${(q)1} "; }
    if [[ "${_x[1]}" == tmux ]]; then
      _rtext="running in tmux session '${_x[5]}' (window ${_x[6]}, pane ${_x[7]})${_on}"
      _racmd="${_ssh}tmux${_x[4]:+ ${_x[4]}} attach -t ${(qq):-=${_x[5]}}"
      # Inside that very tmux server, attaching is refused (it would nest);
      # switching this client to it is the move.
      if [[ "$1" == local && -n "${TMUX:-}" ]]; then
        local _sp="${TMUX_TMPDIR:-/tmp}/tmux-$UID/default"
        case "${_x[4]}" in
          -L\ *) _sp="${TMUX_TMPDIR:-/tmp}/tmux-$UID/${(Q)${_x[4]#-L }}" ;;
          -S\ *) _sp="${(Q)${_x[4]#-S }}" ;;
        esac
        [[ "${${TMUX%%,*}:A}" == "${_sp:A}" ]] && _racmd="tmux switch-client -t ${(qq):-=${_x[5]}}"
      fi
    else
      _rtext="running${_on} (pid ${_x[2]}${_x[3]:+, terminal ${_x[3]}}${_x[3]:-, no terminal}), outside tmux"
    fi
  }

  # _ccfind_mark → $_mk, the marker for the row just parsed: green ● when it
  # is running now, yellow ● when its transcript changed within the last
  # CCFIND_RECENT minutes (running wins), "" otherwise. Without colour the two
  # would look the same, so recent becomes a hollow ○ there.
  local _mk
  _ccfind_mark() {
    _mk=""
    if [[ -n "${run_info[$_host$_T$_id]+x}" ]]; then
      _mk="${_CCF_RUN}●${_CCF_OFF}"
    elif (( recent_secs )) && [[ "$_epoch" == <-> && "$_now" == <-> ]] \
         && (( _now - _epoch < recent_secs )); then
      if [[ -n "$_CCF_RECENT" ]]; then _mk="${_CCF_RECENT}●${_CCF_OFF}"; else _mk="○"; fi
    fi
  }

  # How a person names that tmux server on a command line: nothing for the
  # default socket, -L <name> for a named one beside it, -S <path> otherwise.
  local _sflag
  _ccfind_tmux_sockflag() {   # <socket path> → $_sflag
    local _n="${1:t}" _d="${TMUX_TMPDIR:-/tmp}/tmux-$UID"
    if [[ "${1:h:A}" == "${_d:A}" ]]; then
      if [[ "$_n" == default ]]; then _sflag=""; else _sflag="-L ${(q)_n}"; fi
    else
      _sflag="-S ${(q)1}"
    fi
  }

  # _ccfind_ask <question> → 0 yes (the default), 1 no, 2 nobody to ask (no
  # input at all, e.g. piped or run from a script). The question goes to
  # stderr so it never lands in captured output.
  _ccfind_ask() {
    local _a
    print -u2 -rn -- "$1 [Y/n] "
    read -r _a || { print -u2; return 2; }
    [[ -z "$_a" || "$_a" == [Yy]* ]] && return 0
    return 1
  }

  # _ccfind_resume_local <cwd> <id> <cfgdir> — resume a session that lives on
  # THIS machine, in whichever way its current state calls for (the table at
  # the top of this section). from_tmux says the person is inside tmux on the
  # machine that asked, which is never this one's tmux server.
  _ccfind_resume_local() {
    local _cwd="$1" _id="$2" _cfg="$3" _on="" _ssh=""
    [[ -n "$resume_as" ]] && { _on=" on $resume_as"; _ssh="ssh -t ${(q)resume_as} "; }
    if (( ! resume_force )) && _ccfind_running "$_cfg" "$_id"; then
      if [[ -n "$_run_tsess" ]]; then
        local _tgt="${_run_tsess}:${_run_twin}.${_run_tpane}"
        local -a _t=(tmux -S "$_run_sock")
        _ccfind_tmux_sockflag "$_run_sock"
        local _where="tmux session '${_run_tsess}' (window ${_run_twin}, pane ${_run_tpane})${_on}"
        local _attach="${_ssh}tmux${_sflag:+ $_sflag} attach -t ${(qq):-=$_run_tsess}"
        local _same=0
        [[ -n "${TMUX:-}" && "${${TMUX%%,*}:A}" == "${_run_sock:A}" ]] && _same=1
        if (( from_tmux )) || { [[ -n "${TMUX:-}" ]] && (( ! _same )); }; then
          # The only way in from here is tmux inside tmux: say so, and how.
          print -u2 -r -- "${_CCF_WARN}ccfind: you are inside tmux, and this session is already running inside another active tmux session: ${_where}.${_CCF_OFF}"
          print -u2 -r -- "  Joining it from here would put tmux inside tmux. From outside tmux, run:"
          print -u2 -r -- "  ${_CCF_CMD}${_attach}${_CCF_OFF}"
          return 1
        fi
        local _verb="Attach to it"
        (( _same )) && _verb="Switch to it"
        _ccfind_ask "ccfind: this session is already running in ${_where}. ${_verb} instead?"
        case $? in
          0) "${_t[@]}" select-window -t "$_tgt" 2>/dev/null
             "${_t[@]}" select-pane -t "$_tgt" 2>/dev/null
             if (( _same )); then "${_t[@]}" switch-client -t "=$_run_tsess"
             else "${_t[@]}" attach-session -t "=$_run_tsess"; fi
             return $? ;;
          1) print -u2 -r -- "ccfind: left it running where it is; nothing started."
             return 0 ;;
          *) print -u2 -r -- "ccfind: not starting a second claude on it. To attach: ${_attach}"
             return 1 ;;
        esac
      fi
      print -u2 -r -- "${_CCF_WARN}ccfind: this session is already running${_on} (pid ${_run_pid}${_run_tty:+, terminal $_run_tty}${_run_tty:-, no terminal}), outside tmux.${_CCF_OFF}"
      print -u2 -r -- "  Not starting a second claude on it. Finish it there, or pass -f/--force to start one anyway."
      return 1
    fi
    if [[ -n "$_cwd" && "$_cwd" != "?" && "$_cwd" != "$PWD" && ! -d "$_cwd" ]]; then
      print -u2 -r -- "ccfind: session cwd no longer exists: $_cwd"
      return 1
    fi
    # In tmux the session gets its directory from -c, so this shell stays where
    # it was: you detach back to the prompt you left, not to a cd you never
    # typed. A person inside tmux on ANOTHER machine (from_tmux) gets it here in
    # their pane, which their own tmux already keeps alive: no tmux inside tmux.
    if (( ! from_tmux )) && _ccfind_tmux_here; then
      _ccfind_tmux_line "$_cwd" "$_id" "$_cfg"
      eval "$_tline"
      return $?
    fi
    if [[ -n "$_cwd" && "$_cwd" != "?" && "$_cwd" != "$PWD" ]]; then
      cd "$_cwd" || { print -u2 -r -- "ccfind: cd to $_cwd failed"; return 1; }
    fi
    # The seat comes off the hit rather than off a lookup, and a hit on the
    # default seat sets nothing, which leaves claude-profile free to do its own
    # launch-time routing.
    if _ccfind_pin_cfgdir "$_cfg"; then
      CLAUDE_CONFIG_DIR="$_cfg" claude --resume "$_id"
    else
      claude --resume "$_id"
    fi
  }

  # _ccfind_remote_cmd <host> <cwd> <id> [profile] [cfgdir] → $_rcmd, what
  # `ssh -t <host>` runs to resume a session that lives on that host.
  #
  # The host decides, because only it can see whether the session is running
  # and where: so the command asks the host's OWN ccfind to --resume it, with
  # the host's own CCFIND_TMUX in force. One connection, no capability round
  # trip: `ccfind --capabilities` answers first, and a host whose ccfind is
  # missing or too old to say "resume" runs the command ccfind always sent
  # instead (below), which still resumes, just without the running check.
  #
  # Both run in an interactive shell ("$SHELL" -ic): ccfind and any `claude`
  # wrapper are rc functions, and non-interactive ssh PATH usually lacks claude.
  local _rcmd
  _ccfind_remote_cmd() {
    local _h="$1"; shift
    local _args="--resume ${(q)2} --as ${(q)_h}"
    [[ -n "${4:-}" ]] && _args+=" --cfgdir ${(q)4}"
    [[ -n "$1" && "$1" != "?" ]] && _args+=" --cwd ${(q)1}"
    [[ -n "${TMUX:-}" ]] && _args+=" --from-tmux"
    [[ "$tmux_override" == 1 ]] && _args+=" -t"
    [[ "$tmux_override" == 0 ]] && _args+=" -T"
    (( resume_force )) && _args+=" -f"
    # The fallback. A profile means the hit came from a host that runs ccfind
    # and named the seat, so pin it; $4 is the HOST's config dir, so whether it
    # is that host's default seat (which must not be exported, see
    # _ccfind_pin_cfgdir) is resolved there, against the remote $HOME.
    local _inner="claude --resume $2"
    [[ -n "${3:-}" && -n "${4:-}" ]] && \
      _inner="[ ${(q)4} = \"\$HOME/.claude\" ] || export CLAUDE_CONFIG_DIR=${(q)4}; $_inner"
    # Fallback in tmux mode (this caller's -t/CCFIND_TMUX, the only setting it
    # can know), unless the person is inside tmux here already. A host without
    # tmux resumes plainly and says so.
    if (( use_tmux )) && [[ -z "${TMUX:-}" ]]; then
      _ccfind_tmux_name "$1" "$2"
      local _run="exec \"\$SHELL\" -ic ${(qq)_inner}" _t="tmux new-session -A -s ${(q)_tname}"
      [[ -n "$1" && "$1" != "?" ]] && _t+=" -c ${(q)1}"
      _inner="if command -v tmux >/dev/null 2>&1; then exec $_t ${(qqq)_run}; else echo 'ccfind: no tmux on this host, resuming without it' >&2; $_inner; fi"
    fi
    local _l2="if ccfind --capabilities 2>/dev/null | grep -qx resume; then ccfind $_args; else $_inner; fi"
    if [[ -n "$1" && "$1" != "?" ]]; then
      _rcmd="cd ${(q)1} && exec \"\$SHELL\" -ic ${(q)_l2}"
    else
      _rcmd="exec \"\$SHELL\" -ic ${(q)_l2}"
    fi
  }

  # ---- ccfind --resume <id> ---------------------------------------------------
  if [[ -n "$resume_id" ]]; then
    if (( ${#remote_hosts} )); then           # -H <host> --resume <id>: that host's
      if (( ${#remote_hosts} != 1 )); then
        print -u2 -r -- "${_CCF_ERR}ccfind: --resume takes one host${_CCF_OFF} (got: ${remote_hosts[*]})"
        return 2
      fi
      _ccfind_remote_cmd "${remote_hosts[1]}" "${resume_cwd:-?}" "$resume_id" "" "$resume_cfgdir"
      ssh -t "${remote_hosts[1]}" "$_rcmd"
      return $?
    fi
    # Here: find the seat and the cwd the transcript lives under, unless the
    # machine that found the session already said.
    local _rc="$resume_cfgdir" _rw="$resume_cwd" _rl
    local -a _rf
    if [[ -z "$_rc" ]]; then
      for _rl in "${prof_labels[@]}"; do
        _rf=("${prof_cfgdir[$_rl]}"/projects/*/"$resume_id".jsonl(N))
        (( ${#_rf} )) && { _rc="${prof_cfgdir[$_rl]}"; break; }
      done
    fi
    if [[ -z "$_rc" ]]; then
      print -u2 -r -- "${_CCF_ERR}ccfind: no session $resume_id here${_CCF_OFF} (looked in: ${(j:, :)${(v)prof_cfgdir}})"
      return 1
    fi
    if [[ -z "$_rw" ]]; then
      _rf=("$_rc"/projects/*/"$resume_id".jsonl(N))
      (( ${#_rf} )) && _rw="$(_ccfind_cwd "${_rf[1]}")"
    fi
    _ccfind_resume_local "${_rw:-?}" "$resume_id" "$_rc"
    return $?
  fi

  local _any_local=0 _r0
  for _r0 in "${prof_roots[@]}"; do [[ -d "$_r0" ]] && { _any_local=1; break; }; done
  if (( ! _any_local && ${#remote_hosts} == 0 )); then
    print -u2 -r -- "${_CCF_ERR}❌ No Claude sessions directory found${_CCF_OFF} (looked in: ${prof_roots[*]})"
    [[ -n "$emit" ]] && _ccfind_emit      # a document, then the failure status
    return 1
  fi

  # Directory-scope encoding, shared by local and remote: Claude encodes a
  # session's cwd as the dir name with every character outside [a-zA-Z0-9]
  # turned into "-", so /home/user/code → -home-user-code. It is NOT just "/"
  # — a dot or an underscore is flattened the same way, which is why
  # ~/.zsh/ccfind lands in -Users-me--zsh-ccfind (two dashes: one for the "/",
  # one for the "."). Encoding only the slash silently matched nothing for
  # every dotted or underscored path, `-d .` in a dotfile repo included.
  #
  # Scope then matches that encoded name exactly (-x) or as a parent as well
  # (encoded + "-", the default subtree behaviour). Note the abs path is
  # resolved *locally* — with remote hosts, pass the path as it exists there.
  #
  # -x with no -d means "here": the flag's whole point is the current dir, and
  # requiring `-x -d .` would just be ceremony.
  (( exact )) && [[ -z "$scope" ]] && scope=.
  if [[ -n "$scope" ]]; then
    abs="${scope:A}"                     # resolve . / symlinks / relative
    enc="${abs//[^a-zA-Z0-9]/-}"
  fi

  # Kick off the remote fan-out first so it overlaps with the local grep.
  # The worker script goes over stdin (`sh -s`) — nothing is installed on the
  # hosts, and only per-hit TSV metadata comes back, never transcript bodies.
  local rtmpdir=""
  if (( ${#remote_hosts} > 0 )) || [[ "$tabs_cfg" == "1" ]]; then
    rtmpdir="$(mktemp -d "${TMPDIR:-/tmp}/ccfind.XXXXXX")" || return 1
    trap '[[ -n "$rtmpdir" ]] && rm -rf -- "$rtmpdir"' EXIT
  fi
  if (( ${#remote_hosts} > 0 )); then
    local _rscript
    _rscript="title_awk=${(qq)_CCFIND_TITLE_AWK}"$'\n'"cwd_awk=${(qq)_CCFIND_CWD_AWK}"$'\n'"$(cat <<'RSEOF'
# ccfind remote worker — runs on each CCFIND_HOSTS host via `ssh <host> sh -s`.
# args: $1=query (may be empty)  $2=max  $3=encoded cwd-scope prefix (may be
#       empty)  $4=the -d path as typed (may be empty)  $5=1 for -x
#       $6=1 for a case-sensitive match, 0 to fold (already resolved by the
#       caller, so `smart` is decided once for the whole fan-out)
#       $7=1 for --running (only sessions running there now)
#       $8=1 for -a (also list Remote Control server sessions)
#
# Emits one header line, then records:
#   #ccfind mode=<remote|fallback> [reason=<why>]
#   epoch<TAB>profile<TAB>cfgdir<TAB>id<TAB>cwd<TAB>mtime<TAB>snippet<TAB>path<TAB>title
# newest first. The caller prefixes the host it dialled; it never appears here.
# A host with its own ccfind also reports what runs there right now, one line
# per session, after the records (asked for with CCFIND_STATUS=1, which an
# older ccfind ignores, so it simply sends none):
#   #running<TAB>id<TAB>tmux|term<TAB>pid<TAB>tty<TAB>socket flag<TAB>tmux session<TAB>window<TAB>pane
#   #anchor<TAB>id      (a Remote Control server session, sent only when -a showed it)
#
# Two ways to produce those records, tried in that order, in ONE connection —
# a separate capability probe would double the ssh cost of every host in a
# fan-out already bounded by a connect timeout:
#
#   remote   — the host has its own ccfind, so ask it: `ccfind --tsv -l` reads
#              that machine's OWN config, which is the only thing that knows
#              what profiles live there. This is what makes multi-profile work
#              across the fleet.
#   fallback — walk ~/.claude/projects the way this worker always has. One
#              nameless profile, because without ccfind there is nothing to
#              enumerate the others.
#
# `command -v ccfind` is useless here: ccfind is a zsh *function* sourced from
# an interactive rc, invisible to this shell. So look for the file, at the
# conventional locations and at $CCFIND_REMOTE_PATH if the caller set one.
# `zsh -f` skips the rc entirely (fast, and no surprises from someone's
# prompt), and sourcing the file still auto-loads the .env beside it — which
# is where that host's CCFIND_PROFILES lives.
q="$1"; max="${2:-10}"; enc="$3"; dpath="$4"; exact="$5"; csens="$6"; running="${7:-0}"; showall="${8:-0}"
root="$HOME/.claude/projects"
# grep's fold flag, as a word that is empty when unwanted — this is POSIX sh,
# so there are no arrays; the unquoted expansions below are deliberate.
if [ "$csens" = 1 ]; then gi=""; cmode=sensitive; else gi="-i"; cmode=insensitive; fi

# The host's own config is the whole point of asking it, so make sure it is the
# ONLY config in play: drop any CCFIND_* the caller's environment managed to
# leak across. A real ssh forwards nothing by default, but a transport that does
# (SendEnv, or a stand-in during testing) would otherwise have this host
# searching the CALLER's profile directories under its own name.
unset CCFIND_PROFILES CCFIND_HOSTS CCFIND_TABS CCFIND_MAX CCFIND_INTERACTIVE \
      CCFIND_COLOR CCFIND_REMOTE_RESUME CCFIND_PROFILE_PATH CCFIND_PROFILE_CMD \
      CCFIND_CASE CCFIND_TMUX CCFIND_STATUS CCFIND_RECENT CCFIND_SHOW_ALL CCFIND_HIDE_RC

# Try EVERY candidate, not just the first one that exists. A host can easily
# carry more than one clone — one left where the tool used to live, one where it
# lives now — and stopping at the first lets a stale copy that cannot answer
# shadow a current one at the very next path, taking the whole host down to the
# filesystem walk. (Seen in the field: a pre-split ~/ccfind shadowing
# ~/.zsh/ccfind, the host reporting itself incompatible while a perfectly good
# ccfind sat one line further down this list.) So "incompatible" means every
# candidate was tried and none of them answered.
cc_found=0
if command -v zsh >/dev/null 2>&1; then
  for c in $CCFIND_REMOTE_PATH "$HOME/ccfind/ccfind.zsh" "$HOME/.zsh/ccfind/ccfind.zsh" \
           "$HOME/.config/ccfind/ccfind.zsh"; do
    [ -n "$c" ] && [ -r "$c" ] || continue
    cc_found=1
    # -l pins it local: this host must not fan out to hosts of its own, whatever
    # its .env says. An older ccfind rejects --tsv and exits non-zero, which is
    # what moves us on to the next candidate — and, with none left, into the
    # fallback, so a fleet mid-upgrade degrades instead of erroring.
    # Rebuilding the arg list is safe here: every positional this worker was
    # given is already saved in a named variable above.
    set -- --tsv -l -n "$max"
    [ -n "$dpath" ] && set -- "$@" -d "$dpath"
    # A ccfind predating -x rejects it and exits 2 — which is exactly the
    # "try the next candidate, else fall back" path below, and the fallback
    # honours exact itself. So an old host narrows correctly instead of
    # quietly widening to the whole subtree.
    [ "$exact" = 1 ] && set -- "$@" -x
    # Case travels two ways on purpose. CCFIND_CASE in the environment beats the
    # host's own .env, so a host that has set a default cannot quietly answer a
    # different question than the one asked — and a ccfind too old to know the
    # variable simply ignores it, which is already the insensitive default.
    # The -s flag is what makes a SENSITIVE search safe on such a host: it is
    # rejected, the candidate exits non-zero, and we drop to the filesystem walk
    # below — which honours $csens itself. Without it an old host would silently
    # return insensitive hits under a sensitive search, which is the one failure
    # mode worth a fallback.
    [ "$csens" = 1 ] && set -- "$@" -s
    # --running is asked of the host itself, so it narrows BEFORE its cap. A
    # ccfind predating it rejects it and the host drops to the walk below,
    # whose hits carry no running status and so are filtered out by the caller.
    [ "$running" = 1 ] && set -- "$@" --running
    # -a travels as CCFIND_SHOW_ALL, which an older ccfind ignores (and it
    # hides nothing anyway), instead of a flag it would reject.
    out=$(CCFIND_CASE="$cmode" CCFIND_STATUS=1 CCFIND_SHOW_ALL="$showall" zsh -fc 'source "$1"; shift; ccfind "$@"' _ "$c" "$@" -- "$q" 2>/dev/null)
    # Exit status alone decides, NOT whether anything came back: a search that
    # legitimately matched nothing is a successful remote search, and testing
    # for output would demote it to a fallback — a pointless second walk of the
    # disk, reported as a capability the host actually has.
    if [ $? -eq 0 ]; then
      echo "#ccfind mode=remote"
      [ -n "$out" ] && printf '%s\n' "$out"
      exit 0
    fi
  done
  if [ "$cc_found" = 1 ]; then
    echo "#ccfind mode=fallback reason=incompatible"
  else
    echo "#ccfind mode=fallback reason=not-installed"
  fi
else
  echo "#ccfind mode=fallback reason=no-zsh"
fi

[ -d "$root" ] || exit 0
if stat -c %Y "$root" >/dev/null 2>&1; then
  ep() { stat -c %Y "$1"; }                                    # GNU
  mt() { stat -c %y "$1" | cut -d. -f1; }
else
  ep() { stat -f %m "$1"; }                                    # BSD
  mt() { stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$1"; }
fi
if [ -n "$enc" ] && [ "$exact" = 1 ]; then
  files=$(find "$root/$enc" -maxdepth 1 -name '*.jsonl' -type f 2>/dev/null)
elif [ -n "$enc" ]; then
  files=$(find "$root/$enc" "$root/$enc"-* -maxdepth 1 -name '*.jsonl' -type f 2>/dev/null)
else
  files=$(find "$root" -mindepth 2 -maxdepth 2 -name '*.jsonl' -type f 2>/dev/null)
fi
[ -n "$files" ] || exit 0
if [ -n "$q" ]; then
  files=$(printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 grep -lF $gi -- "$q" 2>/dev/null)
  [ -n "$files" ] || exit 0
fi
tab=$(printf '\t')
printf '%s\n' "$files" | while IFS= read -r f; do
  [ -f "$f" ] && printf '%s\t%s\n' "$(ep "$f")" "$f"
done | sort -t "$tab" -k1,1rn | head -n "$max" | while IFS="$tab" read -r e f; do
  id=$(basename "$f" .jsonl)
  # $cwd_awk is prepended like $title_awk: the rule in _ccfind_cwd.
  cwd=$(grep -o '"cwd":"[^"]*"' "$f" 2>/dev/null | awk -v d="$(basename "$(dirname "$f")")" "$cwd_awk")
  [ -n "$cwd" ] || cwd="?"
  snippet=""
  if [ -n "$q" ]; then
    if [ "$csens" = 1 ]; then lq="$q"; else
      lq=$(printf '%s' "$q" | tr '[:upper:]' '[:lower:]'); fi
    snippet=$(grep $gi -m1 -F -- "$q" "$f" 2>/dev/null | tr -d '\000-\037' \
      | awk -v q="$lq" -v cs="$csens" '{l=(cs=="1"?$0:tolower($0)); p=index(l,q); if(p>0){s=p-45; if(s<1)s=1; print substr($0,s,120)}}')
  fi
  # $title_awk is prepended to this script by the caller — one copy of the parser.
  title=$(grep -E '"type":"(custom-title|ai-title|summary)"' "$f" 2>/dev/null | awk "$title_awk")
  # profile and cfgdir: nameless, and the one dir this path knows about.
  printf '%s\t\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$e" "$HOME/.claude" "$id" "$cwd" "$(mt "$f")" "$snippet" "$f" "$title"
done
exit 0
RSEOF
)"
    # Each worker runs in a wrapper subshell that records ssh's exit code in a
    # per-host .rc file — zsh's `wait <pid>` returns 127 for already-reaped
    # children, so the status can't be collected from wait itself.
    local h
    for h in "${remote_hosts[@]}"; do
      (
        command ssh -o BatchMode=yes -o ConnectTimeout=6 -- "$h" \
          "CCFIND_REMOTE_PATH=${(q)_cfg_remote_path} sh -s -- ${(q)query} ${(q)max} ${(q)enc} ${(q)abs} ${(q)exact} ${(q)csens} ${(q)running_only} ${(q)show_all}" \
          <<<"$_rscript" >"$rtmpdir/${h//\//_}.tsv" 2>/dev/null
        echo $? >"$rtmpdir/${h//\//_}.rc"
      ) &
    done
  fi

  # mtime printers, portable across GNU (Linux) and BSD/macOS stat
  local _statfn _epochfn
  if stat -c %y "$HOME" >/dev/null 2>&1; then
    _statfn() { stat -c '%y' "$1" | cut -d. -f1; }                       # GNU
    _epochfn() { stat -c '%Y' "$1"; }
  else
    _statfn() { stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$1"; }             # BSD
    _epochfn() { stat -f '%m' "$1"; }
  fi

  # Per-hit field extractor (id, cwd, ts, title, snippet) — shared by both code
  # paths so the picker and the flat list see identical data.
  _ccfind_extract() {
    _f="$1"
    _id="${_f:t:r}"
    _cwd="$(_ccfind_cwd "$_f")"
    _ts="$(_statfn "$_f")"
    _title="$(_ccfind_title "$_f")"
    if [[ -n "$query" ]]; then
      # The awk pass pulls the 120-char window to the match instead of taking
      # the head of the line, so it has to locate the match the same way grep
      # just did — folding both sides, or neither.
      _snippet="$(grep $_gcase -m1 -F -- "$query" "$_f" 2>/dev/null | tr -d '\000-\037' \
        | awk -v q="$( (( csens )) && print -rn -- "$query" || print -rn -- "${(L)query}" )" -v cs="$csens" \
              '{l=(cs?$0:tolower($0)); p=index(l,q); if(p>0){s=p-45; if(s<1)s=1; print substr($0,s,120)}}')"
    else
      _snippet=""
    fi
  }

  # ---- the record schema ---------------------------------------------------
  #   epoch \t host \t profile \t cfgdir \t id \t cwd \t ts \t snippet \t path \t title
  #
  # title is the session's name as `claude --resume` shows it ("" if it has
  # none yet — a session only gets one after its first exchange). host is "local" or the ssh alias; profile is the label the session's config
  # dir goes by ("" when the machine it came from has no profiles configured);
  # cfgdir is that dir, on whichever machine `host` names. Carrying the dir on
  # the record is what lets a hit be resumed into its own seat without the
  # caller having to look the label up — which matters once labels can come
  # from a *remote* host's config, where the caller has no table to look in.
  #
  # Each profile is searched and capped at max independently; remote hosts cap
  # at max per host; the merge re-caps.
  local -a records
  local local_count=0 _projdir_total=0
  local _pi _plabel _proot _pfxlabel
  # -R/--remote-only skips the local walk outright — note the `! remote_only` in
  # the loop condition. The profile table above is still resolved even so: the
  # tab labels, the positional <label> parse and the preview all read it, and
  # only the scan is skipped.
  (( remote_only && verbose )) && print -u2 -r -- "${_CCF_DIM}ccfind: local not searched (-R) — hosts only: ${(j:, :)remote_hosts}${_CCF_OFF}"
  # What runs here now, for the markers. Before the walk, because --running
  # narrows each profile to its running sessions BEFORE the per-profile cap:
  # a long-idle session that is still running must not be capped away by
  # newer ones that are not.
  (( remote_only )) || _ccfind_scan_running
  for (( _pi = 1; _pi <= ${#prof_labels} && ! remote_only; _pi++ )); do
    _plabel="${prof_labels[$_pi]}"
    _proot="${prof_roots[$_pi]}"
    # An unconfigured machine has one nameless profile: the label stays empty so
    # nothing downstream prints a "local:" nobody asked for.
    (( profiles_on )) && _pfxlabel="$_plabel" || _pfxlabel=""
    [[ -d "$_proot" ]] || continue
    local -a projdirs
    if [[ -n "$enc" ]] && (( exact )); then
      # Just the one project dir. This is also the only scope mode that cannot
      # over-match: `-d ~/code` picks up ~/code-scratch too (both encode to
      # -Users-me-code-…, and the encoding cannot say which dash was a "/"),
      # whereas an exact name is unambiguous.
      projdirs=("$_proot/$enc"(N/))
    elif [[ -n "$enc" ]]; then
      projdirs=("$_proot/$enc"(N/) "$_proot/$enc"-*(N/))
    else
      projdirs=("$_proot"/*(N/))
    fi
    (( _projdir_total += ${#projdirs} ))
    local -a pjsonls phits pfiles
    # (N) so empty projdirs don't trip NOMATCH and grep is never handed 0 files.
    pjsonls=($^projdirs/*.jsonl(N))
    (( ${#pjsonls} == 0 )) && continue
    if [[ -n "$query" ]]; then
      phits=("${(@f)$(grep -lF $_gcase -- "$query" "${pjsonls[@]}" 2>/dev/null)}")
    else
      phits=("${pjsonls[@]}")
    fi
    phits=(${phits:#})
    (( ${#phits} == 0 )) && continue
    # newest first; ls -t with an explicit list works on GNU and BSD alike
    pfiles=("${(@f)$(ls -t -- $phits 2>/dev/null)}")
    pfiles=(${pfiles:#})
    # Remote Control server sessions are hidden before the cap, so they never
    # take a slot from a session you would actually resume.
    if (( ! show_all && ${#anchor} )); then
      local -a _vis=()
      for _f in "${pfiles[@]}"; do
        if [[ -n "${anchor[local$_T${_f:t:r}]+x}" ]]; then (( hidden_rc++ ))
        else _vis+=("$_f"); fi
      done
      pfiles=("${_vis[@]}")
    fi
    if (( running_only )); then                  # a transcript is <session-id>.jsonl
      local -a _keep=()
      for _f in "${pfiles[@]}"; do
        [[ -n "${run_info[local$_T${_f:t:r}]+x}" ]] && _keep+=("$_f")
      done
      pfiles=("${_keep[@]}")
    fi
    (( local_count += ${#pfiles} ))
    for _f in "${pfiles[@]:0:$max}"; do
      _ccfind_extract "$_f"
      # Shown under -a: say what it is, since it has no title of its own here.
      [[ -z "$_title" && -n "${anchor[local$_T$_id]+x}" ]] && _title="Remote Control server"
      records+=("$(_epochfn "$_f")"$'\t'local$'\t'"$_pfxlabel"$'\t'"${prof_cfgdir[$_plabel]}"$'\t'"$_id"$'\t'"${_cwd:-?}"$'\t'"$_ts"$'\t'"${_snippet//$'\t'/ }"$'\t'"$_f"$'\t'"$_title")
    done
  done

  (( verbose && hidden_rc )) && print -u2 -r -- "${_CCF_DIM}ccfind: hid ${hidden_rc} Remote Control server session(s) here (-a shows them)${_CCF_OFF}"

  # A -d scope that matched no project dir in any profile (and no remote host).
  if [[ -n "$enc" ]] && (( _projdir_total == 0 && ${#remote_hosts} == 0 )); then
    [[ -n "$emit" ]] && { _ccfind_emit; return 0 }
    if (( exact )); then
      echo "No sessions recorded in $abs itself (-x excludes subdirectories)"
    else
      echo "No sessions recorded under $abs"
    fi
    return 0
  fi

  local remote_count=0
  if (( ${#remote_hosts} > 0 )); then
    # The ssh fan-out is the one step that can visibly stall (up to the 6 s
    # connect timeout per host), and until now it stalled silently. Say what is
    # being waited on, then erase the line — status, not output, so it goes to
    # stderr and only when there is a terminal there to redraw.
    local _busy=0
    if [[ -t 2 ]]; then
      _busy=1
      printf '%s⟳ searching %d host(s): %s…%s\r' \
        "$_CCF_DIM" ${#remote_hosts} "${(j:, :)remote_hosts}" "$_CCF_OFF" >&2
    fi
    wait   # all fan-out subshells; per-host status is in the .rc files
    (( _busy )) && printf '\033[2K\r' >&2
    local -a _rfailed
    local -A _rmode _rreason
    local line _hrc _ltabs _rr _rid
    for h in "${remote_hosts[@]}"; do
      _hrc="$(cat -- "$rtmpdir/${h//\//_}.rc" 2>/dev/null)"
      if [[ "$_hrc" != "0" ]]; then
        _rfailed+=("$h")
        continue
      fi
      # First line is the worker's header: which of its two paths ran, and why.
      # Everything after it is records, which only need the host slotted in.
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        if [[ "$line" == '#ccfind '* ]]; then
          _rmode[$h]="${${line#*mode=}%% *}"
          [[ "$line" == *reason=* ]] && _rreason[$h]="${line#*reason=}"
          continue
        fi
        # A session running on that host, as its own ccfind saw it (sent only
        # because we asked: see CCFIND_STATUS in the worker).
        if [[ "$line" == '#anchor'$'\t'* ]]; then
          _rid="${line#*$'\t'}"
          anchor[$h$_T$_rid]=1
          continue
        fi
        if [[ "$line" == '#running'$'\t'* ]]; then
          _rr="${line#*$'\t'}"
          _rid="${_rr%%$'\t'*}"
          run_info[$h$_T$_rid]="${_rr#*$'\t'}"
          continue
        fi
        # A host whose ccfind predates titles sends 8 fields; pad it to the 9
        # every record here carries, or its path would be read as the title.
        _ltabs="${line//[^$'\t']/}"
        (( ${#_ltabs} == 7 )) && line+=$'\t'
        records+=("${line%%$'\t'*}"$'\t'"$h"$'\t'"${line#*$'\t'}")
        (( remote_count++ ))
      done <"$rtmpdir/${h//\//_}.tsv"
    done
    # --running: the hosts' own ccfind narrowed already; a host that could not
    # (no ccfind, or one that predates --running) sent hits it knows nothing
    # about, and nothing unknown can be shown as running.
    if (( running_only )); then
      local -a _rkeep=(); local -a _rf
      for line in "${records[@]}"; do
        _rf=("${(@ps:\t:)line}")
        [[ "${_rf[2]}" == local || -n "${run_info[${_rf[2]}$_T${_rf[5]}]+x}" ]] && _rkeep+=("$line")
      done
      (( remote_count -= ${#records} - ${#_rkeep} ))
      records=("${_rkeep[@]}")
    fi
    (( ${#_rfailed} > 0 )) && print -u2 -r -- "${_CCF_WARN}ccfind: remote search failed on:${_CCF_OFF} ${_rfailed[*]}"
    # A host without ccfind is searched anyway, just under its default profile
    # only — which is a quiet half-answer, not an error, so it is reported at
    # -v rather than in your face on every search.
    if (( verbose )); then
      for h in "${remote_hosts[@]}"; do
        case "${_rmode[$h]-}" in
          remote)   print -u2 -r -- "${_CCF_DIM}ccfind: $h — searched with its own ccfind (its profiles apply)${_CCF_OFF}" ;;
          fallback) print -u2 -r -- "${_CCF_DIM}ccfind: $h — no usable ccfind (${_rreason[$h]-unknown}); searched ~/.claude only, so any other profile on that host is invisible${_CCF_OFF}" ;;
        esac
      done
    fi
  fi

  if (( ${#records} == 0 )); then
    [[ -n "$emit" ]] && { _ccfind_emit; return 0 }
    echo "No matching sessions."
    # An empty result is ambiguous on its own — a typo'd query and a scope that
    # excluded everything look identical. Spell out what the search actually
    # covered so the next attempt is an informed one.
    local -a _what
    [[ -n "$query" ]] && _what+=("query \"$query\"")
    # Only when it is ON: an insensitive search is the default, and naming it
    # here would pad every empty result with a line that rules nothing out.
    (( csens )) && _what+=("case-sensitive")
    (( running_only )) && _what+=("running sessions only")
    (( profiles_on && ! remote_only )) && _what+=("profiles: ${(j:, :)prof_labels}")
    (( remote_only )) && _what+=("hosts only (-R), local not searched")
    (( ${#remote_hosts} > 0 )) && _what+=("hosts: ${(j:, :)remote_hosts}")
    [[ -n "$abs" ]] && { (( exact )) && _what+=("in $abs only") || _what+=("under $abs") }
    (( ${#_what} > 0 )) && print -r -- "${_CCF_DIM}   ${(j: · :)_what}${_CCF_OFF}"
    return 0
  fi

  local -a merged
  merged=("${(@f)$(printf '%s\n' "${records[@]}" | sort -t$'\t' -k1,1rn)}")
  merged=(${merged:#})
  local total=$(( local_count + remote_count ))
  local truncated=0
  (( total > max )) && truncated=1
  # Rows for display/selection — the sortable record with its leading epoch
  # moved to the back, where it cannot shift the field numbers the fzf bindings
  # and the tab-view patterns are written against:
  # host \t profile \t cfgdir \t id \t cwd \t ts \t snippet \t path \t epoch \t title
  # rows_all keeps the full sorted list — it feeds the per-host tab views,
  # where a host shows its own newest hits even when none crack the global
  # top-max. rows is the capped slice everything else displays.
  local -a rows_all rows
  local _r
  for _r in "${merged[@]}"; do
    _ccfind_rec2row "$_r"; rows_all+=("$_row")
  done
  rows=("${rows_all[@]:0:$max}")

  [[ -n "$emit" ]] && { _ccfind_emit; return 0 }

  # Picker path: interactive requested AND fzf installed AND on a TTY — unless
  # -i was passed, which is the explicit "give me the picker" and so overrides
  # the TTY sniff as well as CCFIND_INTERACTIVE=0. (The default, TTY-sniffing
  # path is what makes `ccfind foo | less` fall back on its own; -i is for the
  # caller who knows better — a wrapper, or the README-SVG generator, which
  # drives the picker through a stub fzf with no terminal anywhere in sight.)
  if (( interactive )) && command -v fzf >/dev/null 2>&1 \
     && { (( interactive_forced )) || [[ -t 0 && -t 1 ]] }; then
    local _k="$_CCF_KEY" _o="$_CCF_OFF"
    local _enter="resume"
    (( use_tmux )) && _enter="resume in tmux"
    local header="${_k}↑/↓${_o} navigate · ${_k}Enter${_o} $_enter · ${_k}→${_o} preview · ${_k}←${_o} hide · ${_k}Esc${_o} cancel"
    if (( truncated )); then
      header="$header   ${_CCF_DIM}(showing $max of $total; raise with -n <max> or \$CCFIND_MAX)${_o}"
    fi

    # ---- the display column --------------------------------------------
    # fzf has no column model: with --with-nth it concatenates the chosen
    # fields and leaves them on the terminal's 8-column tab stops, so the cwd
    # and the snippet start somewhere different on every row. So compose ONE
    # pre-padded, pre-coloured field and show only that (--with-nth).
    # Alignment we control; the data fields stay plain behind it, which is
    # what lets the tab views filter on a bare "<label>\t" prefix and the
    # resume path parse fields it can trust. fzf strips the colour back off
    # whatever it hands us on the way out.
    integer w_host=0 w_cwd=0 w_title=0
    _ccfind_rel_width "${rows[@]}"
    local _dcwd _dlabel
    local _showhost=0
    (( ${#remote_hosts} > 0 || ${#prof_labels} > 1 )) && _showhost=1
    # host:profile once both axes are in play — a session on another machine's
    # personal seat is a different thing from one on its default seat.
    _ccfind_row_label() {
      if _ccfind_is_local "$_host"; then _dlabel="${_profile:-local}"
      elif [[ -n "$_profile" ]];   then _dlabel="${_host}:${_profile}"
      else                              _dlabel="$_host"; fi
    }
    for _r in "${rows[@]}"; do            # first pass: natural column widths
      _ccfind_parse_row "$_r"; _ccfind_row_label
      (( ${#_dlabel} > w_host )) && w_host=${#_dlabel}
      _dcwd="${_cwd/#$HOME/~}"
      (( ${#_dcwd} > w_cwd )) && w_cwd=${#_dcwd}
      (( ${#_title} > w_title )) && w_title=${#_title}
    done
    (( w_cwd > 44 )) && w_cwd=44          # a deep path must not push the snippet off-screen
    # The title is what tells two sessions in one dir apart, so it gets a column
    # of its own — sized to the rows, absent when none of them has a title (no
    # blank gutter on a host whose Claude predates titles).
    (( w_title > 48 )) && w_title=48
    # The marker column (● running / recent): present when any row, in any tab
    # view, has a marker, so switching views never shifts the columns.
    local _mkcol=0
    for _r in "${rows_all[@]}"; do
      _ccfind_parse_row "$_r"; _ccfind_mark
      [[ -n "$_mk" ]] && { _mkcol=1; break; }
    done

    local _crow _dhost
    _ccfind_disp_row() {   # <raw row> → the row plus a last field, its rendered line
      _ccfind_parse_row "$1"; _ccfind_row_label
      if _ccfind_is_local "$_host"; then _crow="$_CCF_PROF"; else _crow="$_CCF_HOST"; fi
      # $HOME is contracted for display only — the cd still uses field 3 — and a
      # path too long for the column keeps its tail, which is its telling half.
      _dcwd="${_cwd/#$HOME/~}"
      (( ${#_dcwd} > w_cwd )) && _dcwd="…${_dcwd[-(w_cwd-1),-1]}"
      # The snippet arrives with ~45 characters of lead-in before the match —
      # fine in the full-width flat list, but in the picker's last column that
      # lead is usually all you get, with the match itself off the right edge.
      # Pull the window forward so the reason the row matched leads the column.
      local _sn="$_snippet" _lsn _pre
      if [[ -n "$query" && -n "$_sn" ]]; then
        _lsn="${(L)_sn}"; _pre="${_lsn%%${(L)query}*}"
        (( ${#_pre} != ${#_lsn} && ${#_pre} > 14 )) && _sn="…${_sn[${#_pre}-11,-1]}"
      fi
      _ccfind_time_cell $w_rel "$_CCF_DIM"
      _dhost=""
      (( _showhost )) && _dhost="${_crow}${(r:$w_host:)_dlabel}${_CCF_OFF}  "
      local _dt="" _tt="$_title"
      if (( w_title )); then
        (( ${#_tt} > w_title )) && _tt="${_tt[1,w_title-1]}…"
        _dt="${_CCF_TITLE}$(_ccfind_hl "${(r:$w_title:)_tt}" "$query" "$_CCF_TITLE" "$csens")${_CCF_OFF}  "
      fi
      local _dm=""
      if (( _mkcol )); then _ccfind_mark; _dm="${_mk:- } "; fi
      # Field 12, after the display field: where it is running, in words, for
      # the preview header ({12}). Empty when it is not running.
      _ccfind_run_text "$_host" "$_id"
      # Pad on the plain text, colour after: an SGR run counts toward a string's
      # length but draws nothing, so padding a coloured field skews the column.
      print -rn -- "$1"$'\t'"${_dm}${_tcell}  ${_dhost}${(r:$w_cwd:)_dcwd}  ${_dt}${_CCF_SNIP}$(_ccfind_hl "$_sn" "$query" "$_CCF_SNIP" "$csens")${_CCF_OFF}"$'\t'"${_rtext}"
    }

    # Field 11 is the composed display line (built below); 1-10 are the data
    # fields, hidden — 1 (host) and 8 (path) feed the preview command, 3/4/5 the
    # resume, 9 the epoch behind the age, 10 the title. Matching therefore runs
    # over exactly what you can see.
    local withnth='11' pvcache=''
    if (( ${#remote_hosts} > 0 )); then
      pvcache="$rtmpdir/pv"
      mkdir -p -- "$pvcache"
    fi

    # Optional tab views (CCFIND_TABS=1): Tab/Shift-Tab cycle
    # All → <each profile> → <each host with hits>, rendered as a header bar.
    # Enabled when there's more than one view to show (multiple local profiles
    # and/or remote hosts). Needs fzf ≥ 0.45 for the transform action.
    local -a fzf_extra
    if [[ "$tabs_cfg" == "1" && -n "$rtmpdir" ]] && (( ${#remote_hosts} > 0 || ${#prof_labels} > 1 )); then
      autoload -Uz is-at-least
      local _fzfv="${$(fzf --version 2>/dev/null)%% *}"
      if [[ -n "$_fzfv" ]] && is-at-least 0.45 "$_fzfv"; then
        local tabsdir="$rtmpdir/tabs"
        mkdir -p -- "$tabsdir"
        # Views come from the *pre-cap* rows_all: a tab shows that profile/host's
        # own newest hits (up to max) even when none made the globally-capped All
        # view. Profiles/hosts with zero hits get no tab.
        # NB: the match must land in an array variable first — a ${(M)...}
        # with $'\t' inside (( )) silently mismatches (zsh arith quoting).
        local -a views vrows crows
        views=(All)
        crows=(); for _r in "${rows[@]}"; do crows+=("$(_ccfind_disp_row "$_r")"); done
        printf '%s\n' "${crows[@]}" >"$tabsdir/view-1.rows"
        # One view per local profile, then one per host. The two are matched on
        # different fields — a local profile is (host=local, profile=<label>),
        # a host is field 1 whatever its profiles turn out to be — so a host
        # tab holds every seat on that machine rather than splitting it.
        local _v _pat
        for _v in "${prof_labels[@]}" "${remote_hosts[@]}"; do
          if [[ -n "${prof_cfgdir[$_v]+x}" ]]; then
            (( profiles_on )) || continue          # one nameless profile: no tab
            _pat="local"$'\t'"${_v}"$'\t'"*"
          else
            _pat="${_v}"$'\t'"*"
          fi
          vrows=(${(M)rows_all:#$~_pat})
          (( ${#vrows} > 0 )) || continue
          views+=("$_v")
          crows=(); for _r in "${vrows[@]:0:$max}"; do crows+=("$(_ccfind_disp_row "$_r")"); done
          printf '%s\n' "${crows[@]}" >"$tabsdir/view-${#views}.rows"
        done
        printf '%s\n' "${views[@]}" >"$tabsdir/views"
        print -r -- 1 >"$tabsdir/cur"
        local tabhelp="${_k}Tab/⇧Tab${_o} views · ${_k}Enter${_o} $_enter · ${_k}→${_o} preview · ${_k}Esc${_o}"
        (( truncated )) && tabhelp="$tabhelp  ${_CCF_DIM}(showing $max of $total)${_o}"
        print -r -- "$tabhelp" >"$tabsdir/help"
        header="$(_ccfind_tab_header "$tabsdir")"
        fzf_extra=(
          --bind "tab:transform:zsh -c 'source ${(q)_CCFIND_SOURCE}; _ccfind_tab_shift ${(q)tabsdir} 1'"
          --bind "btab:transform:zsh -c 'source ${(q)_CCFIND_SOURCE}; _ccfind_tab_shift ${(q)tabsdir} -1'"
        )
      fi
    fi

    local -a rows_disp
    for _r in "${rows[@]}"; do rows_disp+=("$(_ccfind_disp_row "$_r")"); done

    local selected
    selected="$(
      printf '%s\n' "${rows_disp[@]}" \
        | fzf \
            --delimiter=$'\t' --with-nth=$withnth \
            --no-sort --ansi --reverse --height=80% \
            --header="$header" \
            --preview "zsh -c 'export CCFIND_PV_CACHE=${(q)pvcache} CCFIND_LOCAL_LABELS=${(q)${(j: :)prof_labels}} CCFIND_PV_QUERY=${(q)query} CCFIND_PV_CASE=${(q)csens}; source ${(q)_CCFIND_SOURCE}; _ccfind_preview {1} {8} {12}'" \
            --preview-window='hidden,right,60%,wrap' \
            --bind 'right:show-preview' \
            --bind 'left:hide-preview' \
            "${fzf_extra[@]}"
    )"
    [[ -z "$selected" ]] && return 0   # Esc / no match

    _ccfind_parse_row "$selected"
    if ! _ccfind_is_local "$_host"; then            # a session on another machine
      if [[ -n "$_cfg_remote_resume" ]]; then       # user override: fn <host> <cwd> <id>
        ${(z)_cfg_remote_resume} "$_host" "$_cwd" "$_id"
      else
        _ccfind_remote_cmd "$_host" "$_cwd" "$_id" "$_profile" "$_cfgdir"
        ssh -t "$_host" "$_rcmd"
      fi
      return $?
    fi
    # The row carries its own config dir, so the seat comes off the hit.
    _ccfind_resume_local "$_cwd" "$_id" "$_cfgdir"
    return $?
  fi

  # Flat-list path: original behaviour, plus a host tag on remote hits. Same
  # three lines per hit as before — timestamp + where, the matching snippet, the
  # resume command — now with the label colour carrying local-vs-remote and the
  # match lit inside the snippet. Every SGR here is empty when colour is off, so
  # a piped run emits exactly the bytes it always did.
  local resume shown=0 _tag _lm=""
  _ccfind_rel_width "${rows[@]}"
  # The marker column, as in the picker: present when any row has a marker.
  local _mkcol=0
  for _r in "${rows[@]}"; do
    _ccfind_parse_row "$_r"; _ccfind_mark
    [[ -n "$_mk" ]] && { _mkcol=1; break; }
  done
  for _r in "${rows[@]}"; do
    (( shown > 0 )) && printf '%s%s%s\n' "$_CCF_DIM" '──────────────────────────────────────────' "$_CCF_OFF"
    _ccfind_parse_row "$_r"
    if ! _ccfind_is_local "$_host"; then                   # a session on another machine
      _tag="${_CCF_HOST}${_host}${_profile:+:$_profile}${_CCF_OFF}${_CCF_DIM}:${_CCF_OFF}"
      if [[ -n "$_cfg_remote_resume" ]]; then
        resume="$_cfg_remote_resume ${(q)_host} ${(q)_cwd} ${(q)_id}"
      else
        _ccfind_remote_cmd "$_host" "$_cwd" "$_id" "$_profile" "$_cfgdir"
        resume="ssh -t $_host ${(qq)_rcmd}"
      fi
    else                                                   # local hit
      if [[ -n "$_profile" ]]; then
        _tag="${_CCF_PROF}${_profile}${_CCF_OFF}${_CCF_DIM}:${_CCF_OFF}"
      else
        _tag=""
      fi
      local _pfx=""
      _ccfind_pin_cfgdir "$_cfgdir" && _pfx="CLAUDE_CONFIG_DIR=${(q)_cfgdir} "
      if _ccfind_tmux_here; then
        _ccfind_tmux_line "$_cwd" "$_id" "$_cfgdir"
        resume="$_tline"
      elif [[ -n "$_cwd" && "$_cwd" != "?" && "$_cwd" != "$PWD" ]]; then
        resume="cd ${(q)_cwd} && ${_pfx}claude --resume $_id"
      else
        resume="${_pfx}claude --resume $_id"
      fi
    fi
    # Display-only contraction, as in the picker; the resume line printed two
    # lines down still carries the path in full.
    _ccfind_time_cell $w_rel "$_CCF_TS"
    _lm=""
    if (( _mkcol )); then _ccfind_mark; _lm="${_mk:- } "; fi
    printf '%s%s  %s%s\n' "$_lm" "$_tcell" "$_tag" "${${_cwd:-?}/#$HOME/~}"
    [[ -n "$_title" ]] && \
      printf '   %s%s%s\n' "$_CCF_TITLE" "$(_ccfind_hl "$_title" "$query" "$_CCF_TITLE" "$csens")" "$_CCF_OFF"
    [[ -n "$_snippet" ]] && \
      printf '   %s…%s…%s\n' "$_CCF_SNIP" "$(_ccfind_hl "$_snippet" "$query" "$_CCF_SNIP" "$csens")" "$_CCF_OFF"
    # Running right now: say where, and print what reaches it instead of a
    # resume line, which would start a second claude on it.
    if _ccfind_run_text "$_host" "$_id"; then
      printf '   %s● %s%s\n' "$_CCF_RUN" "$_rtext" "$_CCF_OFF"
      if [[ -n "$_racmd" ]]; then
        printf '   %s%s%s\n' "$_CCF_CMD" "$_racmd" "$_CCF_OFF"
      else
        local _fh=""; _ccfind_is_local "$_host" || _fh="-H ${(q)_host} "
        printf '   %s(finish it there; ccfind %s-f --resume %s starts a second one)%s\n' \
          "$_CCF_DIM" "$_fh" "$_id" "$_CCF_OFF"
      fi
    else
      printf '   %s%s%s\n' "$_CCF_CMD" "$resume" "$_CCF_OFF"
    fi
    (( shown++ ))
  done
  (( truncated )) && printf '%s… (%s total; raise with -n <max> or $CCFIND_MAX)%s\n' \
    "$_CCF_DIM" "$total" "$_CCF_OFF"
  return 0
}
