#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ZshRoot,
    [string]$Binary = (Join-Path $PSScriptRoot '..\bin\pwsh-completion-host.exe'),
    [int]$TimeoutMs = 5000
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $ZshRoot).Path
$required = @(
    'usr\bin\cygwin-console-helper.exe',
    'usr\bin\zsh.exe','usr\bin\msys-2.0.dll','usr\bin\msys-ncursesw6.dll',
    'usr\bin\msys-zsh-5.9.2.dll','usr\bin\msys-iconv-2.dll','usr\bin\msys-pcre2-8-0.dll',
    'config\carapace\bridge\zsh\.zshrc','config\carapace\bridge\zsh\.zcompdump_capture'
)
foreach ($relative in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $root $relative) -PathType Leaf)) { throw "Missing $relative" }
}
$info = [Diagnostics.ProcessStartInfo]::new((Resolve-Path -LiteralPath $Binary).Path)
$info.CreateNoWindow = $true
$info.UseShellExecute = $false
$info.ArgumentList.Add((Join-Path $root 'usr\bin\zsh.exe'))
$info.Environment['PATH'] = "$root\usr\bin;" + $env:PATH
$info.Environment['TERM'] = 'xterm-256color'
$info.Environment['PWSH_COMP_FILE'] = ''
$info.Environment['PWSH_COMP_NAME'] = ''
$info.RedirectStandardInput = $info.RedirectStandardOutput = $true
$info.StandardInputEncoding = $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
$proc = [Diagnostics.Process]::Start($info)
try {
    $serial = 0
    foreach ($prefix in '--de','--he') {
        $serial++
        $request = @{id=$serial; args=@('base64',$prefix)} | ConvertTo-Json -Compress
        $proc.StandardInput.WriteLine($request)
        $reply = $proc.StandardOutput.ReadLineAsync()
        if (!$reply.Wait($TimeoutMs) -or !$reply.Result) { throw 'No response from host' }
        $payload = $reply.Result | ConvertFrom-Json
        $expected = if ($prefix -eq '--de') { '--decode' } else { '--help' }
        if ($payload.error -or $payload.version -ne 'zsh-host/1' -or $payload.id -ne $serial -or
            $payload.values.value -notcontains $expected) { throw "Missing $expected" }
        "Request $serial on PID $($proc.Id) returned $expected"
    }
    $proc.StandardInput.Close()
    if (!$proc.WaitForExit($TimeoutMs) -or $proc.ExitCode) { throw 'Unclean host shutdown' }
} finally {
    if (!$proc.HasExited) { $proc.Kill($true) }
    $proc.Dispose()
}
