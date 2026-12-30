#requires -Version 7.6
param([string]$Kit=$env:COMPLETION_KIT,[int]$Rounds=10,[string]$Csv="$PSScriptRoot\..\bin\Native.csv")
$ErrorActionPreference='Stop'
$root=Join-Path (Split-Path (Resolve-Path -LiteralPath $Kit).Path) 'lib\zsh'
$info=[Diagnostics.ProcessStartInfo]::new("$root\usr\bin\zsh.exe")
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.Environment['PATH']="$root\usr\bin;"+$env:Path
$info.Environment['TERM']='xterm-256color'
$info.ArgumentList.Add('-f')
$info.ArgumentList.Add('-c')
$info.ArgumentList.Add([IO.File]::ReadAllText("$PSScriptRoot\native-bench.zsh").Replace("`r",''))
$info.RedirectStandardInput=$info.RedirectStandardOutput=$true
$info.StandardInputEncoding=$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$cases= & "$PSScriptRoot\ComparisonCases.ps1"
$timer=[Diagnostics.Stopwatch]::StartNew()
$proc=[Diagnostics.Process]::Start($info)
function Read-Frame {
 $read=$proc.StandardOutput.ReadLineAsync()
 if (!$read.Wait(10000) -or !$read.Result) {throw 'No response from native Zsh'}
 $read.Result
}
try {
 $proc.StandardInput.NewLine="`n"
 if ((Read-Frame) -ne 'READY'){throw 'Native initialization failed'}
 $startup=$timer.ElapsedMilliseconds
 $rows=foreach($r in 0..$Rounds){
  foreach($line in $cases.Keys){
   $proc.StandardInput.WriteLine($line)
   $fields=(Read-Frame) -split "`t"
   $stem=$line.Split(' ')[0]+' '+$cases[$line][0]
   if($fields[0] -ne 'TIME' -or [int]$fields[2] -ne $cases[$line].Count -or $fields[3].TrimEnd(' ','=') -cne $stem){throw "Unexpected completion for $line -> $fields"}
   [pscustomobject]@{Round=$r;Line=$line;Ms=[long]$fields[1]/1000;Count=[int]$fields[2];Buffer=$fields[3];StartupMs=$startup}
  }
 }
 $rows|Export-Csv -LiteralPath $Csv -NoTypeInformation
 $rows|Select-Object -First 8|Format-Table
}finally{
 $proc.StandardInput.Close()
 if(!$proc.WaitForExit(2000)){$proc.Kill($true)}
 $proc.Dispose()
}
