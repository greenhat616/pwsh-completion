# Architecture and lifecycle

PowerShell owns command selection and local indexes. The Windows x64 host supports private stdio and a shared named pipe. It reads no editor history and stores no cross-client result cache.

~~~text
PowerShell 7.6 clients
  |-- local path, option and project completions
  |-- private stdin/stdout or current-user named pipe
        cmd/pwsh-completion-host
          |-- internal/shared      listener, handshake, connection lifetime
          |-- internal/host        JSON request validation and dispatch
          |-- internal/carapace    one on-demand stdio MCP worker
          |-- internal/zsh         Windows job, zpty driver, ZLE and compadd hook
~~~

## Sharing boundaries

The PowerShell adapter hashes the user SID, elevation, executable paths and versions, Zsh directory and sorted environment. It omits terminal IDs, PWD, OLDPWD, SHLVL and the shell's last argument. A selected external plugin adds the command, plugin path and file timestamp. Only the digest appears in the pipe name. The digest selects an instance. Windows controls access through a user-owned pipe, a user-specific DACL, a high integrity label when elevated and remote-client rejection. The .NET client checks pipe ownership.

The first listener owns the process tree. A competing start cannot claim the same pipe. Each attached client holds a connection. Closing a window releases that connection. After about 600 ms without clients the host shuts down. A server that never receives a connection has a five-second grace period after initialization. A Windows job with kill-on-close semantics covers children, including on abnormal host exit.

## Requests

The server initializes a private Zsh and exercises an internal completer. A mutex serializes the ZLE session. Directory changes travel as hex-encoded data to a dedicated ZLE widget. The driver sends the directory and completion in one write. A failed directory change skips that completion. The driver clears the previous line and sends Tab without accepting the line. The collector deduplicates, sorts and filters candidates. A timeout or broken stream requires reconnecting. A stuck Zsh backend has a 12-second server watchdog.

Carapace runs on demand under a separate lock. Its MCP complete_command schema has no working directory parameter. The host replaces this one worker when a request changes directory. This bounds memory use, with an extra startup cost for clients alternating between projects. The Zsh session remains available. The PowerShell adapter can fall back to direct export. Stdio mode continues to support a single private Zsh and the kit's separate MCP client.

## Scope and trust

A completion function can run other programs and access project data. Load only trusted plugins and use trusted directories. Plugins may retain global state within a shared session. Use private mode to isolate such plugins. Plugins requiring personal startup files, framework initialization or quoted arguments may produce incomplete results. Local project readers accept only simple layouts. More complex projects use the existing CLI paths.

See the [wire protocol](protocol.md), [Zsh completion functions](https://zsh.sourceforge.io/Doc/Release/Completion-System.html) and [Windows jobs](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects).
