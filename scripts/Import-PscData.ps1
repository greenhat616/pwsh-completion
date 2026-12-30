#requires -Version 7.6
# Only import an explicitly selected v6 language JSON file, never hooks or templates.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9_.+-]*$')][string]$CommandName,
    [Parameter(Mandatory)][string]$LanguageFile,
    [string]$Kit=$env:COMPLETION_KIT
)
$ErrorActionPreference='Stop'
$source=Get-Item -LiteralPath $LanguageFile
if ($source.Extension -ne '.json' -or $source.Length -gt 8MB) {throw 'Expected a v6 language JSON file up to 8 MiB'}
$raw=[IO.File]::ReadAllText($source.FullName)
$data=$raw | ConvertFrom-Json -AsHashtable -Depth 64 -ErrorAction Stop
if ($data.next -isnot [array] -and $data.option -isnot [array] -and $data.global_option -isnot [array]) {throw 'No static PSC rules found'}
$dir=Join-Path (Split-Path (Resolve-Path -LiteralPath $Kit).Path) 'lib\carapace'
$dest=Join-Path $dir "psc-$($CommandName.ToLowerInvariant()).json"
[IO.File]::WriteAllText("$dest.$PID.tmp",$raw)
[IO.File]::Move("$dest.$PID.tmp",$dest,$true)
"Imported $dest. Run Reset-CompletionKit if the command was previously unknown."
