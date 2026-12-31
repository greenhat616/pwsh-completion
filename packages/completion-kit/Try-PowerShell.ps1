#requires -Version 7.6
<#
在 PowerShell 7.6 的新标签页中用 & 运行本文件。关闭标签页即可恢复。
可选：用 -HelpText @{ fzf = (fzf --help) } 提供已知工具的帮助文本。
默认使用本地索引、cd-extras、共享 Zsh、Carapace、PSFzf、CompletionPredictor 和 Starship。
动态补全可能调用 git 等程序。-CarapaceMode Direct 禁用常驻子进程。
-PreferBundled 允许按需执行 Scoop 或 Program Files 包内的补全脚本。-NoDiscovery 关闭新增自动发现。
-ManualOnly 仅使用原来的 PSReadLine 和本地文档补全，请在新窗口中使用。
本脚本占用 NativeFallback 槽，保留已按命令名注册的补全器。
#>
using namespace System.Management.Automation
using namespace System.IO
param(
    [hashtable]$HelpText = @{}, [switch]$ManualOnly,
    [ValidateSet('Shared','Mcp','Direct')][string]$CarapaceMode='Shared',
    [ValidateRange(100,10000)][int]$CompletionTimeoutMs=1800,
    [switch]$NoPrompt, [switch]$NoFzf, [switch]$NoPredictor,
    [switch]$EnableMise, [switch]$EnableZoxide,
    [switch]$NoDiscovery, [switch]$PreferBundled, [switch]$LiveCompletion,
    [switch]$Lazy,
    [ValidateSet('All','Prepare','Navigation','Editor','Activate')][string]$Stage='All',
    [hashtable]$Prepared
)

if (-not (Get-Command Register-ArgumentCompleter).Parameters.ContainsKey('NativeFallback')) {
    throw '需要支持 NativeFallback 的 PowerShell 7.6。'
}

if ($Stage -in 'All','Editor' -and !(Get-Module PSReadLine)) { Import-Module PSReadLine -Global -ErrorAction Stop }
$lib = Join-Path $PSScriptRoot 'lib'
function Set-EditorBindings {
    Set-PSReadLineOption -ShowToolTips -HistoryNoDuplicates -HistorySearchCursorMovesToEnd
    Set-PSReadLineKeyHandler -Chord Tab -Function MenuComplete
    Set-PSReadLineKeyHandler -Chord UpArrow -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Chord DownArrow -Function HistorySearchForward
    Set-PSReadLineKeyHandler -Chord Alt+RightArrow -Function AcceptNextSuggestionWord
    if (![Console]::IsOutputRedirected -and (Get-PSReadLineOption).PredictionSource -eq 'None') {
        Set-PSReadLineOption -PredictionSource History -PredictionViewStyle InlineView
    }
}
if ($Stage -eq 'Editor') {
    Set-EditorBindings
    . (Join-Path $lib 'Interactive.ps1')
    return
}
$carapace = $commandList = $null
if ((Test-Path Function:\Reset-CompletionKit) -and (Get-Command Reset-CompletionKit).ModuleName -eq 'LocalCompletionTrial') {
    Reset-CompletionKit
}
if (!$ManualOnly) {
    $cdModule = Join-Path $lib 'cd-extras\cd-extras.psd1'
    if ($Stage -in 'All','Navigation' -and !(Get-Module cd-extras)) {
        $previousHook = $ExecutionContext.InvokeCommand.CommandNotFoundAction
        try {
            # A missing optional executable (zoxide) can trigger a full module search.
            # Limit this preference to the explicit dependency import.
            $vars = $ExecutionContext.SessionState.PSVariable
            $auto = $vars.Get('global:PSModuleAutoLoadingPreference')
            $limitSearch = $Lazy -and !$auto
            try {
                # Imported modules have their own session state. A local preference
                # in this script would not reach the class constructor.
                if ($limitSearch) {
                    # Ensure the dependency's Get-Alias / Get-Variable commands are loaded.
                    if (!(Get-Module Microsoft.PowerShell.Utility)) {
                        Import-Module Microsoft.PowerShell.Utility -Global -ErrorAction Stop
                    }
                    $global:PSModuleAutoLoadingPreference = 'None'
                }
                Import-Module $cdModule -Global -Function '*' -Alias cdr,cdf,cd-,cd+,up -ErrorAction Stop
            } finally {
                if ($limitSearch) { $vars.Remove('global:PSModuleAutoLoadingPreference') }
            }
            Set-CdExtrasOption -Options @{
                AUTO_CD = $false
                MaxCompletions = 80
                PathCompletions = @('Get-Content','Resolve-Path','Test-Path','Select-String')
            }
        } finally {
            $ExecutionContext.InvokeCommand.CommandNotFoundAction = $previousHook
        }
    }
    if ($Stage -eq 'Navigation') {return}
    $carapace = Join-Path $lib 'carapace\carapace.exe'
    $commandList = Join-Path $lib 'carapace\commands.txt'
    if (![File]::Exists($carapace) -or ![File]::Exists($commandList)) {
        throw '请将 lib 目录和试用脚本放在一起。'
    }
}

# 把辅助函数和缓存留在补全器的私有作用域。
$null = New-Module -Name LocalCompletionTrial -ArgumentList $HelpText,$carapace,$commandList,$lib,$CarapaceMode,$CompletionTimeoutMs,$NoDiscovery,$PreferBundled,$LiveCompletion,$Prepared,$Stage -ScriptBlock {
    param($suppliedHelp,$engine,$list,$kitDir,$mode,$timeoutMs,$disableDiscovery,$useBundled,$liveCompletion,$startup,$startupStage)
    $cache = @{}
    $valueHints = @{}
    Set-Item Function:global:Add-CompletionHelp -Value {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory,Position=0)][ValidatePattern('^[\w][\w.+-]*$')][string]$CommandName,
            [Parameter(Mandatory,ValueFromPipeline)][AllowEmptyString()][string]$Text
        )
        begin { $inputText = [Text.StringBuilder]::new() }
        process {
            if ($inputText.Length + $Text.Length -gt 1048576) { throw '帮助文本超过 1 MiB。' }
            $null = $inputText.AppendLine($Text)
        }
        end {
            $id = $CommandName -replace '\.exe$',''
            $suppliedHelp[$id] = $inputText.ToString()
            $cache.Remove("$id/$id")
            $valueHints.Remove("$id/$id")
        }
    }
    $supported = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($engine) {
        $supported.UnionWith([File]::ReadAllLines($list))
        . (Join-Path $kitDir 'CarapaceSession.ps1')
        . (Join-Path $kitDir 'CompletionDiscovery.ps1')
        . (Join-Path $kitDir 'host\SharedCompletion.ps1')
        if ($startupStage -eq 'Prepare') {
            $startup.Connection=$shared
        } elseif ($startupStage -eq 'Activate' -and $startup.Connection.Server) {
            # The preparing runspace has exited. Only adopt an established
            # connection when the environment and runtime still match.
            if ($startup.Connection.Key -ceq (Get-SharedIdentity)) {
                $shared=$startup.Connection
                $startup.Remove('Connection')
            }
        }
        . (Join-Path $kitDir 'host\ProjectCompletion.ps1')
        . (Join-Path $kitDir 'ComposeCompletion.ps1')

        # PowerShell 7.6 在原生补全器返回空字符串时报错，直接 return 又会补文件。
        # 只清除本插件明确无候选时的路径回退，保留原函数的两种调用方式。
        $tab = Get-Command TabExpansion2
        $originalTab = if ($tab.ModuleName -eq 'LocalCompletionTrial') {
            $tab.Module.SessionState.PSVariable.GetValue('originalTab')
        } else { $tab.ScriptBlock }
        Set-Item Function:global:TabExpansion2 -Value {
            [CmdletBinding(DefaultParameterSetName='Script')]
            param(
                [Parameter(ParameterSetName='Script',Position=0,Mandatory)][AllowEmptyString()][string]$inputScript,
                [Parameter(ParameterSetName='Script',Position=1)][int]$cursorColumn,
                [Parameter(ParameterSetName='Ast',Position=0,Mandatory)][Language.Ast]$ast,
                [Parameter(ParameterSetName='Ast',Position=1,Mandatory)][Language.Token[]]$tokens,
                [Parameter(ParameterSetName='Ast',Position=2,Mandatory)][Language.IScriptPosition]$positionOfCursor,
                [Parameter(ParameterSetName='Script',Position=2)]
                [Parameter(ParameterSetName='Ast',Position=3)][hashtable]$options
            )
            $script:skipFiles = $false
            $result = & $originalTab @PSBoundParameters
            if ($script:skipFiles -and $result) {
                for ($i=$result.CompletionMatches.Count-1; $i -ge 0; $i--) {
                    if ($result.CompletionMatches[$i].ResultType -in 'ProviderItem','ProviderContainer') {
                        $result.CompletionMatches.RemoveAt($i)
                    }
                }
            }
            $result
        }
    }

    function ConvertTo-TrialArgument([string]$value) {
        if ($value -cmatch '^[\p{L}\p{N}_.:/\\+=@~-]+$' -and $value[0] -ne '@') { return $value }
        "'" + [Language.CodeGeneration]::EscapeSingleQuotedStringContent($value) + "'"
    }

    function Complete-TrialPath([string]$word, [bool]$dirsOnly, [string]$prefix = '', [string[]]$extensions) {
        $pattern = if ($word) { $word } else { './' }
        $script:skipFiles = $true
        foreach ($match in (cd-extras\Expand-Path $pattern -Directory:$dirsOnly -MaxResults 80)) {
            $value = $match.FullName
            if (!$value) { continue }
            if ($extensions -and !$match.PSIsContainer -and $match.Extension.TrimStart('.') -notin $extensions) { continue }
            if ($word -notmatch '^(?:[A-Za-z]:|~|[/\\])') {
                $value = Resolve-Path -LiteralPath $value -Relative
            }
            if ($match.PSIsContainer) { $value += '\' }
            [CompletionResult]::new((ConvertTo-TrialArgument ($prefix+$value)), $match.Name, 'ParameterValue', $match.FullName)
        }
    }

    function Complete-TrialArgument($name,$commandAst,$cursorPosition,[string]$word,$route) {
        $bridge = $route.Bridge
        if ($mode -eq 'Shared') {
            $shared.Source='local'
            $shared.LastHit=$false
            $shared.Generation=$null
            $shared.HostUs=$shared.ZleUs=0L
        }
        # 只取光标前的参数文本，不执行 AST。export 提供值、说明及 files/directories 类型。
        $argv = [Collections.Generic.List[string]]::new()
        $argv.Add($name)
        for ($i=1; $i -lt $commandAst.CommandElements.Count; $i++) {
            $element=$commandAst.CommandElements[$i]
            if ($element.Extent.EndOffset -ge $cursorPosition) { break }
            $text = $element.Extent.Text
            if ($element -is [Language.StringConstantExpressionAst]) { $text = $element.Value }
            $argv.Add($text)
        }
        if ($word.StartsWith("'")) { $word = $word.Trim("'").Replace("''","'") }
        elseif ($word.StartsWith('"')) { $word = $word.Trim('"') }
        if ($mode -eq 'Shared' -and !$bridge -and $name -in 'docker','docker-compose','git','npm','pnpm','make','yarn') {
            try {
                $projectMatches = @(Get-ProjectMatches $argv.ToArray() $word)
                if ($projectMatches.Count) { $transport.ProjectHits++;return $projectMatches }
            } catch { $transport.LastError = "Local source: $($_.Exception.GetType().Name)" }
        }
        if (!$bridge -and ($name -eq 'docker-compose' -or ($name -eq 'docker' -and $argv -ccontains 'compose'))) {
            $handled = $false
            $native = @(Complete-ComposeArgument $argv.ToArray() $word ([ref]$handled))
            if ($handled) { return $native }
        }
        if ($mode -eq 'Shared' -and !$route.Plugin -and $route.Source -ne 'Explicit' -and !$shared.Priming) {
            $pscMatches=@(Get-SharedPscMatches $argv.ToArray() $word)
            if ($pscMatches.Count) {return $pscMatches}
            if ($route.IndexOnly) {return}
        }
        if (!$bridge -or ($route.Install -and !$liveCompletion -and !$route.Plugin -and
            ($bridge -eq 'cobra' -or ($bridge -eq 'zsh' -and $argv.Count -eq 1 -and $word.StartsWith('--'))))) {
            $handled=$false
            if ($mode -eq 'Shared') {
                $indexed=@(Get-SharedMatches $argv.ToArray() $word $route ([ref]$handled))
                if ($indexed.Count) {return $indexed}
            }
            if (!$bridge -and !$handled) {
                $indexed=@(Get-IndexedCompletion $argv.ToArray() $word)
                if ($indexed.Count) {return $indexed}
            }
        }
        # 不必经由外部进程即可明确区分的路径参数。
        if (!$bridge -and $name -eq 'git' -and $argv.Count -eq 2 -and $argv[-1] -cin '-C','--git-dir','--work-tree') {
            Complete-TrialPath $word $true
            return
        }
        if (!$bridge -and $name -eq 'rg' -and $argv.Count -eq 1 -and !$word.StartsWith('-')) {
            $script:skipFiles = $true
            return
        }
        if (!$bridge -and $name -eq 'rg' -and $argv.Count -eq 2 -and !$argv[1].StartsWith('-') -and !$word.StartsWith('-')) {
            Complete-TrialPath $word $false
            return
        }
        if (!$bridge -and $name -in 'bat','nvim' -and $argv.Count -eq 1 -and !$word.StartsWith('-')) {
            Complete-TrialPath $word $false
            return
        }
        # 本版 Carapace 未收录 CMake，几个目录参数可直接复用 cd-extras。
        if (!$bridge -and $name -eq 'cmake') {
            if ($argv[-1] -cin '-S','-B','--build','--install','--install-prefix') {
                Complete-TrialPath $word $true
            } elseif ($argv[-1] -cin '-C','-P','--toolchain','--presets-file') {
                Complete-TrialPath $word $false
            }
            return
        }
        $prefix = ''
        if ($word -match '^(--[\w-]+=)(.*)$') { $prefix = $Matches[1]; $word = $Matches[2] }
        $pathWord = $word.Replace('\','/')
        $abbreviated = $false
        $branchArg = $name -eq 'git' -and $argv[-1] -in 'switch','branch','checkout','merge','rebase'
        if (!$branchArg -and $pathWord -match '^(?!//)(.+)/[^/]*$' -and $pathWord -notmatch '[:][/][/]|[*?$]') {
            $parent = $Matches[1] + '/'
            $abbreviated = !(Test-Path -LiteralPath $parent -PathType Container -ErrorAction Ignore)
        }
        # 先让插件在已有目录中判断参数类型，避免把含斜杠的分支、正则等误判为路径。
        $argv.Add($prefix + $(if ($abbreviated) { './' } else { $pathWord }))
        $response = Get-SessionCompletion $argv.ToArray() $bridge $route.Plugin
        if (!$response) { return }
        if ($abbreviated -and $response.values.tag -notcontains 'files' -and $response.values.tag -notcontains 'directories') {
            $argv[$argv.Count-1] = $prefix + $word
            $response = Get-SessionCompletion $argv.ToArray() $bridge $route.Plugin
            if (!$response) { return }
        }
        if ($abbreviated -and ($response.values.tag -contains 'directories' -or $response.values.tag -contains 'files')) {
            Complete-TrialPath $word ($response.values.tag -notcontains 'files') $prefix
            return
        }
        foreach ($choice in $response.values) {
            if (!$choice.value -or $choice.value -match '[\x00-\x1f]') { continue }
            $value = $choice.value
            if ($choice.tag -in 'files','directories' -and $word.Contains('\')) { $value = $value.Replace('/','\') }
            $tip = $choice.description ?? $response.usage
            if (!$tip) { $tip = $choice.tag }
            if (!$tip) { $tip = $value }
            [CompletionResult]::new((ConvertTo-TrialArgument $value), ($choice.display ?? $value), 'ParameterValue', $tip)
        }
        if (!$response.values.Count -and !$response.messages.Count -and !$word.StartsWith('-') -and
            $argv -notcontains '--') { $script:skipFiles = $true }
    }

    function Find-LocalManual([string]$name, [string]$topic) {
        $app = $ExecutionContext.InvokeCommand.GetCommand("$name.exe", [CommandTypes]::Application)
        if (!$app) { return }
        $exe = $app.Source
        if ($exe -notmatch '^[a-z]:\\') { return }
        # Scoop 的 shims 目录只放转发程序，真实文档在对应软件包下。
        $shim = [Path]::ChangeExtension($exe, '.shim')
        if ($exe -match '\\shims\\' -and [File]::Exists($shim) -and
            [File]::ReadAllText($shim) -match '(?m)^path\s*=\s*"([A-Za-z]:\\[^"]+)"') {
            $exe = $Matches[1]
        }
        $dir = [Path]::GetDirectoryName($exe)
        $roots = @($dir)
        if ([Path]::GetFileName($dir) -in 'bin','cmd') {
            $roots += [Path]::GetDirectoryName($dir)
        }
        foreach ($root in $roots) {
            if ($name -eq 'git') {
                foreach ($arch in 'ucrt64','mingw64','mingw32') {
                    $file = "$root\$arch\share\doc\git-doc\$topic.html"
                    if ([File]::Exists($file)) { return $file }
                }
            }
            foreach ($sub in '','doc\','man\','man\man1\','share\man\man1\') {
                $file = "$root\$sub$topic.1"
                if ([File]::Exists($file)) { return $file }
                if ([File]::Exists("$file.gz")) { return "$file.gz" }
            }
        }
    }

    function Read-LocalManual([string]$path) {
        $stream = [File]::OpenRead($path)
        try {
            if ($path.EndsWith('.gz')) {
                $stream = [Compression.GZipStream]::new($stream, [Compression.CompressionMode]::Decompress)
            }
            $reader = [StreamReader]::new($stream)
            try {
                # 限制解压后的大小，避免在编辑行上长时间等待。
                $buf = [char[]]::new(8192)
                $body = [Text.StringBuilder]::new()
                while (($n = $reader.Read($buf,0,$buf.Length)) -gt 0) {
                    if ($body.Length + $n -gt 1048576) { return }
                    $null = $body.Append($buf,0,$n)
                }
                $body.ToString()
            } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    }

    function Add-LocalOption($items, $key, $tip) {
        if ($key -cnotmatch '^(?:--?[a-zA-Z0-9][a-zA-Z0-9_-]*|[a-z][a-z0-9-]*)$' -or $items.ContainsKey($key)) { return }
        $tip = ($tip -replace '[\x00-\x1f\x7f-\x9f]',' ' -replace '\s+',' ').Trim()
        if ($tip -cmatch '^(.{12,155}?[.!?]) [A-Z]') { $tip = $Matches[1] }
        if (!$tip) { $tip = $key }
        if ($tip.Length -gt 160) { $tip = $tip.Substring(0,157) + '…' }
        $items[$key] = $tip
    }

    function ConvertFrom-GitManual($items, $body) {
        # Git for Windows 将手册打包为 HTML。逐组读取 dt 别名及其 dd 说明。
        $groups = [regex]::Matches($body, '(?s)((?:<dt\b[^>]*>[^\r\n]*?</dt>\s*)+)<dd>\s*(?:<p>)?(.{1,800}?)(?:</p>|</dd>|\n\n)', 'None', [TimeSpan]::FromMilliseconds(250))
        foreach ($group in $groups) {
            $tip = [Net.WebUtility]::HtmlDecode(($group.Groups[2].Value -replace '<[^>]+>',''))
            foreach ($entry in [regex]::Matches($group.Groups[1].Value, '<dt\b[^>]*>(.*?)</dt>')) {
                $label = $entry.Groups[1].Value
                if ($label -match '^<a href="git-([a-z][a-z0-9-]*)\.html">git-[^<]+\(1\)</a>$') {
                    Add-LocalOption $items $Matches[1] $tip
                } else {
                    $label = ($label -replace '<[^>]+>','') -replace '^--\[no-\]','--'
                    if ($label -cmatch '^(--?[a-zA-Z0-9][a-zA-Z0-9_-]*)(?=$|[ =\[&])') {
                        Add-LocalOption $items $Matches[1] $tip
                    }
                }
            }
        }
    }

    function ConvertFrom-LocalManual($items, $body, $hints) {
        # 常见 man、mdoc、Sphinx 及纯文本 --help 格式。手册始终作为数据处理。
        $body = $body.Replace('\-', '-').Replace('\(hy','-').Replace('\(aq',"'").Replace('\&','').Replace('\.','.')
        $body = $body -replace '\\f(?:\[[^\]]*\]|[BIPRV])','' -replace '\\%<#[^>]+>',''
        $lines = ($body -replace '\x1b\[[0-9;]*m','') -split '\r?\n'
        for ($i=0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($line -cmatch '^\.It Fl ([-a-zA-Z0-9]+)(?: , ([-a-zA-Z0-9]+))?') {
                $line = '-' + $Matches[1]
                if ($Matches[2]) { $line += ', -' + $Matches[2] }
            } elseif ($line -cmatch '^\.(?:B|BR|BI|IP)\s+(.+)') {
                $line = $Matches[1].Trim('"')
            }
            if ($line -cnotmatch '^\s*--?[.a-zA-Z0-9]') { continue }
            $parts = $line.Trim() -csplit '\s{2,}|(?<=[A-Z\]\)]) (?=[A-Z][a-z])',2
            $tip = $parts[1]
            if ($tip -and $tip -notmatch '[.!?]$' -and $lines[$i+1] -cmatch '^\s{8,}([a-z].+)') {
                $tip += ' ' + $Matches[1]
            }
            if (!$tip) {
                for ($j=$i+1; $j -lt [Math]::Min($i+7,$lines.Count); $j++) {
                    $next = $lines[$j].Trim()
                    if (!$next -or $next -match '^\.(?:RS|IP|sp|PP|Pp|TP|br)\b|^Added in version ') { continue }
                    if ($next -match '^(?:\.|-)') { break }
                    $tip = $next
                    if ($tip -notmatch '[.!?]$' -and $lines[$j+1] -match '^[a-zA-Z]') { $tip += ' ' + $lines[$j+1] }
                    break
                }
            }
            $hint = $null
            if ($parts[0] -match '[ =]\{([\w.-]+(?:,[\w.-]+)+)\}') {
                $hint = @{ Enum = $Matches[1].Split(',') }
            } elseif ($parts[0] -match '[ =]<\s*(dir|directory|folder|file|path|filename)>' -or
                      $parts[0] -cmatch '[ =](DIR|DIRECTORY|FOLDER|FILE|PATH|FILENAME)\b') {
                $hint = @{ Directory = $Matches[1] -in 'dir','directory','folder' }
            }
            foreach ($flag in [regex]::Matches($parts[0], '(?:^|,\s*|\|)(--?[a-zA-Z0-9][a-zA-Z0-9_-]*)(?=$|[\s,=\[<|])')) {
                Add-LocalOption $items $flag.Groups[1].Value $tip
                if ($hint) { $hints[$flag.Groups[1].Value] = $hint }
            }
        }
    }

    Register-ArgumentCompleter -NativeFallback -ScriptBlock {
        param($wordToComplete, $commandAst, $cursorPosition)
        $name = $commandAst.GetCommandName() -replace '\.exe$',''
        if (!$name -or $name -notmatch '^[a-z0-9][a-z0-9_.+-]*$') { return }
        if ($engine -and !$suppliedHelp.ContainsKey($name)) {
            try {
                $route = Resolve-CliRoute $name.ToLowerInvariant()
                if ($route.Bridge -eq 'powershell') {
                    # Register once, then ask PowerShell to complete the original command
                    # again. Mark it first so a script registering a different alias cannot recurse.
                    $discovery.Loaded[$route.Plugin] = $true
                    $null = & $route.Plugin
                    $offset = $cursorPosition - $commandAst.Extent.StartOffset
                    $line = $commandAst.Extent.Text.PadRight($offset)
                    return [CommandCompletion]::CompleteInput($line,$offset,$null).CompletionMatches
                }
                if ($route) {
                    $choices = @(Complete-TrialArgument $name.ToLowerInvariant() $commandAst $cursorPosition $wordToComplete $route)
                    if ($choices.Count) { return $choices }
                }
            } catch {
                $script:skipFiles = $false
                $transport.Failures++
                $transport.LastError = "$($_.Exception.GetType().Name) at $($_.InvocationInfo.ScriptLineNumber)"
            }
        }
        $topic = $name
        $isOption = $wordToComplete -like '-*'
        $skipValue = $false
        $previous = ''
        for ($i=1; $i -lt $commandAst.CommandElements.Count; $i++) {
            $extent = $commandAst.CommandElements[$i].Extent
            if ($extent.EndOffset -ge $cursorPosition - $wordToComplete.Length) { break }
            $arg = $extent.Text
            if ($arg -eq '--') { return }
            $previous = $arg
            if ($topic -ne 'git') { continue }
            if ($skipValue) { $skipValue = $false; continue }
            if ($arg -in '-C','-c','--git-dir','--work-tree','--namespace','--config-env') {
                $skipValue = $true
                continue
            }
            if ($arg.StartsWith('-')) { continue }
            if ($arg -notmatch '^[a-z][a-z0-9-]*$') { return }
            $topic = "git-$arg"
        }
        if ($skipValue) { return }
        if (!$isOption -and $topic -ne 'git' -and $previous -notlike '-*') { return }
        $cacheKey = "$name/$topic"
        if (!$cache.ContainsKey($cacheKey)) {
            $items = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
            $cache[$cacheKey] = $items
            $hints = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $valueHints[$cacheKey] = $hints
            try {
                if ($suppliedHelp.ContainsKey($topic)) {
                    ConvertFrom-LocalManual $items ($suppliedHelp[$topic] -join [Environment]::NewLine) $hints
                } elseif ($file = Find-LocalManual $name $topic) {
                    $body = Read-LocalManual $file
                    if ($body -and $file.EndsWith('.html')) { ConvertFrom-GitManual $items $body }
                    elseif ($body) { ConvertFrom-LocalManual $items $body $hints }
                }
            } catch { return }
        }
        $value = [string]$wordToComplete
        $prefix = ''
        if ($value -match '^(--[\w-]+)=(.*)$') {
            $previous = $Matches[1]; $prefix = "$previous="; $value = $Matches[2]
        }
        $hint = $valueHints[$cacheKey][$previous]
        if ($hint -and (!$isOption -or $prefix)) {
            if ($hint.Enum) {
                $script:skipFiles = $true
                foreach ($item in $hint.Enum) {
                    if ($item.StartsWith($value,[StringComparison]::Ordinal)) {
                        [CompletionResult]::new($prefix+$item,$item,'ParameterValue',$cache[$cacheKey][$previous])
                    }
                }
            } elseif ($engine) {
                Complete-TrialPath $value.Trim('"',"'") $hint.Directory $prefix
            }
            return
        }
        if (!$isOption -and ($topic -ne 'git' -or $wordToComplete -notmatch '^[a-z0-9-]*$')) { return }
        foreach ($entry in $cache[$cacheKey].GetEnumerator()) {
            if ($entry.Key.StartsWith('-') -ne $isOption -or
                !$entry.Key.StartsWith([string]$wordToComplete, [StringComparison]::Ordinal)) { continue }
            $kind = if ($isOption) { 'ParameterName' } else { 'ParameterValue' }
            [CompletionResult]::new($entry.Key, $entry.Key, $kind, $entry.Value)
        }
    }
    Export-ModuleMember -Function @()
}

if ($Stage -eq 'Prepare') { Start-CompletionKit -ConnectOnly; return }
if ($Stage -eq 'Activate') {
    if (!$Prepared.HostPID -or $Prepared.Connection) { Start-CompletionKit -ConnectOnly }
    return
}

Set-EditorBindings
if (!$ManualOnly) {
    . (Join-Path $lib 'Interactive.ps1')
    if ($CarapaceMode -eq 'Shared' -and !$NoDiscovery) {
        if ($Lazy) { Start-CompletionKit -ConnectOnly }
        else {
            Start-CompletionKit
            $null = TabExpansion2 'cd ~/' 5
        }
    }
    Write-Host '试试 cd ~/Doc/Co 后按 Tab 或输入 Get-CompletionKitStatus 查看状态。关闭窗口即可恢复。' -ForegroundColor Cyan
} else {
    Write-Host '已启用 PSReadLine 和手册补全。关闭窗口即可恢复。' -ForegroundColor Cyan
}
