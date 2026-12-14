# Installing tools in this container

You are running in the shared `claude-dev` container: one filesystem and one
`dev` user for every Claude session. Whatever is installed is visible to all
sessions immediately. Packages added with `add-package` are recorded and
re-installed when the container is recreated.

If a task needs a tool or a language package that isn't installed:

1. Check first: `command -v <tool>`.
2. Install it with `add-package`. It installs right away, no approval needed:

   ```bash
   add-package ffmpeg                  # apt (default)
   add-package npm:typescript          # Node.js
   add-package pip:httpie              # Python  (pin with ==)
   add-package cargo:ripgrep           # Rust
   add-package go:golang.org/x/tools/cmd/goimports   # Go
   add-package gem:rubocop             # Ruby
   add-package composer:phpunit/phpunit   # PHP
   add-package dotnet:dotnet-ef        # .NET
   add-package sdk:maven               # JVM tooling via SDKMAN (gradle, kotlin, extra JDKs, ...)
   ```

   Pin a version with `@` (pip uses `==`), e.g. `npm:typescript@5`.
   A language package needs its toolchain: if `cargo`, `go`, `gem` or
   `composer` is missing, add it too (`add-package golang-go`, `ruby`,
   `composer`, `cargo`). Toolchains install before the packages that need them.
3. Check the output: a failed install is reported and stays queued. Mention
   what you installed to the user, then carry on.

Use `add-package` rather than running `sudo apt-get install`, `npm install -g`,
`pip install`, `cargo install` etc. yourself: it is what keeps the tool across
container rebuilds. (If it says "Queued ... they need the user's approval", the
user has turned auto-install off: tell them to run `install-packages`.)

Dependencies local to a project (`npm install` in the repo, a venv, Maven or
Gradle dependencies, ...) are not tools and don't need this.

# Adding repositories

If a task needs a repo that isn't in `/workspace` yet (another repo of the
same project, a dependency you must read or change), add it yourself:

```bash
add-repo owner/repo            # also accepts github.com/owner/repo URLs
```

It clones into `/workspace/<repo>` and starts that repo's Remote Control
server. No approval is needed. Repos from the user's own account, or from an
owner they have pasted a link for in the dashboard, are pre-trusted; for any
other owner `add-repo` says to run `approve-repo <name>`: tell the user.
Don't `git clone` into `/workspace` by hand: the dashboard and the server
wouldn't know about it.
