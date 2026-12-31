using namespace System.IO
using namespace System.Management.Automation

# This module owns NativeFallback only. A CLI's own Register-ArgumentCompleter wins.
$discovery = @{ Catalog=$null; Cache=@{}; Explicit=@{}; ZshNames=$null; Plugins=@{}; Bundles=@{}; Loaded=@{} }
$zshDir = Join-Path $kitDir 'zsh'
$discovery.InstallCache = @{}
$bridgeIndexPath = Join-Path $kitDir 'carapace\bridges.json'
$bridgeIndex = if ([File]::Exists($bridgeIndexPath)) {
    [File]::ReadAllText($bridgeIndexPath) | ConvertFrom-Json -AsHashtable
} else { @{} }
# Windows can display a loader dialog before zsh writes anything to stderr.
# Check the private installation, including the DLLs needed by child zsh processes.
$zshRequired = @(
    # MSYS2 can allocate a visible console for the Zsh PTY without this helper.
    'usr\bin\cygwin-console-helper.exe',
    'usr\bin\zsh.exe', 'usr\bin\msys-2.0.dll', 'usr\bin\msys-ncursesw6.dll',
    'usr\bin\msys-zsh-5.9.2.dll', 'usr\bin\msys-iconv-2.dll', 'usr\bin\msys-pcre2-8-0.dll',
    'usr\lib\zsh\5.9.2\zsh\zpty.dll', 'usr\lib\zsh\5.9.2\zsh\zle.dll',
    'usr\lib\zsh\5.9.2\zsh\datetime.dll', 'usr\lib\zsh\5.9.2\zsh\complete.dll', 'usr\lib\zsh\5.9.2\zsh\zutil.dll',
    'config\carapace\bridge\zsh\.zshrc', 'config\carapace\bridge\zsh\.zcompdump_capture'
)
function Test-TrialZshRuntime {
    $discovery.ZshMissing = @(foreach ($relative in $zshRequired) {
        if (![File]::Exists([Path]::Combine($zshDir,$relative))) { $relative }
    })
    return ($discovery.ZshMissing.Count -eq 0)
}
$trustedRoots = foreach ($dir in $env:ProgramFiles,${env:ProgramFiles(x86)},$env:SCOOP,$env:SCOOP_GLOBAL,"$HOME\scoop") {
    if ($dir -and $dir -match '^[a-z]:\\.+') { [Path]::GetFullPath($dir).TrimEnd('\') + '\' }
}

function Get-CliInstall([string]$name) {
    $entry=$discovery.InstallCache[$name]
    if ($mode -eq 'Shared' -and $entry -and [Environment]::TickCount64 -lt $entry.Until -and
        $env:Path -ceq $entry.Path -and $PWD.ProviderPath -ceq $entry.Dir) { return $entry.Install }
    $app = $ExecutionContext.InvokeCommand.GetCommand($name, [CommandTypes]::Application)
    if (!$app -or $app.Source -notmatch '^[a-z]:\\') { return }
    $file = $app.Source
    $shim = [Path]::ChangeExtension($file, '.shim')
    if ($file -match '\\shims\\' -and [File]::Exists($shim) -and
        [File]::ReadAllText($shim) -match '(?m)^path\s*=\s*"([A-Za-z]:\\[^"]+)"') {
        $file = [Path]::GetFullPath($Matches[1])
    }
    if (![File]::Exists($file)) { return }
    $trusted = $false
    foreach ($root in $trustedRoots) {
        if ($file.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -and
            $app.Source.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $trusted = $true; break }
    }
    $install=@{ Path=$file; Launcher=$app.Source; Trusted=$trusted; Stamp=[File]::GetLastWriteTimeUtc($file).Ticks }
    if ($mode -eq 'Shared' -and !$useBundled) {
        $discovery.InstallCache[$name]=@{Install=$install; Path=$env:Path; Dir=$PWD.ProviderPath; Until=[Environment]::TickCount64+2000}
    }
    $install
}

function Get-BundledScript($install, [string]$name, [string]$shell) {
    if (!$install) { return }
    $dir = [Path]::GetDirectoryName($install.Path)
    $dirs = @($dir)
    if ([Path]::GetFileName($dir) -in 'bin','cmd') { $dirs += [Path]::GetDirectoryName($dir) }
    $files = if ($shell -eq 'powershell') {
        "_$name.ps1","$name.ps1","$name-completion.ps1","$name.completion.ps1","$name-completions.ps1"
    } else { "_$name","$name.zsh","_$name.zsh" }
    foreach ($folder in $dirs) {
        foreach ($sub in 'complete','completions','autocomplete','completion',"completions\$shell","share\$shell\completions",'share\zsh\site-functions','') {
            foreach ($leaf in $files) {
                if (!$sub -and $leaf -eq "$name.ps1") { continue }
                $path = [Path]::Combine($folder,$sub,$leaf)
                if (![File]::Exists($path)) { continue }
                if ($shell -eq 'powershell' -and [File]::ReadAllText($path) -notmatch 'Register-ArgumentCompleter\b') { continue }
                return $path
            }
        }
    }
}

function Get-GoBridge([string]$path) {
    # Read the Go 1.18+ inline module table. No go.exe, --help, or CLI probe.
    $stream = $reader = $null
    try {
        $stream = [File]::OpenRead($path)
        $reader = [Reflection.PortableExecutable.PEReader]::new($stream)
        foreach ($section in $reader.PEHeaders.SectionHeaders) {
            if ($section.Name -ne '.data') { continue }
            $stream.Position = $section.PointerToRawData
            $buf = [byte[]]::new([Math]::Min(262144,$section.SizeOfRawData))
            $stream.ReadExactly($buf,0,$buf.Length)
            $text = [Text.Encoding]::ASCII.GetString($buf)
            if ($buf[0] -ne 0xff -or !$text.StartsWith('? Go buildinf:')) { return }
            if ($text -cmatch '\ndep\tgithub\.com/spf13/cobra\t') { return 'cobra' }
        }
    } catch { return } finally {
        if ($reader) { $reader.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Test-ZshCommandName([string]$name) {
    if (!(Test-TrialZshRuntime)) { return $false }
    if ($null -eq $discovery.ZshNames) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        # compinit already indexed #compdef declarations, including aliases.
        foreach ($line in [File]::ReadLines("$zshDir\config\carapace\bridge\zsh\.zcompdump_capture")) {
            if ($line -eq ')') { break }
            if ($line -cmatch "^'([a-z0-9][a-z0-9+_.-]*)' '_") { $null = $names.Add($Matches[1]) }
        }
        $discovery.ZshNames = $names
    }
    $discovery.ZshNames.Contains($name)
}

function Set-ZshChildEnvironment($info,[string]$name,[string]$plugin) {
    $info.Environment['PATH'] = "$zshDir\usr\bin;" + $info.Environment['PATH']
    $info.Environment['XDG_CONFIG_HOME'] = "$zshDir\config"
    $info.Environment['TERM'] = 'xterm-256color'
    $info.Environment['PWSH_COMP_NAME'] = $name
    $info.Environment['PWSH_COMP_FILE'] = ''
    if ($plugin) {
        if ($plugin -notmatch '^([a-z]):\\' -or ![File]::Exists($plugin)) { throw 'Missing local Zsh completion' }
        $info.Environment['PWSH_COMP_FILE'] = '/cygdrive/' + $Matches[1].ToLowerInvariant() + $plugin.Substring(2).Replace('\','/')
    }
}

function Get-CobraRoute($install,[string]$name) {
    $route=@{Source='Go metadata';Bridge='cobra'}
    $file=Join-Path $kitDir "carapace\cobra-$name.json"
    if ($mode -eq 'Shared' -and [File]::Exists($file)) {
        $route.Install=$install
    }
    $route
}

function Resolve-CliRoute([string]$name) {
    $inKit = $supported.Contains($name) -or $name -eq 'cmake'
    if (!$discovery.Explicit.ContainsKey($name) -and !$discovery.Plugins.ContainsKey($name)) {
        if ($inKit -and (!$useBundled -or $disableDiscovery)) { return @{ Source='Kit'; Bridge='' } }
        if ($disableDiscovery) { return }
    }
    $install = Get-CliInstall $name
    if (!$install) {
        if ($inKit) { return @{ Source='Kit'; Bridge='' } }
        return
    }
    $key = "$name|$($install.Launcher)|$($install.Path)|$($install.Stamp)"
    if ($discovery.Explicit[$name].Key -eq $key) { return $discovery.Explicit[$name] }
    if ($discovery.Plugins.ContainsKey($name)) {
        return @{ Source='Zsh plugin'; Bridge='zsh'; Plugin=$discovery.Plugins[$name] }
    }
    if ($useBundled -and !$disableDiscovery -and $install.Trusted) {
        if (!$discovery.Bundles.ContainsKey($key)) {
            $psFile = Get-BundledScript $install $name powershell
            $zFile = if (!$psFile -and (Test-TrialZshRuntime)) { Get-BundledScript $install $name zsh }
            $discovery.Bundles[$key] = if ($psFile) {
                @{Source='Bundled'; Bridge='powershell'; Plugin=$psFile}
            } elseif ($zFile) { @{Source='Bundled'; Bridge='zsh'; Plugin=$zFile} }
        }
        $bundle = $discovery.Bundles[$key]
        if ($bundle -and !$discovery.Loaded.ContainsKey($bundle.Plugin)) { return $bundle }
    }
    if ($inKit) { return @{ Source='Kit'; Bridge='' } }
    if ($disableDiscovery) { return }
    if ($discovery.Cache.ContainsKey($key)) { return $discovery.Cache[$key] }
    if ($mode -eq 'Shared' -and $install.Trusted -and !$discovery.Catalog) {
        $known = $bridgeIndex[$name]
        $found = if ($known) { @{Source='Carapace';Bridge=$known;Install=$install} }
            elseif (Test-ZshCommandName $name) { @{Source='Zsh compinit';Bridge='zsh';Install=$install} }
            elseif ($install.Path -like '*.exe' -and (Get-GoBridge $install.Path)) { Get-CobraRoute $install $name }
        if ($found) { $discovery.Cache[$key]=$found; return $found }
    }
    if ($null -eq $discovery.Catalog) {
        $info = New-CompletionProcessInfo
        $info.ArgumentList.Add('--list')
        $discovery.Catalog = Invoke-CompletionProcess $info | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
    $result = $null
    foreach ($entry in $discovery.Catalog[$name]) {
        if ($entry.group -eq 'bridge') {
            if (!$install.Trusted) { continue }
            $result = @{Source='Carapace'; Bridge=$entry.variant}
        } else { $result = @{Source='Carapace'; Bridge=''} }
        break
    }
    if (!$result -and $install.Trusted -and $install.Path.EndsWith('.exe',[StringComparison]::OrdinalIgnoreCase)) {
        $bridge = Get-GoBridge $install.Path
        if ($bridge) { $result = Get-CobraRoute $install $name }
    }
    if (!$result -and $install.Trusted -and (Test-ZshCommandName $name)) {
        $result = @{ Source='Zsh compinit'; Bridge='zsh'; Install=$install }
    }
    if (!$result -and $mode -eq 'Shared' -and [File]::Exists([Path]::Combine($kitDir,'carapace',"psc-$name.json"))) {
        $result=@{Source='PSC data';Bridge='';IndexOnly=$true}
    }
    if ($result.Bridge -in 'cobra','zsh' -and $install.Trusted) { $result.Install=$install }
    $discovery.Cache[$key] = $result
    $result
}

Set-Item Function:global:Get-CliCompletionSource -Value {
    [CmdletBinding()]
    param([Parameter(Mandatory,Position=0,ValueFromPipeline)][ValidatePattern('^[a-z0-9][a-z0-9_.+-]*$')][string[]]$CommandName)
    process {
        foreach ($cmd in $CommandName) {
            $id = $cmd.ToLowerInvariant() -replace '\.exe$',''
            $app = Get-CliInstall $id
            $route = Resolve-CliRoute $id
            $psFile = Get-BundledScript $app $id powershell
            [pscustomobject]@{
                Command=$id; Fallback=if ($suppliedHelp.ContainsKey($id)) { 'HelpText' } else { $route.Source ?? 'Manual/Path' }
                Bridge=$route.Bridge; PowerShellScript=$psFile
                PowerShellLoaded=[bool]($psFile -and $discovery.Loaded[$psFile])
                ZshScript=if ($route.Bridge -eq 'zsh' -and $route.Plugin) { $route.Plugin } else { Get-BundledScript $app $id zsh }
                ZshBuiltIn=Test-ZshCommandName $id
                Executable=$app.Path; TrustedRoot=[bool]$app.Trusted
            }
        }
    }
}

Set-Item Function:global:Enable-CliCompletion -Value {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory,Position=0,ValueFromPipeline)][ValidatePattern('^[a-z0-9][a-z0-9_.+-]*$')][string[]]$CommandName,
        [ValidateSet('detect','powershell','cobra','carapace','click','typer','argcomplete','argcomplete_v1','urfavecli','urfavecli_v1','kingpin','yargs','complete','bpaf','symfony','zsh','fish','bash')]
        [string]$Bridge='detect'
    )
    process {
        foreach ($cmd in $CommandName) {
            $id = $cmd.ToLowerInvariant() -replace '\.exe$',''
            $app = Get-CliInstall $id
            if (!$app) { Write-Warning "找不到本地程序 $id"; continue }
            $kind = $Bridge.ToLowerInvariant()
            if ($kind -eq 'powershell') {
                $path = Get-BundledScript $app $id powershell
                if (!$path) { Write-Warning "$id 没有匹配的 PowerShell 注册脚本"; continue }
                $discovery.Loaded[$path] = $true
                & $path
                continue
            }
            if ($kind -eq 'detect') {
                $info = New-CompletionProcessInfo
                $info.ArgumentList.Add('--detect')
                $info.ArgumentList.Add($id)
                try { $kind = (Invoke-CompletionProcess $info 10000 -ReadDiagnostic).Trim() }
                catch { Write-Warning "$id 探测失败或超时"; continue }
                if ($kind -cnotmatch '^[a-z][a-z0-9_]+$') { Write-Warning "$id 未识别出补全协议"; continue }
            }
            if ($kind -in 'bash','fish' -and !$ExecutionContext.InvokeCommand.GetCommand("$kind.exe",[CommandTypes]::Application)) {
                Write-Warning "PATH 中缺少 $kind.exe，无法使用该桥接"; continue
            }
            $plugin = $null
            if ($kind -eq 'zsh') {
                if (!(Test-TrialZshRuntime)) { Write-Warning "Zsh 缺少文件 $($discovery.ZshMissing -join ', ')"; continue }
                $plugin = Get-BundledScript $app $id zsh
                if (!$plugin -and !(Test-ZshCommandName $id)) { Write-Warning "$id 没有匹配的 Zsh 补全文件"; continue }
            }
            $discovery.Explicit[$id] = @{Source='Explicit'; Bridge=$kind; Plugin=$plugin; Key="$id|$($app.Launcher)|$($app.Path)|$($app.Stamp)"}
            Get-CliCompletionSource $id
        }
    }
}

Set-Item Function:global:Import-ZshCompletion -Value {
    [CmdletBinding()]
    param([Parameter(Mandatory,Position=0,ValueFromPipeline)][string[]]$Path)
    process {
        if (!(Test-TrialZshRuntime)) { throw "Zsh 缺少文件 $($discovery.ZshMissing -join ', ')" }
        foreach ($location in $Path) {
            $item = Get-Item -LiteralPath $location -ErrorAction Stop
            if ($item.FullName -notmatch '^[a-z]:\\') { throw '请指定本地目录或文件' }
            $files = if ($item.PSIsContainer) {
                Get-ChildItem -LiteralPath $item.FullName -File | Where-Object Name -Match '^_|\.zsh$'
            } else { $item }
            foreach ($file in $files) {
                $header = [File]::ReadLines($file.FullName) | Select-Object -First 1
                if ($header -cnotmatch '^#compdef\s+(.+)$') { continue }
                foreach ($id in ($Matches[1] -split '\s+')) {
                    if ($id.StartsWith('#') -or $id.StartsWith('-')) { break }
                    if ($id -cnotmatch '^[a-z0-9][a-z0-9+_.-]*$') { continue }
                    $discovery.Plugins[$id] = $file.FullName
                    $discovery.Explicit.Remove($id)
                    [pscustomobject]@{Command=$id; ZshScript=$file.FullName}
                }
            }
        }
    }
}
