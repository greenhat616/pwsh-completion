#requires -Version 7.6
[CmdletBinding()]
param(
    [string]$OutFile,
    [string]$Rules="$PSScriptRoot/dist/rules.json",
    [string]$Notices,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.+_-]*$')][string[]]$Snapshot,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.+_-]*$')][string[]]$CommandName
)
$ErrorActionPreference='Stop'
if (!$OutFile) {
    $OutFile=if($CommandName) {"$PSScriptRoot/ZshLite-selected.zip"} else {"$PSScriptRoot/ZshLite-runtime.zip"}
}
$OutFile=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
$files=@{
 'Try-Lite.ps1'='Try-Lite.ps1'
 'ZshLite.psm1'='ZshLite.psm1'
 'Providers.ps1'='Providers.ps1'
 'README.md'='README.md'
}
foreach ($name in @($files.Keys)) { $files[$name]=Join-Path $PSScriptRoot $files[$name] }
$Rules=(Get-Item -LiteralPath $Rules).FullName
if ($Notices) { $files['NOTICES.txt']=(Get-Item -LiteralPath $Notices).FullName }
if (!$CommandName) {$files['dist/rules.json']=$Rules}
foreach ($name in $Snapshot) {
    if ($CommandName -and $name -notin $CommandName) { throw "Snapshot outside selection: $name" }
    $key=$name.ToLowerInvariant()
    $files["dist/zsh-$key.json"]=Join-Path (Split-Path -Parent $Rules) "zsh-$key.json"
}
$temp="$OutFile.$PID.tmp"
try {
    $zip=[IO.Compression.ZipFile]::Open($temp,[IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach($item in $files.GetEnumerator()){
            $null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$item.Value,$item.Key)
        }
        if ($CommandName) {
            $document=[Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($Rules),[Text.Json.JsonDocumentOptions]::new())
            $stream=$zip.CreateEntry('dist/rules.json').Open()
            $writer=[Text.Json.Utf8JsonWriter]::new($stream,[Text.Json.JsonWriterOptions]::new())
            try {
                $writer.WriteStartObject()
                foreach($name in ($CommandName |Sort-Object -Unique)){
                    $key=$name.ToLowerInvariant()
                    $record=$document.RootElement.GetProperty($key)
                    $writer.WritePropertyName($key)
                    $record.WriteTo($writer)
                }
                $writer.WriteEndObject()
            } finally {$writer.Dispose();$stream.Dispose();$document.Dispose()}
        }
    } finally {$zip.Dispose()}
    [IO.File]::Move($temp,$OutFile,$true)
} finally {if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
Get-Item -LiteralPath $OutFile | Select-Object FullName,Length
