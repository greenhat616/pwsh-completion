using namespace System.IO
using namespace System.Management.Automation

# Read only the simple, unambiguous layouts. Anything that needs parsing,
# evaluation or a merge goes back to the original CLI.
function Read-CompletionFile([string]$file) {
    if ([File]::Exists($file) -and [FileInfo]::new($file).Length -le 524288) {
        return [File]::ReadAllText($file)
    }
}

function Get-SimpleBranches([string]$base) {
    $gitDir=[Path]::Combine($base,'.git')
    if ($env:GIT_DIR -or $env:GIT_WORK_TREE -or $env:GIT_COMMON_DIR) {return}
    $heads=[Path]::Combine($gitDir,'refs','heads')
    if ([Directory]::Exists("$gitDir\refs\remotes") -and [Directory]::GetFileSystemEntries("$gitDir\refs\remotes").Length) {return}
    if (![Directory]::Exists($heads)) { return }
    $branches=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $opts=[EnumerationOptions]::new()
    $opts.RecurseSubdirectories=$true
    $opts.AttributesToSkip=[FileAttributes]::ReparsePoint
    foreach ($file in [Directory]::EnumerateFiles($heads,'*',$opts)) {
        if ($file.EndsWith('.lock')) {continue}
        $null=$branches.Add($file.Substring($heads.Length+1).Replace('\','/'))
        if ($branches.Count -gt 1000) {return}
    }
    $packed=Read-CompletionFile "$gitDir\packed-refs"
    if (!$packed -and [File]::Exists("$gitDir\packed-refs")) {return}
    if ($packed -match '(?m)^[a-f0-9]+ refs/remotes/') {return}
    if ($packed) { foreach ($match in [regex]::Matches($packed,'(?m)^[a-f0-9]+ refs/heads/([^\r\n]+)')) {
        $null=$branches.Add($match.Groups[1].Value)
    } }
    $branches
}

function Get-SimpleServices([string]$dir) {
    if ($env:COMPOSE_FILE -or $env:COMPOSE_ENV_FILES -or [File]::Exists("$dir\.env")) { return }
    $file=''
    foreach ($stem in 'compose','docker-compose') {
        foreach ($suffix in 'yaml','yml') {
            if ([File]::Exists("$dir\$stem.override.$suffix")) {return}
            if ([File]::Exists("$dir\$stem.$suffix")) {
                if ($file) {return}
                $file="$dir\$stem.$suffix"
            }
        }
    }
    if (!$file) {return}
    $body=Read-CompletionFile $file
    if (!$body -or $body -match '(?m)^\s*(include|extends|<<):|[&*]|\$\{|\t|[|>]\s*$') {return}
    $inServices=$false
    $listed=$false
    $services=[Collections.Generic.List[string]]::new()
    foreach ($line in ($body -split '\r?\n')) {
        if ($line -match '^\s*(#.*)?$') {continue}
        if ($line -match '^services:\s*(#.*)?$') {
            if ($listed) {return}
            $listed=$inServices=$true
            continue
        }
        if ($line -match '^[^ ]') {
            if ($line -notmatch '^(version|name|networks|volumes|configs|secrets|x-[\w.-]+):') {return}
            $inServices=$false
        } elseif ($inServices) {
            if ($line -cmatch '^  ([a-zA-Z0-9][a-zA-Z0-9_.-]*):\s*(#.*)?$') {
                $services.Add($Matches[1])
            } elseif (!$line.StartsWith('    ') -or !$services.Count) {return}
        }
    }
    $services
}

function Get-ProjectMatches([string[]]$before,[string]$word) {
    if ($PWD.Provider.Name -ne 'FileSystem' -or $word.StartsWith('-')) {return}
    $dir=$PWD.ProviderPath
    $name=$before[0]
    $items=$null
    if ($name -in 'npm','pnpm','yarn' -and $before.Count -eq 2 -and $before[1] -ceq 'run') {
        $text=Read-CompletionFile "$dir\package.json"
        if (!$text) {return}
        # Enumerate keys only. Do not deserialize the dependency tree or script bodies.
        $doc=[Text.Json.JsonDocument]::Parse($text,[Text.Json.JsonDocumentOptions]::new())
        try {
            $scripts=[Text.Json.JsonElement]::new()
            if (!$doc.RootElement.TryGetProperty('scripts',[ref]$scripts) -or
                $scripts.ValueKind -ne [Text.Json.JsonValueKind]::Object) { return }
            $items=foreach ($prop in $scripts.EnumerateObject()) { $prop.Name }
        } finally { $doc.Dispose() }
        $tip='package.json script'
    } elseif ($name -eq 'git' -and $before[-1] -cin 'switch','checkout') {
        if ($before.Count -eq 4 -and $before[1] -ceq '-C') {
            $dir=[Path]::GetFullPath($before[2],$dir)
        } elseif ($before.Count -ne 2) {return}
        if ($before[-1] -eq 'checkout') {return}
        $items=Get-SimpleBranches $dir
        $tip='Local branch'
    } elseif ($name -eq 'make' -and $before.Count -eq 1) {
        if ($env:MAKEFILES -or $env:MAKEFLAGS -or [File]::Exists("$dir\GNUmakefile")) {return}
        $text=Read-CompletionFile "$dir\Makefile"
        if (!$text -or $text -match '(?m)^(?!\t)(?!\s*(?:#|$))(?!(?:\.PHONY|[a-zA-Z0-9_./-]+):[^:=]*$).+') {return}
        $items=foreach ($target in [regex]::Matches($text,'(?m)^([a-zA-Z0-9_][\w./-]*):')) {$target.Groups[1].Value}
        $tip='Makefile target'
    } elseif ($name -in 'docker','docker-compose') {
        $idx=if ($name -eq 'docker-compose') {1} else {2}
        if ($before.Count -le $idx -or ($idx -eq 2 -and $before[1] -cne 'compose') -or $before[$idx] -cne 'up') {return}
        $picked=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        for ($i=$idx+1;$i -lt $before.Count;$i++) {
            if ($before[$i] -cin '-d','--detach') {continue}
            if ($before[$i].StartsWith('-')) {return}
            $null=$picked.Add($before[$i])
        }
        $items=Get-SimpleServices $dir
        $tip='Compose service'
    } else {return}
    foreach ($item in $items) {
        if (!$item -or $item -match '[\x00-\x1f]' -or !$item.StartsWith($word,[StringComparison]::Ordinal)) {continue}
        if ($tip -eq 'Compose service' -and $picked.Contains($item)) {continue}
        [CompletionResult]::new((ConvertTo-TrialArgument $item),$item,'ParameterValue',$tip)
    }
}
