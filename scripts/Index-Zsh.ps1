#requires -Version 7.6
# Only for trusted commands whose root long options are stable across projects.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9_.+-]*$')][string[]]$CommandName,
    [string]$Kit=$env:COMPLETION_KIT,
    [string]$Binary="$PSScriptRoot\..\bin\pwsh-completion-host.exe"
)
$ErrorActionPreference='Stop'
$lib=Join-Path (Split-Path (Resolve-Path -LiteralPath $Kit).Path) 'lib'
$zsh="$lib\zsh"
$info=[Diagnostics.ProcessStartInfo]::new((Resolve-Path -LiteralPath $Binary).Path)
$info.CreateNoWindow=$true
$info.UseShellExecute=$false
$info.ArgumentList.Add("$zsh\usr\bin\zsh.exe")
$info.Environment['PATH']="$zsh\usr\bin;$lib\carapace;"+$env:PATH
$info.Environment['TERM']='xterm-256color'
$info.Environment['XDG_CONFIG_HOME']="$zsh\config"
$info.Environment['PWSH_COMP_FILE']=''
$info.Environment['PWSH_COMP_NAME']=''
$info.RedirectStandardInput=$info.RedirectStandardOutput=$true
$info.StandardInputEncoding=$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$proc=[Diagnostics.Process]::Start($info)
try{
    $serial=0
    foreach($name in $CommandName){
        $cmd=$name.ToLowerInvariant()
        $exe=(Get-Command "$cmd.exe" -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $shim=[IO.Path]::ChangeExtension($exe,'.shim')
        if ($exe -match '\\shims\\' -and [IO.File]::Exists($shim) -and [IO.File]::ReadAllText($shim) -match '(?m)^path\s*=\s*"([A-Za-z]:\\[^"]+)"') {
            $exe=$Matches[1]
        }
        $meta=Get-Item -LiteralPath $exe
        $serial++
        $proc.StandardInput.WriteLine((@{id=$serial;args=@($cmd,'--')}|ConvertTo-Json -Compress))
        $line=$proc.StandardOutput.ReadLineAsync()
        if (!$line.Wait(10000) -or !$line.Result) {throw "No response for $cmd"}
        $reply=$line.Result | ConvertFrom-Json
        if ($reply.error -or $reply.id -ne $serial -or !$reply.values.Count -or $reply.values.Count -ge 1000) {
            throw "Missing or potentially truncated option list for $cmd"
        }
        $flags=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach($item in $reply.values){
            if($item.value -cmatch '^--[a-zA-Z0-9][a-zA-Z0-9._+-]*$'){$flags[$item.value]=[string]$item.description}
        }
        if (!$flags.Count){throw "No static long options for $cmd"}
        $index=@{name=$cmd;stamp=$meta.LastWriteTimeUtc.Ticks;length=$meta.Length;groups=@{"$cmd --"=$flags}}
        $file="$lib\carapace\zsh-$cmd.json"
        $tmp="$file.$PID.tmp"
        $index|ConvertTo-Json -Depth 6 -Compress|Set-Content -LiteralPath $tmp -Encoding utf8NoBOM
        [IO.File]::Move($tmp,$file,$true)
        "Saved $($flags.Count) long options for $cmd"
    }
}finally{
    $proc.StandardInput.Close()
    if(!$proc.WaitForExit(2000)){$proc.Kill($true)}
    $proc.Dispose()
}
