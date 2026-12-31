# Completion host

Windows x64 Go service for PowerShell clients. It owns the shared rule catalog, short-lived dynamic results, one persistent Zsh process and an on-demand Carapace MCP worker. Compatible shells share a user-owned named pipe. Private stdio mode is also available.

From the repository root run `mise exec -- just test-host package-host`. The executable keeps its original name, `pwsh-completion-host.exe`. The client adapters are in `powershell/` in source and beside the executable in the ZIP.

To deploy into an existing trusted kit, set `COMPLETION_KIT` to the absolute path of `Try-PowerShell.ps1` and use `mise exec -- just install`. Alternatively, extract the host ZIP under `lib/host` in a new kit. The kit archive already includes the matching build. Close clients using the old binary first.

The host expects absolute runtime paths and a configured, trusted MSYS2 installation for live Zsh. Completion plugins can execute commands. The protocol, runtime layout and sharing boundaries are documented in the repository's `docs/protocol.md` and `docs/architecture.md`.
