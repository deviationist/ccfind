# ccfind

**Fuzzy-find and resume past Claude Code sessions across every directory — with optional multi-host (fleet) and multi-profile search.**

`claude --resume` only lists sessions whose working directory matches the current
dir, so old conversations feel siloed by where you happened to be. In reality every
session is a `.jsonl` transcript under
`~/.claude/projects/<encoded-cwd>/<session-id>.jsonl`. `ccfind` greps the whole tree
(or a chosen subtree), lists matches newest-first, and either drops you into an
`fzf` picker (the default) or prints the exact resume command for each hit.

<div align="center">
  <img src="assets/demo-de0ffc.svg" alt="ccfind running: a search across two local profiles and one remote host, the picker listing the hits newest first, the selection moving down a row, and the preview pane opening on a session that lives on another machine">
</div>

## Install

```zsh
git clone <this-repo> ~/ccfind                     # or wherever you keep tools
echo 'source ~/ccfind/ccfind.zsh' >> ~/.zshrc
echo "alias ccfindr='ccfind -r'" >> ~/.zshrc       # optional: remote-search shorthand
exec zsh
```

- **Requires** zsh.
- **Soft dependency: `fzf`** — only the interactive picker uses it; the flat-list
  fallback needs just `grep` / `awk` / `ls`. `brew install fzf` (macOS) /
  `sudo apt install fzf` (Debian/Ubuntu) / <https://github.com/junegunn/fzf#installation>.
- **Preview pane** wants `python3` on PATH (preinstalled on macOS 12+ and Ubuntu
  22.04+); falls back to a raw `tail` of the transcript without it.

Optional per-machine config lives in a gitignored `.env` beside `ccfind.zsh` — copy
`.env.example` to `.env` and fill it in. See **Multi-host** below.

## Usage

```
ccfind <text...>                   # literal, case-insensitive search of all sessions
ccfind -d <dir> <text...>          # only sessions whose cwd is <dir> or below it
ccfind -d . <text...>              # scope to the current directory's subtree
ccfind -x <text...>                # only sessions whose cwd is EXACTLY $PWD (no subdirs)
ccfind -x -d <dir> <text...>       # same, for a directory other than $PWD
ccfind -s <text...>                # case-SENSITIVE match (-I forces insensitive)
ccfind -S <text...>                # smart-case: sensitive only if <text> has a capital
ccfind -t <text...>                # resume inside a tmux session (-T: in this terminal)
ccfind --resume <id>               # resume that session, checking it is not already running
ccfind -f --resume <id>            # start it even though it is running
ccfind --running [-r] [text...]    # only the sessions running right now (green ●)
ccfind -a <text...>                # also list Remote Control server sessions (hidden by default)
ccfind -n <max> <text...>          # cap the number of hits shown (default 10)
ccfind -N <text...>                # force the flat-list output (opt out of the picker)
ccfind -i <text...>                # force the picker on (overrides CCFIND_INTERACTIVE=0 + the TTY check)
ccfind [-d <dir>] [-n <max>]       # no query → just list the most recent sessions
ccfind -r <text...>                # also search the configured remote hosts (CCFIND_HOSTS)
ccfindr <text...>                  # alias for `ccfind -r` (define in ~/.zshrc)
ccfind -H "host-a host-b" <text...># search these ssh hosts (implies remote, overrides CCFIND_HOSTS)
ccfind -R <text...>                # search the hosts INSTEAD of local (-R -H box1 → that host alone)
ccfind -l <text...>                # force local only (trumps -r / -H)
ccfind <profile> <text...>         # scope local search to one CCFIND_PROFILES profile
ccfind -p <profile> <text...>      # same, explicit form
ccfind -C <text...>                # no colour (also: NO_COLOR=1, CCFIND_COLOR=never)
ccfind -v <text...>                # note on stderr what each host was searched with
ccfind -j <text...>                # print the hits as JSON (--tsv for the raw records)
```

### Interactive picker (default)

When `fzf` is installed and both stdin and stdout are TTYs, `ccfind` shows an `fzf`
picker of the hits — one aligned line per session: when it was last touched
and how long ago that was, which profile or host it belongs to, its working
directory, and the matching text with the search term picked out.

<div align="center">
  <img src="assets/picker-de0ffc.svg" alt="the ccfind fzf picker: six matching sessions, each row a timestamp and its age, the profile or host it belongs to, its working directory and the matching text with the search term highlighted">
</div>

| Key | Action |
|---|---|
| `↑` / `↓` | Move between hits |
| `Enter` | `cd` to the session's directory (when different from `$PWD`; see [A session that changed directory](#a-session-that-changed-directory)) and run `claude --resume <id>` in the current shell — or, with `-t` / `CCFIND_TMUX=1`, open it in a tmux session ([Resuming in tmux](#resuming-in-tmux)). A session that is already running is never started twice ([Resuming a session that is already running](#resuming-a-session-that-is-already-running)) |
| `→` | Open the **preview pane** — last ~8 user + assistant messages of the highlighted session (text only; tool calls/results reduced to `[tool: <name>]` / `[tool result]`, thinking blocks omitted) |
| `←` | Hide the preview pane again |
| `Esc` | Cancel — no `cd`, no resume |

The `cd` persists because `ccfind` is a function, not a subshell.

`→` opens the session next to the list — the last few messages, with the search
term highlighted where it hit, so you can tell two similar-looking sessions apart
before committing to one. On a remote hit the transcript is fetched over ssh on
demand (once per session, then cached for as long as the picker is open):

<div align="center">
  <img src="assets/preview-de0ffc.svg" alt="the ccfind picker with the preview pane open, showing the last messages of the highlighted session with the search term highlighted in them">
</div>

### Flat-list fallback

Each hit prints the session's timestamp and age + working directory, its title, a
snippet centred on the match, and the resume command (`cd <dir> && claude --resume <id>` when the
session lived elsewhere, so it reloads in its original project context — correct
`CLAUDE.md`, relative paths, git — else just `claude --resume <id>`). You get this
when `fzf` is absent, output is piped (no TTY), you pass `-N`/`--no-interactive`, or
`CCFIND_INTERACTIVE=0` is set.

<div align="center">
  <img src="assets/list-de0ffc.svg" alt="the ccfind flat list: each hit as a timestamp, its age and a profile-tagged directory, the matching snippet beneath it, and the exact resume command to copy">
</div>

```zsh
ccfind "connection refused"      # picker (if fzf+TTY) over the hits
ccfind -d ~/code/myproject       # everything done in that repo, newest first
ccfind -x                        # only sessions started right here, nothing from subdirs
ccfind -n 50 deploy              # show up to 50 hits (same as CCFIND_MAX=50)
ccfind -N deploy                 # flat-list output, copy/paste the resume command
ccfind deploy | less             # auto-flat-list (no TTY on stdout)
```

## Remote Control server sessions are hidden

`claude remote-control` pre-creates one session for itself when it starts
(`--create-session-in-dir`, on by default) so that claude.ai/code has somewhere
to land; `--name` titles it there. It is not meant to be talked to, and on a
machine that runs a Remote Control server it would otherwise sit near the top of
every listing as an empty, folderless row. ccfind hides it everywhere: in the
picker, the flat list, `--json`, `--running`, and in results from other hosts.
Sessions you start from claude.ai/code through that server are ordinary sessions
and stay listed.

`-a` / `--all` lists it for one call, labelled **Remote Control server**;
`CCFIND_HIDE_RC=0` (env or `.env`) lists it for good. In a search across hosts
the machine you search from decides, for every host. `-v` says how many it hid.

How it is recognised: while it runs, Claude Code's record of the session
(`<config dir>/sessions/<pid>.json`) is bridged to the claude.ai session named in
the server's `bridge-pointer.json` (`source: standalone`) in the project dir it
serves. Both files are Claude Code internals, so this is best effort: a server
session that is no longer running cannot be told apart, and should the format
change, nothing is hidden rather than the wrong thing.

## Markers: running now and recent activity

A hit can carry a marker in front of it, in the picker and in the flat list:

| Marker | Means |
|---|---|
| green **●** | the session is **running right now**, on that machine |
| yellow **●** | its transcript changed in the **last 15 minutes** (`CCFIND_RECENT`, in minutes; `0` turns it off) |

Running wins when both apply. Without colour (piped output, `NO_COLOR`, `-C`) the
recent marker is a hollow **○**, so the two still differ.

For a running session the picker's preview says where it runs ("running in tmux
session 'work' (window 2, pane 1) on host-a"), and the flat list adds that line and
prints what reaches it in place of a resume command, which would start a second
claude on it: `tmux attach -t '=work'` (`ssh -t <host> …` for another machine,
`tmux switch-client …` when you are inside that same tmux server). A session
running outside tmux gets no command, since nothing can join it.

`--running` lists only the sessions running right now, across every host you
search (`ccfind --running -r` is the fleet's live sessions). A long-idle
session that is still running is found even when newer hits would otherwise
fill the `-n` budget.

The markers are a snapshot taken when the search ran; Enter checks again before
it does anything. A host is asked what runs there by its own ccfind, in the
connection the search already makes. A host without ccfind sends no running
status, so its hits carry no green marker, and `--running` shows none of them.

## Resuming a session that is already running

Before it resumes anything, ccfind checks whether that session is running right
now, so it never starts a second `claude` on one conversation. Enter does this,
and so does `ccfind --resume <session-id>`, which resumes one session without
searching (`ccfind -H <host> --resume <id>` for one on another machine).

| The session is… | ccfind |
|---|---|
| not running | resumes it (in tmux if this machine opted in, see below) |
| running in a tmux pane | says where and asks **Attach to it instead? [Y/n]** (inside that same tmux server: **Switch to it**). No cancels; with nobody to ask (piped, a script) it prints the attach command |
| running in a tmux pane, and attaching would put tmux inside tmux | refuses, and prints the command to run from outside tmux |
| running outside tmux | refuses, naming its pid and terminal. `-f` / `--force` starts one anyway |

**How it knows.** Claude Code keeps a record of every running session in
`<config dir>/sessions/<pid>.json`. A crash leaves the record behind and pids
get reused, so ccfind also checks the process: it must be alive, have started
at the moment the record says (`procStart`), and belong to this machine
(`pidDomain`: the machine id and pid namespace on Linux). A stale or foreign
record never counts.

**tmux is never required.** The pane is only looked for when tmux is
installed, on every tmux server you own (a server started with `-L <name>` has
its own socket beside `default`, and a socket whose server has exited is
skipped). Without tmux, a running session simply counts as running outside
tmux.

**Sessions on another machine are resumed by that machine.** Enter on a remote
hit runs `ssh -t <host>`, which asks that host's own ccfind to `--resume` it:
only the host can see whether the session is running there, and the host's own
`CCFIND_TMUX` decides whether it opens in tmux. A host whose ccfind is missing,
or too old to know `--resume`, gets the plain resume ccfind always sent.

## Resuming in tmux

`-t` / `--tmux` resumes a session that is not running inside a tmux session
instead of in the current terminal. It is opt-in; to make it the default on a
machine, set it once there:

```zsh
# .env beside ccfind.zsh  (or export from ~/.zshrc)
typeset CCFIND_TMUX=1
```

`-T` / `--no-tmux` then resumes one call in the current terminal instead. The
setting belongs to the machine the session lives on: a session on a server
opens in tmux when that server sets `CCFIND_TMUX=1`, whatever the machine you
picked it from says. `-t` / `-T` on the call travel to the server as overrides.

- **One tmux session per Claude session.** It is named after the hit, as
  `cc-<dir>-<id>` (the cwd's last component and the first 8 characters of the
  session id, e.g. `cc-myproject-1a2b3c4d`). When claude exits, its tmux session
  closes.
- **Already inside tmux, nothing is nested.** On the same machine, the session
  is created detached and your tmux client switches to it (`prefix L` takes you
  back). Asked from inside tmux on another machine, the server resumes it in
  your pane, which your own tmux already keeps alive.
- **Your shell stays put.** The tmux session starts in the session's directory
  (`-c <cwd>`), so the shell you ran ccfind from is not `cd`'d, and detaching
  returns you to where you were.
- **Your `claude` wrapper still applies.** The window runs
  `"$SHELL" -ic 'claude --resume <id>'`, so a `claude` that is a function or alias
  in your rc (a profile switcher, say) is the one that runs, as it would at your
  prompt. Seat pinning is unchanged: `CLAUDE_CONFIG_DIR` goes on that inner
  command exactly as on the plain resume line.
- **No tmux on this machine:** one warning, then the plain resume.

The flat list prints, for a session on this machine, the plain command (or the
tmux line in tmux mode) without the running check, since a printed list can
ask nothing; `ccfind --resume <id>` is the checked way to run it. For a session
on another machine it prints the same `ssh -t …` line Enter runs.

## Directory scope: `-d` vs `-x`

Both narrow the search to a directory; they differ in whether the directory's
subtree comes along.

| | matches | typical use |
|---|---|---|
| `-d <dir>` | `<dir>` **and every directory below it** | "anything I did in this repo, or any repo under `~/code`" |
| `-x` (`--exact`) | `<dir>` **only** — no subdirectories | "just the sessions started right here" |

`-x` defaults its directory to `$PWD`, so `ccfind -x` needs no `-d`; pass
`-x -d <dir>` to pin another one. Neither flag looks at the files in the
directory — the scope is the working directory a session was *started* in, as
recorded in its transcript.

Why the distinction earns a flag: with `-d`, hits from the directory itself are
**not** separated out. Everything found in the subtree is merged into one list
sorted newest-first, and they all compete for the same `-n` slots (default 10) —
so from `~/code`, a handful of busy sub-repos can push every session started in
`~/code` itself off the end of the list, and the only thing distinguishing them
is the directory column you have to read. `-x` removes them from the search
instead of leaving you to spot them.

`-x` is also the one scope mode that cannot over-match. Claude Code names each
project directory after the session's cwd with every non-alphanumeric character
flattened to `-`, so `~/code` and `~/code-scratch` both encode to
`-Users-me-code…` and a subtree match can't tell a former `/` from a literal
`-`. An exact name has no such ambiguity.

## A session that changed directory

A session that moved (`/cd`, or a directory renamed and its transcript moved
with it) is filed under the new directory's project dir, but its early records
still name the old directory, which may be gone. ccfind takes the session's
directory from the project dir: the first recorded cwd whose flattened name
matches it. Only when none matches does it fall back to the first recorded cwd.
So the list shows, and Enter and `--resume` open, the directory `claude
--resume` will actually find the session from.

## Case matching

Matching folds case by default, which is what you want most of the time: you are
usually trying to remember a conversation, not to grep a codebase. But a
transcript is full of near-homographs — `Config` the type next to `config` the
variable, `ERROR` the log level next to `error` the word — and once the query is
one of those, folding is the thing standing between you and the session you meant.

Three flags, and a setting for whichever you want by default:

| | matches | |
|---|---|---|
| *(default)* | `foobar` finds `FooBar`, `FOOBAR`, `foobar` | what ccfind has always done |
| `-s`, `--case-sensitive` | `FooBar` finds `FooBar` only | when the casing *is* the distinction |
| `-I`, `--ignore-case` | folds, whatever the config says | the way back from a sensitive default |
| `-S`, `--smart-case` | folds until the query has a capital | the rg/fzf/vim convention |

```sh
ccfind config              # every casing (default)
ccfind -s Config           # the type, not the variable
ccfind -S config           # no capital typed → folds
ccfind -S Config           # a capital typed → sensitive
```

Smart-case is the one worth putting in the `.env`, because it reads intent off
the query rather than off a flag you have to remember to pass:

```sh
# .env beside ccfind.zsh  (or export from ~/.zshrc)
typeset CCFIND_CASE="smart"
```

`CCFIND_CASE` takes `insensitive` (the default), `sensitive`, or `smart`; the
flags override it per call, so a `smart` default still leaves `-s` and `-I` for
the times the query does not say what you meant.

Two details worth knowing:

- **"Has a capital" means an ASCII capital.** A query that expresses no case at
  all — a session id, a path, a non-Latin script — reads as "no case was
  intended", so smart-case folds it rather than guessing from its bytes.
- **In a fan-out, smart is resolved once, on your machine, before any host is
  dialled.** Every host is told sensitive-or-not, so they all answer the same
  question. A host running a ccfind too old to know `-s` rejects the call and
  falls back to its filesystem walk, which matches case itself — so it narrows
  correctly rather than quietly handing back folded hits.

The highlight follows the match: under `-s`, only the occurrences the search
actually hit are coloured, in the list and in the preview alike.

## Colour

Output is coloured when a human is looking at it and plain when anything else is.
The colours carry information rather than decoration:

- the **profile / host label** is cyan for a local profile and magenta for a remote
  host — the one glance that tells you whether `Enter` resumes here or over ssh;
- the **search term** is picked out inside every snippet, in the list, in the picker
  and in the preview pane, so you can see *why* each session matched;
- the **resume command** is green: the line you copy;
- the **marker** in front of a hit: green ● when that session is running right now,
  yellow ● when it was active in the last `CCFIND_RECENT` minutes (see
  [Markers](#markers-running-now-and-recent-activity));
- timestamps, ages, separators and the surrounding snippet text are dimmed out of the way.

Colour switches itself off the moment stdout is not a terminal, so
`ccfind foo | grep …`, `> file` and every script that parses the output see exactly
the same bytes they did before. To force the question:

| | |
|---|---|
| `-C` / `--no-color` | plain output for this call, whatever else is set |
| `NO_COLOR=1` | plain, per <https://no-color.org> |
| `CCFIND_COLOR=never` | plain |
| `CCFIND_COLOR=always` | coloured even when piped (what the README images use) |

## The time column

Every hit leads with when the session was last touched, as a timestamp **and** as
an age:

```
2026-08-20 14:32:05   (5h ago)  work:~/.zsh/ccfind
2026-08-18 09:07:11   (2d ago)  ~/code/api
2025-11-16 00:13:31  (9mo ago)  ~/code/older
```

The two answer different questions. The timestamp says *when* a session was, which
is what you want once you know which one you mean — matching it against a calendar,
a deploy, an incident. The age says *how long ago*, which is the question you are
actually asking while scanning a list, and the one a date makes you do arithmetic
for. Both come off the same mtime, so showing both costs columns and nothing else.

Ages are a single truncated unit — `just now`, `42m ago`, `5h ago`, `3d ago`,
`3w ago`, `9mo ago`, `2y ago` — never `1h 12m ago`. This column is scanned, not
read, and truncation means a row never claims to be newer than it is. They are
right-aligned to the widest age on screen, so the directory column stays put
however the units land.

Set `CCFIND_TIME` (env or `.env`) to change what the column holds:

| | |
|---|---|
| `both` *(default)* | the timestamp and the age |
| `abs` | the timestamp alone — what `ccfind` printed before ages existed |
| `rel` | the age alone, ~12 columns narrower, for a terminal where the snippet is worth more than the date |

`--json` and `--tsv` are unaffected: they carry the raw `epoch` and the `mtime`
string, never a rendered age, which would be wrong the moment the document is read.

## Multi-profile search

If you run Claude Code under more than one config dir — e.g. a separate `~/.claude`
and `~/.claude-personal` (`CLAUDE_CONFIG_DIR`) — `ccfind` searches all of them at
once and tags each hit with its profile. A profile is a *directory*: the sessions,
settings and memory live in it, which is why it is the unit ccfind works in. There are two ways to be multi-profile, and both
count:

**1. Tell ccfind** — space/comma-separated `label:configdir` pairs, where
`<configdir>` is the Claude config dir (the one containing a `projects/` subdir).
Order sets the tab order:

```zsh
# .env beside ccfind.zsh  (or export from ~/.zshrc)
typeset CCFIND_PROFILES="work:$HOME/.claude personal:$HOME/.claude-personal"
```

**2. Use [claude-profile](https://github.com/deviationist/claude-profile)** — if it
manages the seats on this machine, it already knows them, and writing them out again
here would be a second copy that drifts. When `CCFIND_PROFILES` is unset, ccfind asks
it (`claude-profile list`, its stable porcelain) and uses what it reports. Nothing to
configure: install both and multi-profile is simply on.

Explicit config wins — set `CCFIND_PROFILES` and claude-profile is not consulted at
all. Either way, a profile is only used if its dir actually exists here, so one
`.env` (or one claude-profile config) shared across a fleet degrades per machine
rather than inventing seats. Neither → a single nameless `~/.claude` profile, exactly
the behaviour before any of this existed.

`ccfind -v` says which of the two it used:

```
ccfind: profiles: claude-profile → work, personal
```

> **Upgrading with claude-profile installed:** searches that used to cover `~/.claude`
> alone now cover every profile it reports, and each hit's resume line pins its own
> `CLAUDE_CONFIG_DIR` — the hit already knows which profile it belongs to.

- **Union by default.** `ccfind foo` searches every configured profile; hits show a
  `work:` / `personal:` column (picker) or prefix (flat list).
- **Scope to one:** a leading label — `ccfind work foo` — or the explicit
  `-p work foo` restricts the local search to that profile. (Flags come before the
  label: `ccfind -N -n 20 work foo`.) The positional form only fires when the first
  word exactly matches a configured label, so ordinary searches are unaffected when
  multi-profile is off.
- **Correct resume.** Resuming a hit runs it under its own profile
  (`CLAUDE_CONFIG_DIR=<that dir> claude --resume <id>`), so a personal session
  reopens in the personal profile regardless of where you launched `ccfind`. The
  one exception is a profile whose dir *is* the default `~/.claude`: it keeps its
  label but resumes with nothing set, because `CLAUDE_CONFIG_DIR` also relocates
  the global `.claude.json` — naming the default dir would send Claude Code to an
  `~/.claude/.claude.json` that has never been onboarded, and open the first-run
  setup wizard instead of the session.
- **Profiles + hosts compose.** With both `CCFIND_PROFILES` and `CCFIND_HOSTS` set,
  `ccfindr foo` searches every local profile *and* every remote host; tabs become
  `All │ work │ personal │ <host>…`. Remote hosts have profiles of their own — see
  **Profiles on remote hosts** below.

## Multi-host search (opt-in per call)

Set `CCFIND_HOSTS` to a space/comma-separated list of ssh aliases — exported in the
environment, or as a `typeset` in the `.env` beside `ccfind.zsh` (see `.env.example`)
— then pass `-r`/`--remote` to fan the same search out to each host's
`~/.claude/projects` in parallel with the local one. Configuring the list alone
changes nothing: plain `ccfind` stays purely local, so you choose the scope on the
fly. The convenient way in is a `~/.zshrc` alias:

```zsh
# .env beside ccfind.zsh
typeset CCFIND_HOSTS="host-a host-b"

# ~/.zshrc
alias ccfindr='ccfind -r'    # ccfind incl. the remote hosts
```

- **The search runs remotely.** A small POSIX worker script is piped over
  `ssh <host> sh -s` (BatchMode, 6 s connect timeout) — nothing is installed on the
  hosts, and only per-hit metadata (id, cwd, mtime, snippet) comes back over the
  wire, never transcript bodies. Each host caps its hits at the same `-n` bound.
- **Merged display.** Remote hits interleave with local ones newest-first. The
  picker gains a host column (`local` / `<host>`); the flat list prefixes the cwd
  with `<host>:`.
- **Resuming a remote hit** runs `ssh -t <host> 'cd <cwd> && exec "$SHELL" -ic …'`,
  which hands the resume to that host's own `ccfind --resume <id>`, or runs plain
  `claude --resume <id>` when the host has no ccfind that knows `--resume` (see
  [Resuming a session that is already running](#resuming-a-session-that-is-already-running)).
  The interactive shell is deliberate: non-interactive ssh PATH usually lacks
  `claude`, and only the interactive rc loads ccfind and any `claude`-wrapper you
  have. The flat list prints that exact command, copy/paste-ready.
- **Remote preview** (`→` in the picker) fetches the highlighted transcript over ssh
  once into a per-invocation cache, then reuses it while you toggle the preview.
- **Per-call control:** `-r` opts in using the configured list; `-H "<hosts>"`
  searches an explicit list (implies remote, no `-r` needed); `-l`/`--local` forces
  local and trumps both. Host-list precedence: `-H` > exported `CCFIND_HOSTS` >
  `.env`. `-r` with no list configured warns on stderr and searches locally.
- **`-r` and `-H` widen; `-R` substitutes.** Both of the first two *add* the hosts to
  the local search — local is otherwise always searched — which is right when you are
  hunting a session and don't recall which machine it was on. When you do know,
  `-R`/`--remote-only` takes the same host list and drops the local half, so
  `ccfind -R -H box1` is box1 and nothing else. See **Searching one host, and only
  that host** below.
- **Failure is soft:** an unreachable host prints one
  `ccfind: remote search failed on: <host>` line to stderr and the rest still show.
- **`-d <dir>` / `-x` scoping** applies to the remotes too, but the path is resolved
  *locally* and matched as-is on each host — useful when the path exists on the
  hosts, a no-op filter otherwise. A host running a ccfind too old to know `-x`
  still narrows correctly: it declines the flag, and the worker's built-in
  fallback search applies the exact scope itself.

### Searching one host, and only that host

`-r` and `-H` are *widening* flags: they add the hosts to the local search rather
than replacing it, which is what you want when you're trying to find a session and
can't remember which machine it happened on. It is not what you want once you do
know — `ccfind -H box1 foo` still walks every local profile, and `ccfind box1 foo`
searches locally for the *word* "box1" (the bare-label shorthand resolves profile
labels, never host names).

`-R`/`--remote-only` is the third scope: the same host list, without the local half.

```zsh
ccfind -R -H box1 <text...>    # box1 alone
ccfind -R -H box1 -n 50        # …and with no query: everything resumable on box1
ccfind -R -H "box2,box1" foo   # both hosts, no local (the list splits on commas too)
ccfind -R foo                  # every host in CCFIND_HOSTS, no local
```

It composes with everything else — `-d`/`-x` scoping, the case flags, `-j`/`--tsv`,
the picker and its tabs (local profile tabs simply don't appear, since a view with
no hits gets no tab).

Two things it deliberately refuses rather than guesses at:

- **`-R` with `-l`** exits 2. `-l` drops the hosts and `-R` drops local; together
  they leave nothing to search. (`-l` overriding `-r` is a different case and still
  works — that's how you take the `ccfindr` alias back for one call.)
- **`-R` with no host resolved** — none configured and none passed — exits 2 rather
  than printing `No matching sessions.`, which would read as "that host has none"
  when the truth is that no host was ever dialled.

`-p <label>` (and the bare-label shorthand) scopes the *local* search, so under `-R`
it has nothing to act on and warns instead of silently doing nothing. To narrow to
one seat on a remote host, let that host's own ccfind do it — see below.

### Profiles on remote hosts

A remote host can have several Claude profiles too, and only that host knows what
they are. So when the worker lands, it looks for a ccfind **on that host** and asks
it, instead of guessing:

- **Host has ccfind** → the worker runs `ccfind --tsv -l` there. That reads the
  host's *own* `.env`, so its profiles are searched under its own labels, and hits
  come back tagged `<host>:<profile>` (`nas:media`). Resuming one runs
  `CLAUDE_CONFIG_DIR=<that host's dir> claude --resume …` over ssh, so it reopens in
  the right seat on the far end.
- **Host has no ccfind** → the worker walks `~/.claude/projects` exactly as it always
  did. That host contributes its **default profile only**; any other seat on it is
  invisible. This is a quiet fallback, not an error — `-v` reports it:

  ```
  ccfind: nas — no usable ccfind (not-installed); searched ~/.claude only,
          so any other profile on that host is invisible
  ```

Both happen in a single connection — the worker tries ccfind and falls back inline,
so nothing costs an extra round trip. An older ccfind that doesn't understand
`--tsv` exits non-zero and lands in the same fallback, so a fleet mid-upgrade
degrades rather than breaking.

ccfind is looked for at `$CCFIND_REMOTE_PATH`, then `~/ccfind/ccfind.zsh`,
`~/.zsh/ccfind/ccfind.zsh`, `~/.config/ccfind/ccfind.zsh` — **every** candidate is
tried until one answers, so a stale clone left at an old location can't shadow the
current one. A host only reports itself incompatible when none of them worked.
`command -v` is no use here — ccfind is a shell *function*, invisible to the
non-interactive shell the worker runs in — so it is the file that is looked for.

**Both ways of being multi-profile work out there**, because the host runs its own
ccfind and answers for itself: its `.env`, or its claude-profile (looked for at
`~/claude-profile/claude-profile.py`, `~/.zsh/…`, `~/.config/…`, or
`CCFIND_PROFILE_PATH` in its own `.env`). What will *not* work is an export in that
host's `~/.zshrc` — the worker deliberately runs `zsh -f`, skipping rc files, and
drops any `CCFIND_*` that leaked from the caller so the host's own config is the only
one in play.

## Machine-readable output

`-j`/`--json` prints the hits as one JSON document instead of a list:

```zsh
ccfind --json "connection refused" | jq -r '.results[] | "\(.host)\t\(.cwd)"'
```

```json
{
  "version": 1,
  "query": "connection refused",
  "case_sensitive": false,
  "case_mode": "insensitive",
  "scope": "",
  "scope_exact": false,
  "total": 6,
  "shown": 6,
  "truncated": false,
  "results": [
    {
      "epoch": 1786520941, "host": "nas", "profile": "media",
      "config_dir": "/home/you/.claude-media", "id": "e5710b93",
      "title": "Nightly backup connection refused",
      "cwd": "/srv/backup", "mtime": "2026-08-12 08:17:41",
      "snippet": "…", "path": "/home/you/.claude-media/projects/-srv-backup/e5710b93.jsonl",
      "running": {"in_tmux": true, "pid": 4123, "terminal": "pts/1",
                  "tmux_server": "", "tmux_session": "work", "tmux_window": "2", "tmux_pane": "1"},
      "remote_control_server": false
    }
  ]
}
```

`scope` is the resolved `-d` directory (empty when unscoped) and `scope_exact` says
whether `-x` restricted it to that directory alone. `case_sensitive` is how these
hits were actually matched and `case_mode` is the setting it came from — under
`smart` the boolean is already resolved against the query, so a consumer never has
to re-derive it. `host` is `local` or the ssh
alias; `profile` is empty on a machine with no profiles
configured; `config_dir` is the dir that hit belongs to, *on that machine*, which is
what a consumer needs to resume it into the right seat. `title` is the name
`claude --resume` lists the session under — a `/rename` if you gave it one, else
the generated title — and empty for a session too young to have one. `running` is
`null` unless the session was running when the search ran; then it says where
(`tmux_server` is `""` for the default tmux server, else `-L <name>` / `-S <path>`).
`remote_control_server` is `true` only for the session a Remote Control server
keeps for itself, which appears at all only under `-a` / `CCFIND_HIDE_RC=0`.
The document is well-formed
even when nothing matched (`"results": []`) — and JSON output never opens the picker
and is never coloured, whatever else is set.

`--tsv` prints the same records tab-separated, one per line, without the `host`
column: `epoch, profile, config_dir, id, cwd, mtime, snippet, path, title`. That is the
format ccfind speaks to itself over ssh (see **Profiles on remote hosts**), and it
is stable enough to script against — no escaping to undo, since tabs and control
characters are stripped from snippets and titles. `title` came last so the first eight
columns mean what they always did; a host whose ccfind predates it sends eight.

### Custom remote resume (screen, mosh, …)

For tmux, `-t` / `CCFIND_TMUX=1` is built in (see
[Resuming in tmux](#resuming-in-tmux)); this hook is for anything else, or for a
tmux setup of your own. By default, resuming a remote hit runs
`ssh -t <host> 'cd <cwd> && exec "$SHELL" -ic …'`, which asks the host's own
ccfind to `--resume` it (with the plain `claude --resume <id>` as the fallback). Set
`CCFIND_REMOTE_RESUME` to your own command or function and ccfind calls it as

```
<CCFIND_REMOTE_RESUME> <host> <cwd> <session-id>
```

instead — you own the connection. The common use is to land the remote session
inside a persistent multiplexer so a dropped link doesn't kill it. For example, a
function that ssh's in and attaches-or-creates a per-session tmux:

```zsh
# in ~/.zshrc (or a sourced file); then set CCFIND_REMOTE_RESUME=claude-ssh-tmux
claude-ssh-tmux() {
  local host=$1 cwd=$2 id=$3
  # tmux new-session -A attaches an existing session or creates it — so
  # reconnecting and resuming the same id re-attaches the live session.
  ssh -t "$host" tmux new-session -A -s "ccfind-$id" \
    "cd ${(q)cwd} && exec claude --resume $id"
}
```

When the hook is set it takes over every remote resume, with or without `-t`,
and skips the host's running check with it: the hook is handed host, cwd and
id, and what it does with them is up to it. The flat list prints the same
`<cmd> <host> <cwd> <id>` invocation, so it's copy/paste-able too.

### Per-host tab views (`CCFIND_TABS=1`)

fzf has no native tab widget, so this emulates one: with `CCFIND_TABS=1` set (env or
`.env`, next to `CCFIND_HOSTS`), the multi-host/multi-profile picker grows a tab bar
in the header — e.g. `All │ work │ personal │ host-a` — and `Tab` / `Shift-Tab` cycle
the views (current tab inverse-video, `All` first, empty views omitted). Each tab shows
**that host's own newest hits, up to `-n <max>`** — so a host whose sessions are all
older than the global top-`max` still gets a full tab. Needs **fzf ≥ 0.45** (Jan
2024); older fzf silently gets the plain merged list. No effect on the flat list,
local-only runs, or when `CCFIND_TABS` is unset.

<div align="center">
  <img src="assets/tabs-de0ffc.svg" alt="the ccfind picker with CCFIND_TABS=1: a tab bar reading All, work, personal, nas, with All selected, above the merged list">
</div>

## Notes

- **Sort order:** newest first, by the transcript file's last-modified time
  (`ls -t`) — most recently active session first. Resuming a session appends to its
  file, so it pops back to the top.
- Search is a **literal substring** (not regex), case-insensitive by default — see
  [Case matching](#case-matching) for `-s` / `-S` / `CCFIND_CASE`.
- The encoded project-dir name is lossy (every non-alphanumeric character becomes
  `-`), so the displayed
  working directory is read from the `cwd` field *inside* each transcript (exact).
- `CCFIND_MAX` caps how many results are printed / pickable (default 10; `-n <max>`
  overrides per-call). `CCFIND_INTERACTIVE` (default `1`) controls picker-vs-flat-list.
- Works the same on macOS and Linux; the only platform-conditional bit is the `fzf`
  install path.

## Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `CCFIND_PROFILES` | *(unset)* | Space/comma-separated `label:configdir` pairs → search multiple local Claude profiles. Unset = just `~/.claude`. |
| `CCFIND_HOSTS` | *(unset)* | Space/comma-separated ssh aliases for `-r`/`ccfindr`. Env or `.env`. |
| `CCFIND_REMOTE_RESUME` | *(unset)* | Command/function to resume a remote hit: called as `<cmd> <host> <cwd> <id>` instead of the built-in ssh, which also skips the host's running check. |
| `CCFIND_REMOTE_PATH` | *(unset)* | Where ccfind lives on the remote hosts, if not one of the conventional paths. Enables remote multi-profile. |
| `CCFIND_PROFILE_PATH` | *(unset)* | Where `claude-profile.py` lives, if not one of the conventional paths. Only consulted when `CCFIND_PROFILES` is unset. |
| `CCFIND_PROFILE_CMD` | *(unset)* | Command to ask for the profile list instead of `claude-profile` (called as `<cmd> list`, expecting `label<TAB>dir` lines). |
| `CCFIND_CASE` | `insensitive` | Default case matching: `insensitive`, `sensitive`, or `smart` (sensitive only when the query has a capital). `-s` / `-I` / `-S` override per call. |
| `CCFIND_TMUX` | `0` | `1` → sessions that live on this machine resume inside a tmux session by default (never nested inside tmux; needs tmux, which is otherwise not required). `-t` / `-T` override per call. |
| `CCFIND_TABS` | *(unset)* | `1` → per-host tab views in the multi-host picker (fzf ≥ 0.45). |
| `CCFIND_TIME` | `both` | Time column: `both` = mtime + age, `abs` = mtime only, `rel` = age only. |
| `CCFIND_RECENT` | `15` | Minutes a session counts as recently active (yellow marker). `0` turns the marker off. |
| `CCFIND_HIDE_RC` | `1` | Hide the session a `claude remote-control` server keeps for itself. `0` lists it; `-a` lists it for one call. |
| `CCFIND_MAX` | `10` | Max hits printed / pickable. `-n <max>` overrides per-call. |
| `CCFIND_INTERACTIVE` | `1` | `0` → default to the flat list instead of the fzf picker. |
| `CCFIND_COLOR` | `auto` | `always` / `never` override the "colour only on a terminal" default. `NO_COLOR` and `-C` also force plain. |

## Assets

The README images are regenerated by:

```sh
zsh tools/generate-readme-svg.zsh    # → assets/{demo,picker,preview,tabs,list}-<hash>.svg + README refs
zsh tools/generate-readme-svg.zsh /tmp/out   # fixed names elsewhere, README untouched
```

It builds a hermetic sandbox — a fake `$HOME` with two seeded Claude profiles, a
stub `ssh` standing in for the remote host, and a stub `fzf` that records the rows
the real picker is handed — and runs ccfind **unmodified** with
`CCFIND_COLOR=always`. The text in the images is therefore genuine output; only the
window chrome and fzf's own furniture are drawn. It runs against a copy of
`ccfind.zsh`, so your own `.env` never leaks into an image.

`demo.svg` is the same material on a CSS keyframe timeline — an SVG in an `<img>`
renders with scripting disabled but declarative animation live, which is what makes
it work on GitHub. The four stills cover the same ground for anything that doesn't
animate, and `prefers-reduced-motion` freezes the demo on its final frame.

Rerun it whenever the picker layout, the flat list or the colours change, and commit
the SVGs together with the README, whose `<img>` refs it rewrites (the hash in each
filename busts GitHub's image cache).

## License

MIT — see [LICENSE](LICENSE).
