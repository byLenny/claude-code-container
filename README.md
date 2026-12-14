<p align="center"><img src="webui/static/favicon.svg" width="72" alt="claude-dev icon"></p>

# claude-dev — multi-repo Claude Code Remote Control box

A Docker container that runs `claude remote-control` for every git repo you
drop into `/workspace`, keeps those sessions alive automatically, tracks
extra apt packages in a reviewable file, and gives you a small web dashboard
with a QR code per repo so you can connect from the Claude mobile app or
desktop app.

New here? [SETUP.md](SETUP.md) walks through first-time setup step by step.
This README is the quicker reference.

Clone the whole repo onto the machine that will run the container — don't
just copy `docker-compose.yml` out on its own, it builds from the
`Dockerfile`/`entrypoint.sh`/`scripts/`/`webui/` sitting next to it in this
same repo:

```bash
git clone https://github.com/byLenny/claude-code-container.git
cd claude-code-container
```

Run every `docker compose ...` command below from inside that folder.

## First-time setup

Optional but recommended — enables cloning repos from inside the container
(see [Adding repos](#adding-repos)):

```bash
cp .env.example .env
# edit .env and set GH_TOKEN to a GitHub personal access token
# (fine-grained with Contents read/write, or classic with the `repo` scope)
```

`.env` goes in the project root, next to `docker-compose.yml` — that's the
only place Compose looks for it. It's already in `.gitignore`.

```bash
docker compose up -d --build
```

Claude Code's Remote Control requires a **full interactive OAuth login** —
API keys and `claude setup-token` don't work for it, so this one step can't
be automated. Do it once, either from the host:

```bash
docker exec -it claude-dev sudo -u dev claude
# inside: run /login, finish the browser OAuth flow, then exit
```

or from a browser, if you set `WEB_TOKEN` in `.env` — open
`http://<host>:7681`, sign in with username `dev` and `WEB_TOKEN` as the
password, then run `claude` and `/login` the same way (see [Browser
terminal](#browser-terminal)).

The login is stored in the `claude-config` volume, so it survives restarts
and `docker compose up -d --build` afterwards — you won't need to log in
again unless you delete that volume.

Restart the container once after logging in so it picks up the credentials
and starts the per-repo servers automatically:

```bash
docker compose restart
```

## Approving a repo

Claude Code asks you to trust each repo folder, and once to enable Remote
Control. The supervised servers have no terminal to answer on, so approve
each new repo once (the dashboard flags the ones that need it):

```bash
docker exec -it claude-dev sudo -u dev approve-repo <name>
```

Answer `y` to the prompts, then press `Ctrl+C` once the session link
appears. Approvals are stored in the `claude-config` volume. From a browser
terminal, run `approve-repo <name>`.

## Adding repos

The quickest way: **paste a link in the dashboard.** The box at the top of the Dashboard
tab takes `owner/repo`, a `github.com/...` URL, several repo links, or an org/user link (you then
pick which of its repos to add). Each is cloned, trusted and started in the background. The same
thing is available to Claude as `add-repo owner/repo`, so a session that needs another repo can add
it itself (the managed rules file tells it how).

Claude Code asks you to trust a new folder before running its hooks and project settings. `add-repo`
pre-answers that only for **trusted owners**: your own GitHub account and any owner you have pasted a
link for (listed in `workspace/.devtools/trusted-owners.txt`; delete a line to revoke). Repos from
any other owner are cloned but wait for [approval](#approving-a-repo). Everything needs `GH_TOKEN`.

With `GH_TOKEN` set (see First-time setup), clone straight from inside the
container — no host-side git needed:

```bash
docker exec -it claude-dev list-repos              # see what you have access to
docker exec -it claude-dev add-repo owner/repo      # clone + trust + start its session
docker exec -it claude-dev clone-repo owner/repo    # older command, no auto-trust
docker exec -it claude-dev clone-repo owner/repo my-custom-name
```

`add-repo` takes the same references. The older `clone-repo` accepts anything `gh repo clone` does (`owner/repo`, a full
`https://github.com/...` URL, etc.), clones it into `./workspace/<name>`, and
registers its Remote Control server immediately — equivalent to running
`rescan-repos` afterwards, just in one step. A new repo still needs
[approving](#approving-a-repo).

The repository list is one flat list. Tick repos (or none, for all of them) and use the bar above it:
**Start**, **Stop**, **Restart**, **Pull latest** (fast-forward only; a repo that can't is reported and left
ticked) or **Remove**. A **Needs you** strip appears above the list only while something blocks work, each with
its fix: **Trust** for a repo waiting on the folder-trust prompt (pre-answers it in `.claude.json` and restarts
that repo's server; `scripts/trust-repo.sh`), **Allow** for a host the network filter blocked, and
**Update & restart** when the checked-out commit is behind origin (checked at most hourly).

You can still clone (or copy) a repo into `./workspace/<name>` on the host
yourself instead, then either:

```bash
docker exec -it claude-dev rescan-repos   # picks it up immediately, no restart
```

or just restart the container. Either way, each repo gets its own `claude
remote-control --spawn worktree --name <repo>` server, supervised and
auto-restarted if it crashes or the network drops for a while.

## Servers, sessions and worktrees

- One **server** runs per repo and hosts many **sessions**, up to
  `CLAUDE_CAPACITY` (default 4, set in `.env`).
- Sessions you start from the app each get their own git worktree. The
  session the server creates at startup works in the main checkout, so it
  shares files with your terminal work there.
- Stop, Restart and Remove act on the server, so they affect every session
  in that repo.
- Session status is shown in the Claude app. The dashboard only shows
  whether the server is running and how many extra worktrees exist.
- Don't rely on sessions resuming after a restart. `--continue` isn't used:
  it restores only the startup session and can't be combined with `--spawn`
  or `--capacity`.

## Removing repos

The dashboard's "Remove" button on a repo's card stops its server and
hides it from the list — it does **not** touch `./workspace/<repo>`,
since that'd mean deleting the checkout (and any uncommitted work in it)
permanently. Under the hood it appends the name to
`workspace/.devtools/packages.txt`'s sibling,
`workspace/.devtools/removed-repos.txt` (one name per line), which
`gen-supervisor-repos.sh` skips from then on.

That file is plain text and meant to be edited directly: delete a line
(or the whole file) and run `rescan-repos` to bring a repo back. Without
that, the repo's folder still exists with its `.git` intact, so it *would*
otherwise just come back on the next `rescan-repos` or container restart
— the file is what makes "removed" stick.

## Web dashboard

![Dashboard on desktop, with example data](docs/dashboard-desktop.png)

<img src="docs/dashboard-phone.png" alt="Dashboard on a phone, with example data" width="300">

Open `http://<host>:8811` (bound to `127.0.0.1` in the compose file on
purpose — put it behind Caddy/Tailscale rather than exposing it directly).
It lists every repo's server status, with a QR code (under **Show QR code**)
for pairing the Claude mobile app. The **Open in Claude** button is the same URL, for connecting from a desktop
browser or the Claude desktop app — both share the same session list since
it's tied to your account, not the device.

From here you can also start/restart/stop/remove a repo's Remote Control
server (see [Removing repos](#removing-repos) above for what "remove"
does and doesn't do), and, if the browser terminal is enabled,
list/create/rename/close its `tmux` sessions (see [Browser
terminal](#browser-terminal) below) — cloning a new repo is a
terminal-session job now (`clone-repo owner/repo`), not a dashboard one.
Because it can do all that, it requires the same
`WEB_TOKEN` login as the terminal (HTTP Basic Auth, username `dev`)
whenever one is set. Leaving `WEB_TOKEN` unset disables the terminal *and*
leaves the dashboard unauthenticated — at that point it's only as
protected as the `127.0.0.1` binding actually is (see SETUP.md's notes on
that binding for the Docker Desktop caveat), so setting a token is worth
doing even if you don't plan to use the terminal itself.

### One page, many tabs

The dashboard is a single page. Its first tab is the dashboard itself; everything else you
open becomes a tab next to it, and the left rail (a ☰ drawer on a phone) lists what you can open:

- **Terminals** — each tmux session opens in a tab (`＋ New terminal…` creates one, and the
  ⌨ button next to a repo starts one in that repo). Closing the tab leaves the session running.
- **Files** — browse `/workspace`, upload (button or drag-and-drop), download, create,
  rename/move and delete. Clicking a file opens it in an **editor tab** with syntax
  highlighting (Ctrl/Cmd+S saves; CRLF files stay CRLF; files over 2 MB or binary ones are
  download-only).

Any tab's ⇱ button pops it out into its own browser window (`?pop=…`), and **Dock back**
there returns it to the main page. Open tabs are remembered per browser. Tabs can be dragged to
reorder; middle-click closes one.

The browser's **Back** button walks back through tabs and folders instead of leaving the page,
and Back at the very start asks you to press it a second time (with a warning if an editor has
unsaved changes), so a stray swipe can't throw the page away.

The terminal is served through the dashboard under `/term/` (so a single port is enough behind
Caddy/Tailscale); the old direct `:7681` address keeps working. Everything sits behind the same
`WEB_TOKEN` login and can't leave `/workspace`. The editor is CodeMirror, vendored as
`webui/static/vendor/codemirror.js`; rebuild it with `npm install && npm run build` in
`webui/cm-src/`.

## Browser terminal

Optional — set `WEB_TOKEN` in `.env` (letters, digits, `-`, `_` only) and
restart to enable a full interactive terminal at `http://<host>:7681`, as
an alternative to `docker exec`. The same token also becomes the [web
dashboard](#web-dashboard)'s login, since it can start/stop sessions and
manage terminals, not just view them. `WEB_TOKEN` is only the password half of
a basic-auth login — the username is always `dev` (fixed, not set via
`.env`); when the browser prompts, put `dev` in the username field and
`WEB_TOKEN`'s value in the password field. (Formerly `TTYD_TOKEN` — that
name still works, with a deprecation warning, but rename it in `.env`
when convenient.)

**This is a real shell as `dev`** — the same access any Claude Code
session already has (sudo apt-get, whatever `GH_TOKEN` grants, etc.), not
scoped to anything in particular. `WEB_TOKEN` is the only thing gating
it, so treat it like a real password. Each session is backed by `tmux`,
which is a separate process the browser connection doesn't own — so
closing the tab never loses anything, and multiple sessions (and multiple
people) can be connected concurrently. Opening `http://<host>:7681`
directly attaches you to a single default session (`main`); the dashboard
at `http://<host>:8811` lists and creates named sessions, each with its
own starting folder, and can rename or close them too. Typing `exit` at the shell
prompt (not inside `claude` itself) ends a session for good instead of
just detaching from it. There's no per-session access control — anyone
with `WEB_TOKEN` can open or close any session, not just ones they
started. Same rule as the dashboard: it's bound to `127.0.0.1`, don't
expose it beyond that — though see [SETUP.md's notes on what that
password does and doesn't protect
against](SETUP.md#browser-terminal-and-dashboard-username-and-what-the-password-doesnt-protect-against)
before relying on it, especially on Docker Desktop.

On phones and tablets the terminal page shows a two-row key bar (symbols on their own bottom row; top row grouped: Esc/Tab, sticky
Ctrl/Alt, arrows, Enter/^C/^D, paging, symbols — swipe up on a symbol key for its alternate, e.g. `/` → `\`; swipe sideways on tmux's bottom status line to change tab) plus a **Cmds** panel of common
`claude` slash commands and a **Hist** panel of lines you've typed (kept only in that
browser's localStorage; Clear history wipes it), plus **Copy** / **Paste**: Copy opens a
full-screen text sheet you can long-press to select natively (buttons copy the selection, the
whole screen or the last 40 lines), Paste sends your clipboard to the terminal (bracketed-paste
aware; falls back to a paste box if the browser blocks clipboard reads). **Last out** copies just the last shell command's output (prefix+`y`; found via the `user@host:path$` prompt, scrollback included). **+Tab / ‹Tab / Tab› / ✕Tab** create, switch and close tmux windows (tabs); tapping a tab in tmux's bottom status bar also switches. OSC 52 from tmux/claude
`/copy` is written to the clipboard too. The bar also keeps the hidden input empty so soft
keyboards don't re-send the whole line per keystroke. And
swipe-to-scroll (turned into wheel events, which put tmux in copy mode; press `q` or scroll to the bottom to leave) and tmux is set up for touch scrolling (`scripts/tmux.conf`; `prefix`+`m` toggles
mouse mode if you'd rather select text). The bar is spliced into ttyd's page at
startup; if that fails the stock page is used and the log says so.

Leave `WEB_TOKEN` unset to disable it entirely — the dashboard then shows
a note instead of the link (and becomes unauthenticated itself, since it
has no login of its own), and `docker exec -it claude-dev sudo -u dev
bash` still works as always.

## Push notifications

Get a phone notification when a Claude session finishes or needs your
input, instead of polling the dashboard. Set `NOTIFY_URLS` in `.env` to one
or more [Apprise](https://github.com/caronc/apprise/wiki) URLs (ntfy,
Pushover, Telegram, Discord, Slack, email, ...). Simplest: install the ntfy
app and use `NOTIFY_URLS=ntfy://your-secret-topic`.

On every container start, `install-hooks.sh` merges a `Stop` and a
`Notification` hook into `~/.claude/settings.json` (existing settings are
preserved). The hook sends `<repo>: finished` (with the start of Claude's
last reply) or `<repo>: needs input`. `NOTIFY_EVENTS` (`stop,input`) picks
which events fire, and `NOTIFY_COOLDOWN` (30s) rate-limits per session.
Verify with:

```bash
docker exec -it claude-dev sudo -u dev notify --test
```

## Headless browser (full image)

The default `full` image includes Playwright MCP and Chromium, registered
at start (`scripts/install-mcp.sh`) as a user-scope MCP server named
`playwright`. Claude Code starts one MCP server process per session, so each
session drives its own headless browser (`--isolated`, in-memory profile).
Ask Claude to open a page, click through it, fill a form or screenshot it;
`/mcp` in a session shows it. `IMAGE_VARIANT=slim` leaves it out.

Things to know:
- Chromium runs with `--no-sandbox` (a default container can't grant the
  privileges its own sandbox needs), so treat pages it opens as untrusted.
- With the [network allowlist](#optional-network-allowlist) on, the browser
  goes through the proxy too: sites it visits must be allowlisted.
- Agent-board tasks can't use it unless you add `mcp__playwright` to
  `BOARD_ALLOWED_TOOLS`.
- The Dockerfile install step was written without being run; the Playwright
  MCP version is `latest` until pinned (`PLAYWRIGHT_MCP_VERSION`).

## Environment info

`scripts/environment-info.sh` prints a short, secret-free summary of what
the container can do right now: repos, toolchain versions, JDKs, whether
Docker, the network allowlist, push notifications and a headless browser
are on, and how to extend each. It is registered as a Claude Code
`SessionStart` hook, so every session starts knowing its own environment
(instead of discovering limits by failing), and it's shown in the
dashboard's **Environment** panel. It reports only yes/no and counts,
never tokens or URLs. Run it yourself with
`docker exec -it claude-dev /opt/scripts/environment-info.sh`.

## Agent board

The dashboard's **Agent board** lets you queue work per repo instead of
starting a session by hand. Add a task (repo + prompt); a worker
(`scripts/board-worker.py`, a supervisord program) wakes every
`BOARD_POLL` seconds and starts the oldest queued task of each idle repo
(one running task per repo, `BOARD_MAX_PARALLEL` overall). Each task is a
headless `claude -p` run in its own git worktree on a new branch
`board/<id>` under `workspace/.board-worktrees/<repo>/<id>/`, so your main
checkout is untouched. Tasks move To do → Running → Done / Failed; you can
view the log, cancel, retry or delete them, and pause the whole board. A
push notification is sent on completion if `NOTIFY_URLS` is set.

Nothing is pushed or merged automatically, and worktrees/branches are left
in place for you to review (`git worktree remove` when done). Tasks are
stored in `workspace/.devtools/board.json`. A task still running when the
container restarts is marked failed ("interrupted"); retry it from the board.

Headless runs can't answer permission prompts, so what they may do is fixed
by `BOARD_PERMISSION_MODE` and `BOARD_ALLOWED_TOOLS` (see `.env.example`).
The default includes `Bash`, i.e. arbitrary shell commands as `dev` inside
the container with your `GH_TOKEN` available -- narrow it if that's too
much. The repo must be one the dashboard lists.

## Optional: network allowlist

Limit which hosts Claude sessions can reach. Off by default; enable it by
adding the override file:

```bash
docker compose -f docker-compose.yml -f docker-compose.egress-filter.yml up -d --build
```

Two layers work together: a localhost proxy (`scripts/egress-proxy.py`)
that only forwards to hosts in `workspace/.devtools/egress-allowlist.txt`
(ports 80/443 only), and `iptables` rules (hence the `NET_ADMIN` capability
in the override) that let the `dev` user talk only to localhost, so tools
that ignore `HTTP(S)_PROXY` fail instead of bypassing the list. Hosts
resolving to loopback or link-local addresses are refused even if
allowlisted.

A starter list covering Claude, GitHub/GitLab/Bitbucket/Codeberg, the common
package registries (npm, PyPI, Maven/Gradle, crates.io, Go, RubyGems,
Packagist, NuGet, pub.dev, Hex), container registries and Debian apt is
written on first start — an existing `egress-allowlist.txt` is never
overwritten, so add new hosts to it yourself. The dashboard's **Network allowlist**
section shows recently blocked hosts with an **Allow** button, plus add and
remove; changes apply immediately. If the firewall rules can't be applied
the dashboard says "Not enforced" (proxy-only).

It limits blast radius; it isn't a sandbox. Root processes (the start-up
`apt` step) aren't filtered, and anything reachable through an allowlisted
host (for example a GitHub repo) is still reachable.

## First-start defaults

`bootstrap.sh` runs at every start. It sets the git identity from
`GIT_USER_NAME` / `GIT_USER_EMAIL` (re-applied each time, because
`~/.gitconfig` isn't persisted), and — only the first time — seeds
`~/.claude/CLAUDE.md` with a short note telling Claude about this
container. A sentinel file (`~/.claude/.bootstrapped`) stops it re-seeding,
so edits or deletions you make to that `CLAUDE.md` stick. An existing
`CLAUDE.md` is never overwritten; delete the sentinel to re-seed.

## What's preloaded

This describes the default `IMAGE_VARIANT=full`. Set `IMAGE_VARIANT=slim` in
`.env` and rebuild to skip `build-essential` and the preloaded JDKs for a
much smaller image; install them on demand when a task needs them
(`add-package build-essential sdk:java@<version>`, then `install-packages`
— see [Installing extra tools](#installing-extra-tools)). A JDK installed
straight with `sdk install` lives outside the persisted volumes, so it's
lost when the container is recreated (a plain restart keeps it); one
installed through `add-package` survives because the approved list is
re-applied on every start.

Every repo session starts with `git`, `python3`, `node`, `curl`, `wget`, and
`shellcheck` already on `PATH`, plus Java via
[SDKMAN](https://sdkman.io/) — JDK 17 and 21 (the two current LTS releases)
and whatever's currently the latest feature release, with 21 set as the
default `java`/`javac`. (Non-LTS Java releases like 18-20 or 22-24 get
pulled from every distributor within a few months of being superseded, so
those specific versions aren't obtainable to preload — LTS + latest is what
actually stays installable.)

Switch JDKs in a given session with SDKMAN directly:

```bash
sdk use java 17.0.20-tem      # this shell only
sdk default java 21.0.12+1.1-tem   # persist as the default
sdk list java                 # see what's installed, and what else you could add
```

## Installing extra tools

Sessions (and you) install tools with `add-package`; no approval is needed.

```bash
docker exec -it claude-dev add-package ffmpeg npm:typescript cargo:ripgrep
```

`add-package` installs the packages right away and records them in the
approved list below, so they come back after a container recreation. Every
session is told about this through a managed rules file
(`~/.claude/rules/devtools.md`), so a session that needs a tool runs
`add-package` itself. Anything installed is visible to every session at once,
since they all share one container.

Prefer to review each request? Set `PACKAGE_APPROVAL=manual` in `.env` and
restart. `add-package` then only appends to
`workspace/.devtools/packages.pending.txt`, and you run `install-packages`
(needs a terminal, so also from the browser terminal) to see each request with
a short description from its registry and install and approve, leave queued,
or discard it. To approve only some, answer no, trim the pending file, and run
it again.

Approved packages live in `workspace/.devtools/packages.txt` (bind-mounted, so
it survives container recreation) and are re-installed silently on every
container start. That boot step only ever applies the approved list (in
manual mode a pending request is never installed until you approve it, and
the boot step prints how many are waiting).

| Prefix | Ecosystem | Installs with |
| --- | --- | --- |
| *(none)* or `apt:` | system packages | `apt-get install` |
| `npm:` | Node.js | `npm install -g` |
| `pip:` | Python | `pip install --user` |
| `cargo:` | Rust | `cargo install` |
| `go:` | Go | `go install <module/path>@version` |
| `gem:` | Ruby | `gem install` |
| `composer:` | PHP | `composer global require` |
| `dotnet:` | .NET | `dotnet tool install --global` |
| `sdk:` | JVM tooling via SDKMAN | `sdk install` (maven, gradle, kotlin, scala, extra JDKs, …) |

Pin a version with `@` (`npm:typescript@5`, `sdk:java@21.0.12+1.1-tem`), or
`==` for pip. Everything except apt installs into `dev`'s home, so no root is
involved, and the `Dockerfile` puts each ecosystem's `bin` directory on `PATH`.
SDKMAN tools are symlinked into `~/.local/bin`, since supervisord-spawned
sessions never source SDKMAN's init script.

Language packages need their toolchain, which the image doesn't preload (only
Node, Python and Java are). Request it like anything else — `add-package
golang-go`, `ruby`, `composer`, `cargo` — in the same batch: apt entries
install first, and a missing toolchain is reported by name instead of failing
obscurely. Debian's `cargo` and `golang-go` are old; for a current Rust or Go,
install the upstream toolchain from a terminal. The .NET SDK isn't in Debian's
repos, so add Microsoft's apt repository first.

Persistence is the approved list being replayed, not a saved filesystem, so a
recreated container re-downloads everything (and recompiles `cargo`
packages, which is slow). Packages are only tracked by name: a pin is
honoured when installing, but changing it later doesn't reinstall something
that's already present.

Even in manual mode the review is a convention, not a security boundary: `dev`
keeps `sudo apt-get`, which can already run arbitrary commands as root, so a
session that ignores the rules file can still install on its own.

To trim approved packages you no longer need:

```bash
docker exec -it claude-dev slim-packages
```

This scans your repos for references to each approved package and suggests
(never auto-applies beyond editing the approved list) removing ones that
don't seem to be used by anything currently in `/workspace`.

## Optional: Docker control from inside the container

Off by default. The image includes the Docker CLI (no daemon), but the
socket itself is only mounted if you opt in:

```bash
docker compose -f docker-compose.yml -f docker-compose.docker-access.yml up -d
```

`entrypoint.sh` detects the mounted socket at boot, creates/matches a group
for its GID, and adds `dev` to it — so `docker ps`, `docker build`, etc.
work inside the container without hardcoding a GID that varies per host.

**This is root-equivalent access to your host** — anything with access to
the socket can start a privileged container and read/write the whole
filesystem. Only enable it if that tradeoff is acceptable for this box.
To turn it back off, go back to `docker compose up -d` without the override
file and recreate the container.

## Agent rules and skills

`./agent-config` (next to `docker-compose.yml`) is mounted at `/agent-config`
in the container and holds instructions you want **every session in every
repo** to have. It mirrors `~/.claude`; every part is optional:

```
agent-config/
  skills/<name>/SKILL.md     one folder per skill
  rules/<name>.md            always-on instructions
  agents/<name>.md           subagent definitions
  commands/<name>.md         slash commands
```

At every start each entry is symlinked into `~/.claude/<kind>/`. Editing a
file there takes effect on its own; adding or removing an entry is picked up
by the next start or by `sync-agent-config`. Existing entries it didn't
create (the managed `rules/devtools.md`, a skill you installed by hand) are
left alone with a warning. Because it all lives in the folder rather than
the `claude-config` volume, it survives `docker compose down -v` and you can
edit it from the host too.

**As a git repo** — the folder can be a checkout you keep versioned, and
the container keeps it current:

- clone it yourself into `./agent-config`, **or** set `AGENT_CONFIG_REPO`
  (`owner/repo` or a URL, optionally `AGENT_CONFIG_BRANCH`) in `.env` and it's
  cloned into the folder at start while the folder is still empty — private
  repos use `GH_TOKEN`;
- every start then fast-forwards it (skipped with `AUTO_UPDATE=0`), and the
  dashboard's **Sync agent config** button or `sync-agent-config` does it on
  demand. A pull is fast-forward only and skipped while there are
  uncommitted changes, so local work is never overwritten;
- to change a rule or skill, edit it in `/agent-config` — sessions can do
  this themselves — then commit and push from there (`gh`/`git` are
  authenticated if `GH_TOKEN` is set). Nothing is committed or pushed
  automatically.

Running sessions load rules and skills when they start, so restart a repo's
server on the dashboard to refresh one that's already up. Adding the mount
to an existing install needs `docker compose up -d` once to recreate the
container; the rest arrives via [self-update](#updating).

## Updating

The container keeps itself on the latest `main` of this project:

- **On build** — the image clones `main` from GitHub instead of copying your
  working folder (`APP_BRANCH` / `APP_REPO` build args pick another branch
  or a public fork). A rebuild only re-clones when `main` has moved. This
  means **uncommitted local edits aren't in the image** — push them to a
  branch and build with `--build-arg APP_BRANCH=<branch>`.
- **On start** — `entrypoint.sh` fast-forwards that checkout (`/opt/app`)
  before doing anything else, so a plain `docker compose restart` picks up
  new commits without a rebuild. It never blocks startup: offline, the
  image's own copy is used. Set `AUTO_UPDATE=0` in `.env` to turn this off.
- **On demand, from inside** — the dashboard's *Software* section has
  **Check for updates** and **Update & restart**, and the same thing is
  available from any terminal:

  ```bash
  update-self             # fetch and apply, no restart
  update-self --check     # just report (exit code 10 = update available)
  update-self --restart   # fetch, apply, then restart the container
  ```

  A restart stops supervisord, so the container exits and Docker's
  `restart: unless-stopped` brings it back up on the new code. Every Remote
  Control server and terminal session in it restarts too. Don't remove the
  restart policy, or the container will stay down.

An update replaces `entrypoint.sh`, `scripts/`, `webui/` and
`supervisord.conf`; local edits to `/opt/app` are discarded. It can't change
the image itself — if the `Dockerfile` or `webui/requirements.txt` differ from
what the image was built with, `update-self` and the dashboard say so, and you
rebuild on the host with `docker compose up -d --build`.

The dashboard's update button is as protected as the rest of it: with
`WEB_TOKEN` unset, anyone who can reach the dashboard can trigger it (it
only ever pulls this project's own branch, never anything they supply).

## Notes / things to decide

- **Sandboxing**: Claude Code's own sandbox is off by default, leaving
  Docker as the isolation boundary. To layer it on top, set
  `sandbox.enabled` to `true` in a Claude Code
  [settings file](https://code.claude.com/docs/en/sandboxing) (untested
  inside this container).
- **Claude Code version**: pinned by `CLAUDE_CODE_VERSION` in the
  `Dockerfile`, with updates disabled. To upgrade, bump it and run
  `docker compose up -d --build` (the [self-update](#updating) can't do
  this — it never touches the image).
- **Reachability**: Remote Control is outbound-HTTPS-only, so no inbound
  port-forwarding is needed for the sessions themselves — only the
  dashboard (port 8811) needs exposing, and only to devices you trust.
