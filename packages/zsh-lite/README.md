# ZshLite

ZshLite compiles a subset of Zsh completion declarations into JSON. The PowerShell 7.6 module interprets the data, including options, argument positions, file filters and supported dynamic providers. This path needs no running Zsh, Go service or live shell plugin. Computed shell logic can be skipped. Inspect `coverage.csv` for each input's status, mode and omissions.

Use `./Try-Lite.ps1 -CommandName trialtool,npm -Lazy` to defer conversion of each rule into PowerShell objects until the first completion for that command. The JSON index still opens at registration to check membership. Snapshot verification also runs before registering a completer.

## Build and try

From the repository root run `mise exec -- just test-lite package-lite`. Extract `artifacts/zsh-lite.zip`. In the extracted directory, set `$source` to a completion directory containing `#compdef` definitions. The repository's `packages/zsh-lite/testdata` directory is a self-contained example.

~~~powershell
.\zsh-lite.exe -src $source -out .\dist
.\Try-Lite.ps1 -List
.\Try-Lite.ps1 -CommandName trialtool,npm
(TabExpansion2 'trialtool --ver' 15).CompletionMatches
~~~

Select names in your own list for real definitions. Supply `-variant base64=gnu,python=python3` to select known branches when appropriate. Use `-Rules path\to\rules.json` to load a separate catalog. The compiler only reads definitions. The PowerShell runtime reads local context for dynamic candidates, such as npm scripts. Register only trusted custom providers. Registrations last for the current process.

## Distribute a local catalog

`.\Pack-Lite.ps1 -CommandName trialtool -Notices .\NOTICES.txt` creates a smaller runtime ZIP with selected rules. Omit `-CommandName` for the full catalog. Optionally include specific adjacent `zsh-<name>.json` files with `-Snapshot name`. Snapshots are tied to a local executable's size and timestamp. The standard CI ZIP contains the compiler and runtime only. Review redistribution rights and supply the applicable notices for your own data.

### Prepared rules

A trusted worker can parse the bounded JSON file ahead of time. Supply its JsonDocument as RulesDocument with RulesFile (absolute path), RulesStamp (UTC last-write ticks) and RulesSize (bytes) via `Try-Lite.ps1 -Prepared $data`. The caller takes ownership only if file metadata matches and removes RulesDocument from the table. Dispose unclaimed documents.
