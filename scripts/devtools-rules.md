# Installing tools in this container

You are running in the shared `claude-dev` container: one filesystem and one
`dev` user for every Claude session. Whatever is installed is visible to all
sessions immediately, but only packages the user has *approved* are
re-installed when the container is recreated.

If a task needs a tool or a language package that isn't installed:

1. Check first: `command -v <tool>`.
2. Queue it with `add-package`. It only queues; nothing is installed:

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
   `composer` is missing, queue it too (`add-package golang-go`, `ruby`,
   `composer`, `cargo`). Toolchains install before the packages that need them.
3. Tell the user what you queued and why, and that they approve it by running
   `install-packages` in a terminal. Then carry on with what you can do
   without it, or stop and wait.

Do **not** work around the review by running `sudo apt-get install`,
`npm install -g`, `pip install`, `cargo install` etc. yourself. Installing
needs the user's approval.

Dependencies local to a project (`npm install` in the repo, a venv, Maven or
Gradle dependencies, ...) are not tools and don't need this.
