#requires -Version 7.6
using namespace System.Management.Automation
using namespace System.Collections.Generic

# Generated files are data. Never dot-source a completion definition.
. "$PSScriptRoot\Providers.ps1"
$script:catalog = $null
$script:document = $null
$script:enabled = @{}
$script:dataDir = $null

function Import-ZshLiteData {
    param([string]$Path = "$PSScriptRoot\dist\rules.json",[hashtable]$Prepared)
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.Length -gt 16MB) {throw 'Rules exceed 16 MiB'}
    $script:dataDir = $file.DirectoryName
    if ($Prepared.RulesDocument -is [Text.Json.JsonDocument] -and $Prepared.RulesFile -ceq $file.FullName -and
        $Prepared.RulesStamp -eq $file.LastWriteTimeUtc.Ticks -and $Prepared.RulesSize -eq $file.Length) {
        $doc=$Prepared.RulesDocument
        $Prepared.Remove('RulesDocument')
    } else {
        $doc=[Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($file.FullName),[Text.Json.JsonDocumentOptions]::new())
    }
    if ($doc.RootElement.ValueKind -ne 'Object') {$doc.Dispose();throw 'Invalid completion index'}
    if ($script:document) {$script:document.Dispose()}
    $script:document=$doc
    $script:catalog=@{}
}

function Get-LiteRule([string]$key) {
    if ($script:catalog.ContainsKey($key)) {return $script:catalog[$key]}
    $el=[Text.Json.JsonElement]::new()
    if (!$script:document.RootElement.TryGetProperty($key,[ref]$el)){return}
    $rule=$el.GetRawText() | ConvertFrom-Json -AsHashtable -Depth 32 -ErrorAction Stop
    $script:catalog[$key]=$rule
    $rule
}

function Get-ZshLiteSnapshot($name) {
    # A snapshot is a list of root options for one known executable version.
    $path=Join-Path $script:dataDir "zsh-$name.json"
    if (![IO.File]::Exists($path)) {return}
    $app=$ExecutionContext.InvokeCommand.GetCommand("$name.exe",[CommandTypes]::Application)
    if (!$app) {return}
    $exe=[IO.FileInfo]::new($app.Source)
    $data=[IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -Depth 10 -ErrorAction Stop
    if ($data.name -cne $name -or $data.stamp -ne $exe.LastWriteTimeUtc.Ticks -or $data.length -ne $exe.Length) {
        throw "Stale or mismatched snapshot for $name"
    }
    $options=$data.groups["$name --"]
    $flags=@(foreach($key in $options.Keys) {
        if ($key -cmatch '^--[a-zA-Z0-9][a-zA-Z0-9._+-]*$') {
            @{name=$key;tip=$options[$key]}
        }
    })
    if ($flags.Count) {
        @{source="snapshot/zsh-$name.json";flags=$flags;positions=@{};snapshot=$true;path=$env:PATH;skipped=0}
    }
}

function Get-ZshLiteCommand {
    if ($null -eq $script:catalog) {Import-ZshLiteData}
    $names=[HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($property in $script:document.RootElement.EnumerateObject()) {$null=$names.Add($property.Name)}
    foreach($key in $script:catalog.Keys){$null=$names.Add($key)}
    foreach ($key in $names) {
        $r=Get-LiteRule $key
        [pscustomobject]@{Name=$key; Source=$r.source; Mode=$r.mode; Subcommands=$r.children.Count; Flags=$r.flags.Count; Positions=$r.positions.Count; Skipped=$r.skipped; Enabled=$script:enabled.ContainsKey($key)}
    }
}

function Get-ZshLiteValue($spec, [string]$word, [string]$head) {
    if (!$spec -or $spec.kind -eq 'text') {return}
    if ($spec.separator) {
        $i=$word.LastIndexOf([string]$spec.separator,[StringComparison]::Ordinal)
        if ($i -ge 0) { $head+=$word.Substring(0,$i+1);$word=$word.Substring($i+1) }
    }
    if ($spec.kind -eq 'alternative') {
        $seen=[HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($part in $spec.parts) {
            foreach ($v in @(Get-ZshLiteValue $part $word $head)) {if ($seen.Add($v.CompletionText)) {$v}}
        }
    } elseif ($spec.kind -eq 'cwd') {
        # Specific Zsh glob *(N) maps to non-dot entries of the current directory.
        if ($PWD.Provider.Name -ne 'FileSystem') {return}
        foreach ($path in [IO.Directory]::EnumerateFileSystemEntries($PWD.ProviderPath)) {
            $item=[IO.Path]::GetFileName($path)
            if ($item.StartsWith('.') -or !$item.StartsWith($word,[StringComparison]::Ordinal) -or $item -match '\p{Cc}') {continue}
            $text=if ($item -cmatch '^[A-Za-z0-9_.+-]+$') {$item} else {"'"+$item.Replace("'","''")+"'"}
            [CompletionResult]::new($text,$item,'ParameterValue',$item)
        }
    } elseif ($spec.kind -eq 'enum') {
        foreach ($item in $spec['values']) {
            if ($item.StartsWith($word,[StringComparison]::Ordinal)) {
                [CompletionResult]::new($head+$item,$item,'ParameterValue',$item)
            }
        }
    } elseif ($spec.kind -in 'file','directory') {
        foreach ($item in [CompletionCompleters]::CompleteFilename($word)) {
            if ($spec.kind -eq 'directory' -and $item.ResultType -ne 'ProviderContainer') {continue}
            if ($spec['values'].Count -and $item.ResultType -ne 'ProviderContainer') {
                $accept=$false
                foreach($glob in $spec['values']) {
                    if($item.ListItemText -like $glob) {$accept=$true;break}
                }
                if(!$accept){continue}
            }
            if (!$head) {$item;continue}
            $text=$head+$item.CompletionText
            [CompletionResult]::new($text,$item.ListItemText,$item.ResultType,$item.ToolTip)
        }
    } else {
        $seen=[HashSet[string]]::new([StringComparer]::Ordinal)
        try {
            foreach($entry in (Get-LiteSource $spec.kind $spec $context $word)) {
                $item=[string]$entry
                if (!$item -or $item -match '\p{Cc}' -or !$item.StartsWith($word,[StringComparison]::OrdinalIgnoreCase) -or !$seen.Add($item)){continue}
                $full=$head+$item
                # Always quote shell syntax in dynamic names, including smart quotes.
                if ($full -match '[\u2018\u2019\u201A\u201B]'){continue}
                $text=if ($full -cmatch '^[a-zA-Z0-9_.:/@=+,-]+$') {$full} else {"'"+$full.Replace("'","''")+"'"}
                [CompletionResult]::new($text,$item,'ParameterValue',$item)
                if ($seen.Count -ge 500) {break}
            }
        } catch { Write-Verbose "Provider $($spec.kind) failed: $($_.Exception.Message)" }
    }
}

function Get-ZshLiteCompletion {
    param(
        [Parameter(Mandatory)][string]$CommandName,
        [string[]]$Before=@(),
        [string]$Word=''
    )
    if ($null -eq $script:catalog) {Import-ZshLiteData}
    $key=$CommandName.ToLowerInvariant()
    $rule=Get-LiteRule $key
    if (!$rule) {return}
    $context=@{Command=$key;Before=$Before;Word=$Word;Directory=$PWD.ProviderPath;Subcommand=''}
    if ($key -in 'git','make','gmake') {
        for ($c=0;$c -lt $Before.Count;$c++){
            if($Before[$c] -ceq '-C' -and $c+1 -lt $Before.Count){
                $c++
                try {$context.Directory=[IO.Path]::GetFullPath($Before[$c],$context.Directory)} catch {return}
            } elseif ($Before[$c] -notlike '-*') {break}
        }
    }
    if ($context.Directory -like '\\*' -and $key -in 'git','make','gmake','npm') {return}
    if ($rule.snapshot -and ($Before.Count -or !$Word.StartsWith('--') -or $rule.path -cne $env:PATH)) {return}
    if (!$rule.Contains('lookup')) {
        $lookup=[Dictionary[string,object]]::new([StringComparer]::Ordinal)
        foreach ($f in $rule.flags) {$lookup[$f.name]=$f}
        $rule['lookup']=$lookup
    }
    $lookup=$rule.lookup
    $used=[HashSet[string]]::new([StringComparer]::Ordinal)
    $blocked=[HashSet[string]]::new([StringComparer]::Ordinal)
    $pos=1
    $stop=$false
    $pending=$null
    $index=0
    foreach ($token in $Before) {
        if ($pending) {
            if (!$pending[$index].optional -or !$token.StartsWith('-')) {
                $index++
                if ($index -ge $pending.Count) {$pending=$null}
                continue
            }
            $pending=$null
        }
        if (!$stop -and $token -ceq '--') {$stop=$true;continue}
        if (!$stop -and $pos -eq 1 -and $rule.children -and $rule.children.Contains($token)) {
            $context.Subcommand=$token
            $rule=$rule.children[$token]
            if (!$rule.Contains('lookup')) {
                $localFlags=[Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($childFlag in $rule.flags) {$localFlags[$childFlag.name]=$childFlag}
                $rule['lookup']=$localFlags
            }
            $lookup=$rule.lookup
            $used.Clear();$blocked.Clear()
            continue
        }
        if ($stop -or !$token.StartsWith('-') -or $token -ceq '-') {$pos++;continue}
        $name=$token.Split('=',2)[0]
        $flag=$lookup[$name]
        if (!$flag -and $token.Length -gt 2 -and !$token.StartsWith('--')) {
            $name=$token.Substring(0,2)
            $flag=$lookup[$name]
            if ($flag.attach -notin '+','-') {return}
        }
        # Unknown flags can change the meaning of every remaining position.
        if (!$flag) {return}
        $null=$used.Add($flag.name)
        if ($flag.group) {$null=$used.Add($flag.group)}
        foreach ($e in $flag.excludes) {$null=$blocked.Add($e)}
        $index=if ($token -ceq $name) {0} else {1}
        if ($index -lt $flag.args.Count) {$pending=$flag.args}
    }
    if ($pending -and (!$pending[$index].optional -or !$Word.StartsWith('-'))) {
        Get-ZshLiteValue $pending[$index] $Word ''
        return
    }
    if (!$stop -and $Word.StartsWith('-')) {
        if ($blocked.Contains('-')) {return}
        $eq=$Word.IndexOf('=')
        if ($eq -gt 0) {
            $f=$lookup[$Word.Substring(0,$eq)]
            if ($f.args.Count -and $f.attach -in '=','==') {
                Get-ZshLiteValue $f.args[0] $Word.Substring($eq+1) $Word.Substring(0,$eq+1)
            }
            return
        }
        if ($Word.Length -gt 2 -and !$Word.StartsWith('--')) {
            $f=$lookup[$Word.Substring(0,2)]
            if ($f.args.Count -and $f.attach -in '+','-') {
                Get-ZshLiteValue $f.args[0] $Word.Substring(2) $Word.Substring(0,2)
                return
            }
        }
        :candidate foreach ($f in $rule.flags) {
            if (!$f.name.StartsWith($Word,[StringComparison]::Ordinal)) {continue}
            if (!$f.repeat -and $used.Contains($f.name)) {continue}
            if ($blocked.Contains($f.name) -or ($f.group -and $blocked.Contains($f.group))) {continue}
            foreach ($item in $f.excludes) {
                if ($used.Contains($item) -or ($item -eq '-' -and $used.Count) -or ($item -eq ':' -and $pos -gt 1)) {continue candidate}
            }
            $tip=if ($f.tip) {$f.tip} else {$f.name}
            [CompletionResult]::new($f.name,$f.name,'ParameterName',$tip)
        }
        return
    }
    if ($blocked.Contains(':')) {return}
    if (!$stop -and $pos -eq 1 -and $rule.children) {
        $children=[HashSet[string]]::new([StringComparer]::Ordinal)
        if ($rule.positions -and $rule.positions['1'].kind -eq 'enum') {
            foreach ($c in $rule.positions['1'].values) {$null=$children.Add($c)}
        }
        foreach ($c in $rule.children.psbase.Keys) {$null=$children.Add($c)}
        Get-ZshLiteValue @{kind='enum';values=$children} $Word ''
        return
    }
    if (!$rule.positions) {return}
    $value=$rule.positions[[string]$pos]
    if (!$value) {$value=$rule.positions['*']}
    if ($value) { Get-ZshLiteValue $value $Word '' }
}

$script:adapter = {
    param($wordToComplete,$commandAst,$cursorPosition)
    $cmd=[IO.Path]::GetFileNameWithoutExtension($commandAst.GetCommandName())
    $original=[IO.Path]::GetFileName($commandAst.GetCommandName())
    if ($script:enabled.ContainsKey($original)) {$cmd=$original}
    if (!$script:enabled.ContainsKey($cmd)) {return}
    $before=[List[string]]::new()
    for ($i=1;$i -lt $commandAst.CommandElements.Count;$i++) {
        $node=$commandAst.CommandElements[$i]
        if ($node.Extent.EndOffset -ge $cursorPosition) {break}
        if ($node -is [Language.StringConstantExpressionAst]) {$before.Add($node.Value)}
        else {$before.Add($node.Extent.Text)}
    }
    Get-ZshLiteCompletion -CommandName $cmd -Before $before.ToArray() -Word $wordToComplete
}

function Enable-ZshLite {
    [CmdletBinding()]
    param([Parameter(Mandatory,Position=0)][ValidatePattern('^[a-z0-9][a-z0-9.+_-]*$')][string[]]$CommandName, [switch]$Lazy)
    if ($null -eq $script:catalog) {Import-ZshLiteData}
    foreach ($name in $CommandName) {
        $key=$name.ToLowerInvariant()
        $snapshot=Get-ZshLiteSnapshot $key
        if ($snapshot) {$script:catalog[$key]=$snapshot}
        elseif ($Lazy) {
            # Verify membership before taking over completion, but leave rule
            # conversion to Get-LiteRule on the first query for this command.
            $entry=[Text.Json.JsonElement]::new()
            if (!$script:document.RootElement.TryGetProperty($key,[ref]$entry) -or
                $entry.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
                throw "No extracted rule or verified snapshot for $key"
            }
        }
        elseif (!(Get-LiteRule $key)) {throw "No extracted rule or verified snapshot for $key"}
    }
    foreach ($name in $CommandName) {
        $key=$name.ToLowerInvariant()
        Register-ArgumentCompleter -Native -CommandName $key,"$key.exe" -ScriptBlock $script:adapter
        $script:enabled[$key]=$true
    }
}
Export-ModuleMember -Function Register-ZshLiteProvider,Enable-ZshLite,Get-ZshLiteCompletion,Get-ZshLiteCommand,Import-ZshLiteData
