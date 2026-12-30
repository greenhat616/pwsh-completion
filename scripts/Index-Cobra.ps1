#requires -Version 7.6
# Explicit opt-in: this invokes the named executable's Cobra completion endpoint.
param(
 [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9_.+-]*$')][string]$CommandName,
 [string]$Kit=$env:COMPLETION_KIT
)
$ErrorActionPreference='Stop'
if (!$Kit) {throw 'Specify the PowerShell kit entry path.'}
$cmd = $CommandName.ToLowerInvariant()
$exe=(Get-Command "$cmd.exe" -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$shim=[IO.Path]::ChangeExtension($exe,'.shim')
if ($exe -match '\\shims\\' -and [IO.File]::Exists($shim) -and [IO.File]::ReadAllText($shim) -match '(?m)^path\s*=\s*"([A-Za-z]:\\[^"]+)"') {
    $exe=$Matches[1]
}
$file=Join-Path (Split-Path (Resolve-Path -LiteralPath $Kit).Path) "lib\carapace\cobra-$cmd.json"
function Read-CobraOptions([string[]]$Words) {
    $info=[Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$info.RedirectStandardError=$true
    $info.ArgumentList.Add('__complete')
    foreach($arg in $Words) {$info.ArgumentList.Add($arg)}
    $p=[Diagnostics.Process]::Start($info)
    try {
        $p.StandardInput.Close()
        $null=$p.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        $read=$p.StandardOutput.ReadToEndAsync()
        if (!$p.WaitForExit(3000)) {$p.Kill($true);throw 'Cobra timed out'}
        if ($p.ExitCode -ne 0 -or !$read.Wait(300)) {return}
        $lines=$read.Result.TrimEnd() -split '\r?\n'
        if ($lines[-1] -notmatch '^:\d+$') {return}
        $result=[ordered]@{}
        foreach ($line in $lines) {
            if ($line -notmatch '^([a-z][a-z0-9_-]*|--[a-z][a-z0-9-]*)\t([^\x00-\x1f]+)$') {continue}
            if ($Matches[1].StartsWith('--') -ne ($Words[-1] -eq '--')) {continue}
            $result[$Matches[1]]=$Matches[2]
        }
        $result
    } finally {$p.Dispose()}
}
$commands=Read-CobraOptions @('')
if (!$commands -or $commands.Count -gt 100) {throw 'Expected a Cobra command list with at most 100 named commands.'}
$index=[ordered]@{"$cmd "=$commands}
foreach ($command in @('')+$commands.Keys) {
    $words=if($command){@($command,'--')}else{@('--')}
    $flags=Read-CobraOptions $words
    if ($flags.Count) { $index["$cmd "+($words -join ' ')]=$flags }
}
$meta=Get-Item -LiteralPath $exe
@{name=$cmd;stamp=$meta.LastWriteTimeUtc.Ticks;length=$meta.Length;groups=$index} |ConvertTo-Json -Depth 6 -Compress |Set-Content -LiteralPath $file -Encoding utf8NoBOM
"Saved $($index.Count) groups for $cmd in $file"
