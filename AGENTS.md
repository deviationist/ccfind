# ccfind — agent index

`ccfind` fuzzy-finds and resumes past Claude Code sessions. `claude --resume` is
cwd-scoped and can't see sessions from other directories; `ccfind` greps the whole
`~/.claude/projects` tree (all cwds), newest-first, and resumes the chosen one.

**Entry point:** `ccfind.zsh` defines the `ccfind` function (sourced from `~/.zshrc`).
Config auto-loads from a gitignored `.env` beside the script (see `.env.example`).

## Command

```
ccfind [text...]                   literal, case-insensitive; newest-first
  -d <dir>     scope to sessions whose cwd is <dir> or below
  -x           exact scope: that dir ONLY, no subdirs (dir defaults to $PWD)
  -s | -I | -S case-sensitive / force-insensitive / smart-case (= CCFIND_CASE)
  -t | -T      resume inside tmux / in this terminal (= CCFIND_TMUX)
  --resume <id>  resume that session, no search (checks it is not running)
  -f           with --resume / Enter: start it even though it is running
  --running    only sessions running right now (green ●), on every searched host
  -a           also list Remote Control server sessions (= CCFIND_HIDE_RC=0)
  -n <max>     cap hits (default 10; = CCFIND_MAX)
  -N | -i      force flat-list / force picker (-i also overrides the TTY check)
  -C           no colour (= NO_COLOR=1 / CCFIND_COLOR=never)
  -v           note on stderr what each remote host was searched with
  -j | --tsv   machine output: JSON document / raw tab-separated records
  -r           also search CCFIND_HOSTS over ssh   (alias: ccfindr = ccfind -r)
  -H "<hosts>" search an explicit ssh-alias list (implies remote)
  -R           search the hosts INSTEAD of local (-R -H box1 = that host alone)
  -l           force local only (trumps -r / -H)
  -p <label>   scope local search to one CCFIND_PROFILES profile
  <label> ...  positional shorthand for -p (e.g. `ccfind work foo`; flags first)
```

- **Picker (default when `fzf` + TTY):** Enter cds to the session's cwd and runs
  `claude --resume <id>`; `→` previews the last user+assistant messages (`←` hides);
  Esc cancels. Falls back to a flat list (one resume command per hit) when `fzf` is
  absent, output is piped, `-N`, or `CCFIND_INTERACTIVE=0`.
- **Multi-host (`-r`/`-H`):** a self-contained POSIX worker runs over `ssh <host>
  sh -s` — nothing installed remotely, only per-hit metadata returns. Remote hits
  merge newest-first with a host column; resume asks the host's own ccfind (see
  *Remote resume* below). Host precedence: `-H` > env `CCFIND_HOSTS`
  > `.env`. Unreachable host = one stderr line, rest still show.
- **Which machines (`-r`/`-H` widen, `-R`/`-l` exclude):** `-r`/`-H` ADD hosts to the
  local search; the local walk is otherwise unconditional. `-R`/`--remote-only` takes
  the same host list and drops the local half — it is the only way to reach one host
  alone (`-R -H box1`). `-R` + `-l` is an error (nothing left to search), as is `-R`
  with no host resolved; `-p`/`<label>` under `-R` warns, since it scopes local only.
- **Remote profiles:** the worker looks for a ccfind ON the host (`$CCFIND_REMOTE_PATH`,
  `~/ccfind/ccfind.zsh`, `~/.zsh/…`, `~/.config/…` — `command -v` can't see a shell
  function) and runs `ccfind --tsv -l` there — **every** candidate is tried until one answers, so a stale clone at an earlier path can't shadow a current one, so that host's own `.env` decides its
  profiles; hits tag `<host>:<profile>` and resume pins that host's `CLAUDE_CONFIG_DIR`.
  No ccfind (or one too old for `--tsv`, which exits non-zero) → the filesystem walk,
  default profile only, quiet; `-v` reports which path each host took. Both live in
  ONE connection — a capability probe would double the ssh cost. The remote call
  `unset`s inherited `CCFIND_*` so only the host's config applies.
- **Session cwd** (`_ccfind_cwd`, `_CCFIND_CWD_AWK`, shared with the worker as
  `$cwd_awk`): the first recorded `cwd` that flattens to the transcript's project
  dir name, else the first `cwd`. A session that changed directory (`/cd`, a
  renamed dir) keeps its old path in its early records; the project dir is where
  `claude --resume` looks, so it decides.
- **Dir scope:** a project dir is named after the session's cwd with every
  non-alphanumeric char flattened to `-` (`~/.zsh/x` → `-Users-me--zsh-x` — the dot
  counts, not just the slash). `-d` matches that name *and* `name-*`, i.e. the
  subtree, which cannot distinguish `~/code/sub` from a sibling `~/code-sub`; `-x`
  matches the one name and is therefore unambiguous. Subtree hits are merged into
  the single newest-first list and share the `-n` budget, so sessions from the dir
  itself can be crowded out by busier sub-dirs — that is what `-x` is for.
- **Machine output:** `--json` (envelope: version/query/case_sensitive/case_mode/scope/scope_exact/total/shown/truncated/
  results[]; each result has `running`: null or where) and `--tsv` (the wire record,
  host column dropped — the caller knows the alias it dialled). Both imply no picker
  and no colour, and stay well-formed with zero results: a sentence where a document
  belongs would be parsed as a record. With `CCFIND_STATUS=1` in its env (set by the
  remote worker only), `--tsv` also sends `#running<TAB>id<TAB>tmux|term<TAB>pid<TAB>
  tty<TAB>sockflag<TAB>session<TAB>window<TAB>pane` lines after the records; a caller
  that predates them never asks, so never receives one.
- **Remote Control server sessions hidden** (`anchor[...]`, `_ccfind_anchor_ptrs`):
  a RUNNING session whose record's `bridgeSessionId` is the `sessionId` of a
  `<cfgdir>/projects/*/bridge-pointer.json` with `"source":"standalone"` is the
  session `claude remote-control` pre-creates for itself. Dropped before the `-n`
  cap (`hidden_rc`, reported at `-v`), from every listing; `-a` / `CCFIND_HIDE_RC=0`
  keep it, titled "Remote Control server" and `remote_control_server: true` in JSON.
  Remote: the caller sends `CCFIND_SHOW_ALL=0|1` (worker arg 8) so ONE rule applies
  to every host; hosts send `#anchor<TAB>id` lines when they show one. Undocumented
  internals (Claude Code 2.1.330): a stopped anchor is not recognisable, and a
  format change means nothing matches, never a wrong hide.
- **Markers:** green ● = running now (`run_info["host<TAB>id"]`, from
  `_ccfind_scan_running` here and `#running` lines from hosts; same record checks as
  `--resume`), yellow ● = transcript mtime within `CCFIND_RECENT` minutes (default
  15, `0` off), running wins; without colour recent is `○`. Flat list: a running hit
  gets a status line and the attach/switch command INSTEAD of a resume line (none
  when it runs outside tmux). Picker: field 12 = where it runs, for the preview
  header (`{12}`). `--running` narrows each local profile BEFORE its `-n` cap, is
  passed to hosts (worker arg 7) so they narrow before theirs, and drops remote hits
  with no status (fallback hosts).
- **Multi-profile — two sources, checked in order:** `CCFIND_PROFILES="label:dir …"`
  (env or `.env`), else **claude-profile** (`claude-profile list`, its stable
  `name<TAB>dir[<TAB>active]` porcelain; found as command/function, else
  `python3 <path>/claude-profile.py` at `$CCFIND_PROFILE_PATH` / `~/claude-profile/`
  / `~/.zsh/claude-profile/` / `~/.config/claude-profile/`; `$CCFIND_PROFILE_CMD`
  overrides). A profile whose dir is absent here is skipped, so shared config
  degrades per machine. Neither → single nameless `~/.claude`. `-v` names the source.
  NB a profile is a config *dir*; claude-profile's *accounts* (subscriptions sharing
  one dir) are invisible here and not ccfind's concern — sessions are per-dir.
  Both work on remote hosts too, since the host runs its own ccfind and resolves its
  own seats. Unions the dirs, tags each hit with its label. `ccfind foo` = all profiles;
  `ccfind <label> foo` / `-p <label>` = one. Resume runs under that profile
  (`CLAUDE_CONFIG_DIR=<dir> claude --resume`) — except when that dir IS the default
  `~/.claude`, which resumes with the variable unset: setting it also moves the
  global `.claude.json` into the config dir, so pinning the default seat lands on a
  never-onboarded `~/.claude/.claude.json` and opens the setup wizard. Remote hits
  carry the same test, resolved against the *host's* `$HOME` inside the ssh command.
  Unset → single `~/.claude` (unchanged).
- **Case:** `CCFIND_CASE=insensitive|sensitive|smart` (env or `.env`, default
  `insensitive`) sets it; `-s`/`-I`/`-S` override per call. `smart` = sensitive iff
  the query holds an ASCII capital, and it is resolved ONCE on the caller, before
  any host is dialled, so a fan-out asks every machine the same question. The
  worker sends the resolved mode two ways: `CCFIND_CASE=<mode>` in the remote
  ccfind's env (beats that host's `.env`, so its default cannot change the answer)
  and, when sensitive, `-s` on the argv — which a pre-`-s` ccfind rejects, exiting
  non-zero into the filesystem-walk fallback, which matches case itself. A
  sensitive search therefore narrows or falls back, never silently folds.
  `--json` carries the resolved boolean (`case_sensitive`) beside the mode it came
  from (`case_mode`); `_ccfind_hl`'s 4th arg and `CCFIND_PV_CASE` keep the list and
  preview highlights marking exactly what the grep matched.
- **Resume = `ccfind --resume <id>`** (`_ccfind_resume_local`; Enter calls it):
  never starts a second claude on a running session. **Running check**
  (`_ccfind_running`): Claude Code's `<cfgdir>/sessions/<pid>.json` (compact JSON)
  whose `sessionId` matches, the pid alive (`kill -0`), `procStart` equal to the
  process's start (`TZ=UTC ps -o lstart` on macOS; `/proc/<pid>/stat` field 22 on
  Linux) and `pidDomain` equal to this machine's (`darwin`; `linux:<machine-id>:
  <pid ns>`); formats read off live records 2026-11-26. Each check has a test with
  a negative control (dead pid, reused pid, foreign domain, no procStart). Running
  in a tmux pane (`_ccfind_find_pane`: claude or an ancestor is a `pane_pid`, on
  EVERY socket in `$TMUX_TMPDIR/tmux-<uid>/`, e.g. a server started with `-L <name>`; dead
  sockets skipped) → `[Y/n]` attach, or switch-client inside that same server;
  nested (inside tmux, other server, or `--from-tmux`) → refuse + the attach
  command. Running outside tmux → refuse, `-f/--force` overrides. **tmux is never
  assumed:** no tmux → nothing to find, "outside tmux".
- **tmux resume (`-t` / `CCFIND_TMUX=1`; `-T` off) of a session NOT running:**
  `tmux new-session -A -s cc-<cwd basename>-<id[1,8]> -c <cwd> "exec $SHELL -ic
  '<claude --resume …>'"` (`_ccfind_tmux_line`); inside tmux, `has-session ||
  new-session -d` then `switch-client` (never nested). `$SHELL -ic`, not bare:
  `claude` is often an rc function (tmux starts a window with `sh -c`). The
  caller's shell is not `cd`'d. No tmux → one stderr warning, plain resume
  (`_ccfind_tmux_here`, lazy so `-R` never warns).
- **Remote resume: the host decides** (`_ccfind_remote_cmd`). `ssh -t <host> 'cd
  <cwd> && exec "$SHELL" -ic "if ccfind --capabilities | grep -qx resume; then
  ccfind --resume <id> --as <host> --cfgdir … --cwd … [--from-tmux] [-t|-T]
  [-f]; else <the old plain/tmux resume>; fi"'`: the host checks its own
  processes and applies its own `CCFIND_TMUX`; `--from-tmux` because `$TMUX`
  is not sent over ssh. One connection; a host without a capable ccfind gets the
  old command. The flat list prints that same ssh line; for LOCAL hits it prints
  the plain (or tmux) line, unchecked, since a printed list can ask nothing.
  `CCFIND_REMOTE_RESUME` still wins over all of it.
- **Session title:** the name `claude --resume` shows, read from the transcript's own
  title records — last `custom-title` (`/rename`) beats last `ai-title` (generated,
  rewritten as the session grows) beats legacy `summary`. One awk program
  (`_CCFIND_TITLE_AWK`) does the pick + de-escape for both the local path and the
  remote worker's fallback walk (prepended to the worker as `title_awk=`). Shown as a
  bold line in the flat list, a column in the picker (capped at 48, absent when no row
  has one), the preview's header, and `title` in `--json`/`--tsv` (TSV field 9, last).
- **Time column:** every record carries the mtime as a string *and* the epoch it
  came from, so the age is computed at display time, never stored. Default `both`
  renders `2026-08-20 14:32:05  (5h ago)`; `CCFIND_TIME=abs` is the mtime alone
  (the pre-age output) and `rel` the age alone. One unit, truncated, right-aligned
  in the column's natural width so the column after it stays put; a negative delta
  (a remote host's clock running fast) clamps to `just now`. `--json`/`--tsv` never
  carry an age — a consumer has `epoch` and its own clock. `$CCFIND_NOW` freezes
  the clock, which is how the tests and the SVG generator stay reproducible.
- **Colour:** roles, not decoration — cyan = local profile label, magenta = remote
  host, bold yellow = the search term inside every snippet (list, picker and preview),
  green = the resume command, dim = timestamps/separators. Off whenever stdout is not
  a terminal, so piped output stays byte-plain; `CCFIND_COLOR=always|never`, `NO_COLOR`
  and `-C` override. Bold = the session title. The picker composes one pre-padded
  display field (field 11, `--with-nth=11`) so columns align; fields 1-10 stay plain
  for the resume/preview/tabs.
- **Tab views (`CCFIND_TABS=1`, multi-host/multi-profile picker, fzf ≥ 0.45):** header
  bar `All │ <profile> │ <host>…`, Tab/Shift-Tab cycle; each tab shows its own newest
  hits. Silently off below fzf 0.45.

## Env vars

| Var | Default | Purpose |
|---|---|---|
| `CCFIND_PROFILES` | unset | `label:configdir` pairs → search multiple local profiles (env or `.env`) |
| `CCFIND_HOSTS` | unset | ssh aliases for `-r`/`ccfindr` (env or `.env`) |
| `CCFIND_REMOTE_RESUME` | unset | override remote resume: called `<cmd> <host> <cwd> <id>` (wrap in tmux/screen) |
| `CCFIND_TABS` | unset | `1` → per-host tab views (fzf ≥ 0.45) |
| `CCFIND_TMUX` | 0 | `1` → sessions living on THIS machine resume inside tmux by default (`-t`/`-T` override; never nested; tmux optional) |
| `CCFIND_RECENT` | 15 | minutes a hit counts as recently active (yellow ●); `0` = off |
| `CCFIND_HIDE_RC` | 1 | hide the session a `claude remote-control` server keeps for itself; `0` lists it |
| `CCFIND_CASE` | insensitive | case matching: `insensitive` / `sensitive` / `smart` (`-s`/`-I`/`-S` override) |
| `CCFIND_TIME` | both | time column: `both` (mtime + age) / `abs` (mtime) / `rel` (age) |
| `CCFIND_MAX` | 10 | max hits printed/pickable |
| `CCFIND_INTERACTIVE` | 1 | `0` → default to flat list |
| `CCFIND_COLOR` | auto | `always` / `never`; auto = colour only on a terminal |
| `CCFIND_REMOTE_PATH` | unset | where ccfind lives on remote hosts, if unconventional |
| `CCFIND_PROFILE_PATH` | unset | where `claude-profile.py` lives, if unconventional (only when `CCFIND_PROFILES` is unset) |
| `CCFIND_PROFILE_CMD` | unset | command asked for profiles instead of claude-profile (`<cmd> list`); env only |

## Conventions

- Deps: zsh always; `fzf` for the picker; `python3` for the rich preview (both soft).
- `.env` is sourced inside function scope with the keys pre-`typeset`ed local, so it
  never leaks into the interactive shell.
- Portable across macOS (BSD `stat`) and Linux (GNU `stat`); no bashisms.
- **zsh does NOT expand `$'\t'` inside an associative-array subscript**: `a[x$'\t'y]`
  stores the six characters `$'\t'`. Lookups spelled the same way still match, so it
  hides until something splits the key. Build keys with a variable (`$_T`, a real
  tab): `run_info[$host$_T$id]`.
- Record schema (internal): `epoch \t host \t profile \t cfgdir \t id \t cwd \t ts \t
  snippet \t path \t title`. For display (`_ccfind_rec2row`) the leading epoch moves
  to field 9, before the title (field 10), so fields 1-8 keep the positions the fzf
  bindings name (`{1}` host, `{8}` path); the picker then appends an 11th composed
  display field and shows only that (`--with-nth=11`), plus a 12th: where the
  session runs, for the preview (`{12}`). `_ccfind_parse_row` takes
  path/epoch/title non-greedily and tolerates 10- to 12-field rows. EVERY record
  carries the title field — a pre-title host's 8-field wire line is padded at ingest,
  or its path would be read as the title. Colour lives in the display field ONLY — the
  data fields must stay parseable.
- Tests: `tests/run.sh` (bats; flat-list path, so no fzf/ssh/TTY needed). **Assert via
  `assert_contains`/`refute_contains`/`assert_equal`, never a bare `[[ … ]]`** — a
  false `[[ … ]]` mid-test does not fail a bats test (only a trailing one, or `[ … ]`). README
  images: `zsh tools/generate-readme-svg.zsh` — hermetic sandbox + stub `fzf`/`ssh`,
  runs the real tool with `CCFIND_COLOR=always`; commit the SVGs with the README.
  It draws the picker field fzf's `--with-nth` names (read off the captured argv)
  and aborts on a blank row: taking "the last field" blanked every picker image
  when field 12 was appended. After a change to the row fields, open the images.
