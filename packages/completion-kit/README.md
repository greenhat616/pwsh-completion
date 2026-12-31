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

`Try-FastLookup.ps1` is an independent opt-in alias experiment. It pins selected executable paths for this session. Use `-Undo` before switching toolchains.
