# pwsh-completion

[![CI](https://github.com/greenhat616/pwsh-completion/actions/workflows/ci.yml/badge.svg)](https://github.com/greenhat616/pwsh-completion/actions/workflows/ci.yml)

Four Windows projects share a Go module, toolchain and CI workflow. Each can be tested and packaged separately. Choose the component for the task. No profile edits are required.

| Project | What it provides | Test and package |
| --- | --- | --- |
| [Completion host](packages/completion-host/) | Go service sharing a Zsh session, an on-demand Carapace MCP worker and rule caches across compatible shells | `just test-host package-host` |
| [PowerShell kit](packages/completion-kit/) | CLI discovery, native fallback routing, PSReadLine bindings, project completions and help parsing | `just test-kit package-kit` |
| [ZshLite](packages/zsh-lite/) | Offline Go compiler and PowerShell interpreter for a subset of Zsh rules, with dynamic providers | `just test-lite package-lite` |
| [Command discovery](packages/command-discovery/) | Shared module exports, confirmed misses and optional General Feedback acceleration | `just test-discovery package-discovery` |

To try the kit without third-party installations, open a fresh PowerShell 7.6 window in the repository and run `.\packages\completion-kit\Try-PowerShell.ps1 -ManualOnly`. Close that window to restore your previous environment. For a standalone compiler demo use `just test-lite`.

The old repository name was `pwsh-completion-host`. Existing clones can update with `git remote set-url origin https://github.com/greenhat616/pwsh-completion.git`. The Go command moved to `./packages/completion-host/cmd/pwsh-completion-host`. Its binary name, protocol and kit installation path are unchanged.

## Build on Windows

Install [mise](https://mise.jdx.dev/getting-started.html) and PowerShell 7.6+ with `pwsh.exe` on PATH. CI uses mise 2026.12.16. In a trusted checkout, inspect [mise.toml](mise.toml) and [mise.lock](mise.lock), then run these commands once.

~~~powershell
mise trust
mise install --locked
mise exec -- just ci
~~~

The toolchain manifest pins Go and [Just](https://just.systems/). The lockfile records the Windows x64 downloads and checksums. The CI recipe checks formatting, runs static analysis and unit tests, builds `bin\pwsh-completion-host.exe` and verifies rejection of an invalid runtime path. Go downloads go-winio and x/sys on the first build. CI also verifies named pipe ownership, client disconnects, command lookup, packaged adapters and dynamic completion. It unpacks and exercises the four ZIPs in `artifacts/`. GitHub Actions retains these as a Windows x64 workflow artifact. Third-party runtimes, imported rules, local command indexes and experiment traces are excluded. No profile changes or global Go installation are needed.

Always use `mise exec -- just <recipe>` in an unactivated shell. After shell activation, the short commands below use the same [justfile](justfile). Run `just` for the task list.

| Command | Purpose |
|---|---|
| `just fmt` / `just fmt-check` | Apply Go formatting or verify it without changes |
| `just vet` / `just test` | Run static checks or unit tests |
| `just check` | Check formatting, vet and tests |
| `just build` | Compile only |
| `just all` | Check and build |
| `just package` | Assemble the four runtime ZIPs under `artifacts/` |
| `just ci` | Run the same verification as GitHub Actions |
| `just smoke` | Build and run two completion requests in one local Zsh session |
| `just install` | Check, build, copy the host to the selected kit and verify its SHA256 |
| `just shared` | Check independent clients, concurrent queries, MCP reuse and shutdown |
| `just bench` | Compare live Direct and Shared responses in separate PowerShell processes |
| `just compare` | Measure independent native ZLE, live bridge, indexed and alias-assisted completion |

## Integration checks

The remaining checks exercise live host integration. See the [kit setup](packages/completion-kit/README.md) for trusted runtime dependencies. These checks are separate from the portable CI suite.

For these tasks, set `COMPLETION_KIT` to the full path of the existing kit entry script. Set the variable only in the shell you use for the project. The following example assumes the kit is under a sibling `outputs` directory. Adjust the path to your checkout.

~~~powershell
$env:COMPLETION_KIT = (Resolve-Path ..\outputs\Try-PowerShell.ps1).Path
mise exec -- just smoke
mise exec -- just install
mise exec -- just shared
mise exec -- just bench
~~~

- Smoke uses the local build and the private Zsh runtime from the kit, including the base64 completion. It does not deploy anything.
- Before installing, run `Reset-CompletionKit` in any shell using the old executable. After the last connection closes, allow a second for idle shutdown. Deployment updates the binary and two PowerShell adapters under `lib\host`. Use a kit that supports Shared mode.
- Bench requires PowerShell 7.6, base64 and clang with their Zsh routes enabled. It verifies that the installed and built binaries match, then checks the candidates across modes. See `bin/Direct-run.csv` and `bin/Shared-run.csv` for the results. Each run overwrites these local files.

The compatibility entry point `.\Build.ps1` delegates to `mise exec -- just all`. Existing calls using `-Task` or `-DeployToKit` also delegate to Just. Run the initial mise setup before using this script.

- Shared requires a kit with PowerShell 7.6, Zsh completion for base64 and Carapace completion for Go help. It launches two fresh PowerShell processes with distinct terminal IDs and an isolated test key.

## Using the kit

~~~powershell
& $env:COMPLETION_KIT -CarapaceMode Shared
Start-CompletionKit -Wait
Get-CompletionKitStatus
~~~

Compare `ZshHostPID` across windows. After a dynamic Carapace request in each window, compare `WorkerPID` in the same directory. `Reset-CompletionKit` releases this window's pipe and clears local caches. To warm trusted tools explicitly, use `Start-CompletionKit -Wait -Warmup 'base64 --v'`. This can run real programs. Initial version checks and external calls may exceed 100 ms. Benchmark results separate startup from TabExpansion2 and include the first real request.

For a trusted Cobra program with stable command and option names, run `./scripts/Index-Cobra.ps1 -CommandName caddy`, then reset the kit. The script runs the selected executable's completion endpoint and writes a local JSON index of root commands and long flags. Only index programs with static, non-sensitive root candidates. The adapter checks file length and modification time. Dynamic arguments and missing entries still use live completion.

## Shared rules and reproducible measurements

Use a kit with the shared index adapter and `-LiveCompletion` switch. The host reads the existing Carapace `static.json` and indexed Cobra groups directly. The following commands generate snapshots only for the specified tools. They execute trusted Zsh completion functions and can run the tools themselves.

~~~powershell
.\scripts\Index-Zsh.ps1 -CommandName base64,clang
mise exec -- just compare
~~~

Only stable root long options are eligible for Zsh snapshots. Refresh them after updating the completion functions. To reuse a trusted PSCompletions v6 language file, run `.\scripts\Import-PscData.ps1 -CommandName tool -LanguageFile .\en-US.json` with the actual application name and JSON path. This imports data only. Remove the corresponding `psc-tool.json` from the kit's `lib\carapace` directory to undo it. Run `Reset-CompletionKit` after changing available providers. Existing explicit registrations and project readers retain priority.

Inspect `LastSource`, `IndexGeneration`, `SharedIndexHits`, `LastCacheHit` and `SharedCacheHits` with `Get-CompletionKitStatus`. Shared caches belong to the host. A client reset does not evict entries used by other windows. A new shell with `& $env:COMPLETION_KIT -LiveCompletion` skips Zsh, Cobra and PSC snapshots and the shared dynamic result cache. Built-in static and project readers remain active.

The comparison requires the installed kit, `Try-FastLookup.ps1` and both Zsh snapshots. The extra alias experiment pins the two executable paths only in a disposable process. Each mode writes `bin/<mode>.csv`. Round zero includes first use. Ten subsequent rounds cover eight inputs with comparable match counts and insertion stems. The PowerShell checks also verify exact ordered candidate strings. Native timing surrounds a ZLE widget using ordinary `_main_complete` in a separate interactive Zsh without a capture hook. PowerShell timing surrounds `TabExpansion2`. Neither includes terminal rendering. For ordinary PATH conditions, invoke `.\scripts\Compare-Zsh.ps1` from a fresh PowerShell 7.6 window outside mise after building and installing.

## Documentation

- [Architecture and lifecycle](docs/architecture.md)
- [Wire protocol and runtime contract](docs/protocol.md)
- [Toolchain updates and contribution guide](CONTRIBUTING.md)

The host uses a private Zsh configuration. Completion plugins and the commands they call execute as the current user. Load only trusted files. The host does not open network ports.
