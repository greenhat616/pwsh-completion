# PowerShell completion kit

Run in a fresh PowerShell 7.6 window on Windows. The entry script changes PSReadLine bindings and the native fallback completer for the current session. Close the window to undo. The source and the ZIP include no PowerShell profile changes or downloaded tools.

## Try the built-in help parser

~~~powershell
.\Try-PowerShell.ps1 -ManualOnly -HelpText @{ trialcli = '  --format   Set output format' }
(TabExpansion2 'trialcli --f' 12).CompletionMatches
~~~

This mode needs PSReadLine only. Pass known help text, or pipe it into `Add-CompletionHelp trialcli`. Arguments are completed using the parsed option and value hints. An explicit native registration takes priority over the fallback.

## Use the full kit

From the repository root run `mise exec -- just package-kit`. Extract `artifacts/completion-kit.zip` into a new directory. It contains the matching host under `lib/host`. Supply trusted dependencies locally, keeping their licenses.

| Location under lib | Purpose |
| --- | --- |
| `cd-extras/cd-extras.psd1` | Directory abbreviation and navigation, tested with 3.0.0 |
| `carapace/carapace.exe` | CLI catalog, export and MCP, tested with 1.8.6 |
| `zsh/` | Optional private MSYS2 Zsh 5.9.2 tree for live plugins, including its runtime DLLs, modules and bridge configuration |
| `PSFzf/` and `CompletionPredictor/` | Optional PowerShell modules. Use `-NoFzf -NoPredictor` to skip them |
| `zoxide/` and `mise/bin/` | Optional tools activated by `-EnableZoxide` and `-EnableMise` |

With the dependencies in place, run `.\Update-CompletionIndex.ps1` from the extracted directory. This invokes Carapace and may invoke installed CLIs. It generates `commands.txt`, `static.json` and bridge mappings under `lib/carapace`. Refresh the catalog when tools change. The full routing mode requires the command list.

Use `.\Try-PowerShell.ps1 -NoPrompt -NoFzf -NoPredictor` to start. Inspect `Get-CompletionKitStatus` and use `Reset-CompletionKit` to close the client. The host handles shared requests. `-CarapaceMode Direct` selects per-request execution. `-LiveCompletion` bypasses selected snapshots and dynamic result caching. `-PreferBundled` permits loading completion scripts from supported application packages. Use only with trusted installations. The private Zsh layout is checked in `lib/CompletionDiscovery.ps1` before launch. Keep `usr/bin/cygwin-console-helper.exe` alongside `usr/bin/msys-2.0.dll` from the same MSYS2 runtime package. The helper lets MSYS2 create a hidden console for Zsh's pseudo-terminal. Without it, Windows Terminal can open a visible window even when the parent process requests no console. Check `(Get-CompletionKitStatus).ZshMissing` if the live bridge is unavailable.

## Staged startup

For the shortest path to the first prompt, run `./Start-Quick.ps1` from the extracted kit in a fresh window with the same dependencies. This is an optional entry point. The Windows package includes `lib/StartupIndex.dll`, built against the current PowerShell with `mise exec -- just build-kit`. After updating the source, build a new package and use a new PowerShell process.

The startup reader uses the existing command list, static groups and version-checked bridge snapshots. It can read simple project files through the same project helpers and expand relative directory prefixes. An optional `-Selection` path accepts a small, trusted ZshLite selection JSON for simple values. Use `-OnReady` with a trusted script block to install your full ZshLite selection or start discovery in the caller's session. The startup reader never runs a plugin or writes a profile. Explicit PowerShell registrations take priority.

### Background initialization

A worker opens the shared host, primes its pipe and probes optional programs in a separate runspace. Each shell keeps its own UI state and connection. On idle the caller checks for queued keys, then polls for completion or runs one activation step. Navigation, editor bindings and prompt, the optional profile callback and the full completer each get their own event. Original bindings remain active until the editor step. Foreground steps can still briefly delay input.

A startup miss falls through to PowerShell. Retry a live-only query when ready. Tab never waits for the worker. Use `Start-CompletionKit -Wait` for an explicit blocking wait. Inspect `StartupStage`, `StartupPending`, `StartupTimings` and `StartupError` on `Get-CompletionKitStatus`. Worker timings end in Ms and overlap normal input. Other timings measure foreground steps in milliseconds. `Reset-CompletionKit` cancels pending preparation and releases unclaimed resources. Close the window to undo session changes.

For trusted integrations, supply an absolute script path in `-PrepareScript` and data in `-PrepareOptions`. The worker calls the script with `-Prepared` and `-Options`. Return data by filling the prepared table. The short `-OnReady` callback receives that table in the caller after the worker exits. Avoid runspace-bound script blocks, process environment changes and console I/O in the worker. Use `-WarmNavigation` only with a trusted cd-extras build that supports a separate import and local path probe.

## Faster interactive startup

Run `./Try-PowerShell.ps1 -Lazy -CarapaceMode Shared` with the dependencies above. This starts the host connection in the background and skips the initial Zsh probe and home directory expansion. Until the connection is ready, static completions can use the local index. A first live query can still wait. Use `Start-CompletionKit -Wait` to prime the bridge before measuring it.

PSFzf loads on the first shortcut that needs it (Ctrl+T, Alt+R, Alt+A, F4 with candidates, or `zi` with history). Use `$null = Initialize-CompletionFzf` to import it explicitly when fzf is available. Alt+C calls fzf directly. PSReadLine, directory navigation and prediction stay available from startup. If no global module autoload preference is set, lazy mode suspends automatic module searches during the explicit cd-extras import and optional command probes. It restores the preference on exit, including failed imports. Omit `-Lazy` for eager loading.

`Try-FastLookup.ps1` is an independent opt-in alias experiment. It pins selected executable paths for this session. Use `-Undo` before switching toolchains.
