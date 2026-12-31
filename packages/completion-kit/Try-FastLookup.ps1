#requires -Version 7.6
<#
只在当前 PowerShell 窗口中为指定程序建立别名。请先确认命令来源可信。
运行后，命令名固定到此刻解析出的 exe 文件，后续 PATH 变化不会自动切换它。
切换项目工具链前先运行本脚本并加 -Undo。只撤销本脚本创建且未被改写的别名。
#>
[CmdletBinding(DefaultParameterSetName='Enable')]
param(
    [Parameter(ParameterSetName='Enable',Position=0)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._+-]*$')]
    [string[]]$Name=@('git','rg','base64','clang'),
    [Parameter(ParameterSetName='Disable',Mandatory)][switch]$Undo
)
$ErrorActionPreference='Stop'
$marker='LocalCompletionTrial.FastLookup.v1'
if ($Undo) {
    foreach ($entry in @(Get-Alias -Scope Global)) {
        if ($entry.Description -cne "$marker|$($entry.Name)|$($entry.Definition)") {continue}
        Remove-Alias -Scope Global -Name $entry.Name
        [pscustomobject]@{Command=$entry.Name;Action='Restored';File=$entry.Definition}
    }
    return
}
foreach ($tool in $Name) {
    $resolved=$ExecutionContext.InvokeCommand.GetCommand($tool,[System.Management.Automation.CommandTypes]::All)
    if ($resolved -is [System.Management.Automation.AliasInfo] -and
        $resolved.Description -ceq "$marker|$($resolved.Name)|$($resolved.Definition)") {continue}
    if ($resolved -isnot [System.Management.Automation.ApplicationInfo] -or
        $resolved.Source -notmatch '^[A-Za-z]:\\.+\.exe$' -or
        [IO.Path]::GetFileNameWithoutExtension($resolved.Source) -ine $tool -or
        !(Test-Path -LiteralPath $resolved.Source -PathType Leaf) -or
        (Get-Alias -Scope Global -Name $tool -ErrorAction Ignore)) {
        Write-Warning "跳过 $tool，未解析到同名本地 exe 或已有别名、函数或命令。"
        continue
    }
    $path=$resolved.Source
    Set-Alias -Scope Global -Name $tool -Value $path -Description "$marker|$tool|$path"
    [pscustomobject]@{Command=$tool;Action='Pinned';File=$path}
}
