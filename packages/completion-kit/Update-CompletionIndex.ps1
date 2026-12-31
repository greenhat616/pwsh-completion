#requires -Version 7.6
# Rebuild only on demand. Never include paths, refs, remotes, Git aliases or shell history.
$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot 'lib\carapace'
$engine = Join-Path $directory 'carapace.exe'
$jobs = @(
    'go ', 'docker ', 'cargo ', 'uv ', 'rustup ', 'kubectl ', 'dotnet ', 'winget ', 'git config --',
    'git ', 'git --','git status --','git log --','git add --','git restore --','git fetch --',
    'git switch --','git checkout --','git commit --','git push --','git pull --',
    'git branch --','git diff --','git clone --','git rebase --','git merge --',
    'rg --','rg --color ','rg --engine ','rg --sort ','rg --sortr ',
    'bat --','bat --paging ','bat --style ','bat --color ','bat --wrap ',
    'nvim --','fzf --','fd --','cargo --','cargo build --','cargo test --',
    'curl --','uv --','gh --','rustup --','python --','node --','docker --','dotnet --'
)
$index = [ordered]@{}
$previous = $env:CARAPACE_SHELL
try {
    $env:CARAPACE_SHELL = 'powershell'
    foreach ($line in $jobs) {
        $words = $line.Split(' ')
        $reply = & $engine $words[0] export @words 2>$null | ConvertFrom-Json
        if ($LASTEXITCODE -or !$reply.values) { continue }
        $set = [ordered]@{}
        foreach ($item in $reply.values) {
            if ($item.value -cnotmatch '^[a-zA-Z0-9._-]+$') { continue }
            if ($words.Count -eq 2 -and !$words[-1]) {
                if ($item.tag -notlike '*commands' -or $item.tag -in 'alias commands','external commands','extension commands') { continue }
                if ($line -eq 'cargo ' -and $item.tag -eq 'other commands') { continue }
            }
            if ($line.EndsWith('--') -and $item.tag -ne 'longhand flags') { continue }
            $set[$item.value] = $item.description ?? $reply.usage ?? $item.value
        }
        if ($set.Count) { $index[$line] = $set }
    }
} finally { $env:CARAPACE_SHELL = $previous }
if (!$index['git ']['status'] -or !$index['rg --']['--hidden']) { throw '关键候选缺失，保留旧索引。' }
$index | ConvertTo-Json -Depth 5 -Compress | Set-Content -LiteralPath (Join-Path $directory 'static.json') -Encoding utf8NoBOM
$catalog = & $engine --list | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -or !$catalog.psbase.Count) { throw 'Empty Carapace catalog' }
$catalog.psbase.Keys | Sort-Object | Set-Content -LiteralPath (Join-Path $directory 'commands.txt') -Encoding utf8NoBOM
$bridges = [ordered]@{}
foreach ($command in ($catalog.psbase.Keys | Sort-Object)) {
    $item = @($catalog[$command] | Where-Object group -eq bridge)[0]
    if ($item.variant) { $bridges[$command]=$item.variant }
}
if ($bridges.Count) {
    $bridges | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $directory 'bridges.json') -Encoding utf8NoBOM
}
"已生成 $($index.Count) 组静态补全和 $($bridges.Count) 个桥接映射。"
