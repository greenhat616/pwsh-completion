# pwsh-completion-host

[![CI](https://github.com/greenhat616/pwsh-completion-host/actions/workflows/ci.yml/badge.svg)](https://github.com/greenhat616/pwsh-completion-host/actions/workflows/ci.yml)

A Windows x64 helper that keeps a private Zsh completion session alive for PowerShell. It accepts one JSON request per line over stdin and returns values and descriptions on stdout. Reusing a session avoids starting Zsh and loading its completion system for every Tab press.

The repository contains the Go host and its embedded ZLE scripts. The PowerShell kit supplies the client, the MSYS2 runtime and trusted completion files. The build and unit tests run independently of the kit.

## Build on Windows

Install [mise](https://mise.jdx.dev/getting-started.html) and PowerShell 7.2+ with `pwsh.exe` on PATH. CI uses mise 2026.12.16. In a trusted checkout, inspect [mise.toml](mise.toml) and [mise.lock](mise.lock), then run these commands once.

~~~powershell
mise trust
mise install --locked
mise exec -- just ci
~~~

The toolchain manifest pins Go and [Just](https://just.systems/). The lockfile records the Windows x64 downloads and checksums. The CI recipe checks formatting, runs static analysis and unit tests, builds `bin\pwsh-completion-host.exe` and verifies rejection of an invalid runtime path. No profile changes or global Go installation are needed.

Always use `mise exec -- just <recipe>` in an unactivated shell. After shell activation, the short commands below use the same [justfile](justfile). Run `just` for the task list.

| Command | Purpose |
|---|---|
| `just fmt` / `just fmt-check` | Apply Go formatting or verify it without changes |
| `just vet` / `just test` | Run static checks or unit tests |
| `just check` | Check formatting, vet and tests |
| `just build` | Compile only |
| `just all` | Check and build |
| `just ci` | Run the same verification as GitHub Actions |
| `just smoke` | Build and run two completion requests in one local Zsh session |
| `just install` | Check, build, copy the host to the selected kit and verify its SHA256 |
| `just bench` | Compare Direct and Mcp in separate PowerShell processes using the installed kit |

## Integration checks

For these tasks, set `COMPLETION_KIT` to the full path of the existing kit entry script. Set the variable only in the shell you use for the project. The following example assumes the kit is under a sibling `outputs` directory. Adjust the path to your checkout.

~~~powershell
$env:COMPLETION_KIT = (Resolve-Path ..\outputs\Try-PowerShell.ps1).Path
mise exec -- just smoke
mise exec -- just install
mise exec -- just bench
~~~

- Smoke uses the local build and the private Zsh runtime from the kit, including the base64 completion. It does not deploy anything.
- Before installing, run `Reset-CompletionKit` in any shell using the old executable. Deployment updates only `lib\host\pwsh-completion-host.exe` in the selected kit.
- Bench requires PowerShell 7.6, base64 and clang with their Zsh routes enabled. It verifies that the installed and built binaries match, then checks the candidates across modes. See `bin/Direct-run.csv` and `bin/Mcp-run.csv` for the results. Each run overwrites these local files.

The compatibility entry point `.\Build.ps1` delegates to `mise exec -- just all`. Existing calls using `-Task` or `-DeployToKit` also delegate to Just. Run the initial mise setup before using this script.

## Documentation

- [Architecture and lifecycle](docs/architecture.md)
- [Wire protocol and runtime contract](docs/protocol.md)
- [Toolchain updates and contribution guide](CONTRIBUTING.md)

The host uses a private Zsh configuration. Completion plugins and the commands they call execute as the current user. Load only trusted files. The host does not open network ports.
