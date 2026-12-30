# pwsh-completion-host

[![CI](https://github.com/greenhat616/pwsh-completion-host/actions/workflows/ci.yml/badge.svg)](https://github.com/greenhat616/pwsh-completion-host/actions/workflows/ci.yml)

A Windows x64 helper that keeps a private Zsh completion session alive for PowerShell. It accepts one JSON request per line over stdin and returns values and descriptions on stdout. Reusing the interactive Zsh process avoids starting Zsh and loading its completion system for every Tab press.

This repository contains the Go host and its embedded ZLE scripts. The PowerShell completion kit supplies the client, the MSYS2 runtime, and the trusted completion files. Building and running unit tests requires neither an installed completion kit nor Zsh.

## Build on Windows

Use Go 1.24 or later for Windows amd64 and PowerShell 7.2 or later. Go dependencies are limited to the standard library. From a checkout, run the following command.

~~~powershell
.\Build.ps1
~~~

The script checks formatting, runs go vet and the unit tests, then builds `bin\pwsh-completion-host.exe`. It does not change your profile or install a service. GNU Make is optional. Both entry points use the same build script as CI.

| GNU Make | PowerShell | Action |
|---|---|---|
| `make` | `.\Build.ps1` | Check and build |
| `make fmt` | `.\Build.ps1 -Task Format` | Apply Go formatting |
| `make test` | `.\Build.ps1 -Task Test` | Run unit tests |
| `make vet` | `.\Build.ps1 -Task Vet` | Run static checks |
| `make check` | `.\Build.ps1 -Task Check` | Verify formatting, vet and tests |
| `make build` | `.\Build.ps1 -Task Build` | Build the executable only |
| `make install` | `.\Build.ps1 -Task Install` | Check, build and copy to the kit designated by `COMPLETION_KIT` |

## Use an existing completion kit

Run `Reset-CompletionKit` in any shell using the old executable before upgrading. Set the path to your local kit and deploy the verified executable.

~~~powershell
$kit = (Resolve-Path .\outputs\Try-PowerShell.ps1).Path
.\Build.ps1 -DeployToKit $kit
& $kit
Get-CompletionKitStatus
~~~

For Make, set `$env:COMPLETION_KIT = $kit` before `make install`. Deployment writes only the host executable under the kit's `lib\host` directory. It verifies the copied file's SHA256. The kit starts the host on the first Zsh request and can use direct Carapace export as a fallback.

## Integration checks

These checks require a matching private MSYS2 Zsh runtime and the base64 completion. The end-to-end benchmark additionally needs PowerShell 7.6, the kit, base64 and clang on PATH with their Zsh routes active.

~~~powershell
$zsh = Join-Path (Split-Path $kit) 'lib\zsh'
.\scripts\Test-Host.ps1 -ZshRoot $zsh
foreach ($mode in 'Direct','Mcp') {
    & "$PSHOME\pwsh.exe" -NoProfile -File .\scripts\Measure-Completion.ps1 -Kit $kit -Mode $mode -Csv ".\$mode-run.csv"
}
~~~

## Documentation

- [Architecture and lifecycle](docs/architecture.md)
- [Wire protocol and runtime contract](docs/protocol.md)
- [Contribution and verification guide](CONTRIBUTING.md)

The host uses a private Zsh configuration. Completion plugins and the commands they call execute as the current user. Load only trusted files. The host does not open network ports.
