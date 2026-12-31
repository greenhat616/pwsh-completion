# Architecture and lifecycle

## Project boundaries

- `packages/completion-kit` binds PSReadLine, extracts input and chooses local, native or host-backed completion. The kit ZIP receives the host and its adapters from `packages/completion-host` at build time.
- `packages/zsh-lite` has a separate compiler and a PowerShell runtime. Its JSON catalog is data. Explicit registrations take precedence over the kit's native fallback.
- `packages/command-discovery` attaches opt-in lookup hooks. It shares export indexes and misses through local files. It does not send errors to the host.

These projects share a build and test workflow. Each has its own runtime state and invalidation rules.

## Completion host

PowerShell selects the command and extracts arguments from the AST. The Windows x64 host supports private stdio and a shared named pipe. The shared server owns the compiled indexes and a short-lived result cache for compatible clients. It reads no editor history.

~~~text
PowerShell 7.6 clients
  |-- local path, option and project completions
  |-- private stdin/stdout or current-user named pipe
        packages/completion-host/cmd/pwsh-completion-host
          |-- internal/shared      listener, handshake, connection lifetime
          |-- internal/host        JSON request validation and dispatch
          |-- internal/engine      rule catalog, prefix lookup and live result reuse
          |-- internal/carapace    one on-demand stdio MCP worker
          |-- internal/zsh         Windows job, zpty driver, ZLE and compadd hook
~~~

## Sharing boundaries

The PowerShell adapter hashes the user SID, elevation, executable paths and versions, Zsh directory and sorted environment. It omits terminal IDs, PWD, OLDPWD, SHLVL and the shell's last argument. A selected external plugin adds the command, plugin path and file timestamp. Only the digest appears in the pipe name. The digest selects an instance. Windows controls access through a user-owned pipe, a user-specific DACL, a high integrity label when elevated and remote-client rejection. The .NET client checks pipe ownership.

The first listener owns the process tree. A competing start cannot claim the same pipe. Each attached client holds a connection. Closing a window releases that connection. After about 600 ms without clients the host shuts down. A server that never receives a connection has a five-second grace period after initialization. A Windows job with kill-on-close semantics covers children, including on abnormal host exit.

## Indexes and reuse

The catalog looks for files next to carapace.exe. It loads each file on demand and rechecks its size and modification time on lookup. A successful reload gets a new generation number. Missing, invalid, stale and oversized files (over 8 MiB each) produce misses. The kit can use its local static reader while a shared connection starts. Dynamic providers remain available for unmatched tokens where a live route exists.

- `static.json` contains Carapace command, flag and value groups. `cobra-<name>.json` and `zsh-<name>.json` include executable metadata. Zsh snapshots cover stable root long flags only. Changes to the underlying rules require regeneration.
- `psc-<name>.json` contains explicitly imported PSCompletions v6 data. The compiler accepts literal names, alias suggestions, simple tips, nested `next`, `option` and root `global_option`. Nested paths use canonical command names. Hooks, templates, full argument grammar and usage ranking are outside its scope.
- Lookup selects a group by preceding arguments, handles `--key=value`, binary-searches case-sensitive prefixes and restores the original provider order.

Identical live requests share one in-flight computation when the result is cacheable. The key covers the entire request except its ID, including provider, bridge, directory and exact arguments. A longer prefix requires a new computation. A successful nonempty result is reusable for 1.5 seconds, up to 128 entries with at most 500 candidates and 256 KiB of candidate text or payload per entry. Errors, empty results and MCP messages are excluded. Expired entries are ignored and reclaimed on subsequent insertions. Dynamic results are kept in memory only and may briefly lag changes on disk. Project readers run in the caller and keep checking the current project.

## Requests

The server initializes a private Zsh and exercises an internal completer. A mutex serializes the ZLE session. Directory changes travel as hex-encoded data to a dedicated ZLE widget. The driver sends the directory and completion in one write. A failed directory change skips that completion. The driver clears the previous line and sends Tab without accepting the line. The collector deduplicates, sorts and filters candidates. A timeout or broken stream requires reconnecting. A stuck Zsh backend has a 12-second server watchdog.

Carapace runs on demand under a separate lock. Its MCP complete_command schema has no working directory parameter. The host replaces this one worker when a request changes directory. This bounds memory use, with an extra startup cost for clients alternating between projects. The Zsh session remains available. The PowerShell adapter can fall back to direct export. Stdio mode continues to support a single private Zsh and the kit's separate MCP client.

## Scope and trust

A completion function can run other programs and access project data. Load only trusted plugins and use trusted directories. Plugins may retain global state within a shared session. Use private mode to isolate such plugins. Plugins requiring personal startup files, framework initialization or quoted arguments may produce incomplete results. Local project readers accept only simple layouts. More complex projects use the existing CLI paths.

See the [wire protocol](protocol.md), [Zsh completion functions](https://zsh.sourceforge.io/Doc/Release/Completion-System.html) and [Windows jobs](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects).
