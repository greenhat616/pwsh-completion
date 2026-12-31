using namespace System.IO
using namespace System.IO.Pipes

# Private adapter, dot-sourced in the completion kit module.
$shared = @{ Stream=$null; Reader=$null; Writer=$null; Hello=$null; Connect=$null; Server=0
    Key=''; Identity=''; Joins=0; NewHosts=0; ZleUs=0L; HostUs=0L; Environment=''; Error='' }

function Complete-HostLaunch {
    if (!$shared.Launch) { return }
    try {
        if (!$shared.Launch.GetAwaiter().GetResult()) { throw 'Host process did not start' }
    } finally {
        $shared.Process.Dispose()
        $shared.Launch=$shared.Process=$null
    }
}

function Close-SharedCompletion {
    try { Complete-HostLaunch } catch { $shared.Error=$_.Exception.GetType().Name }
    # Never kill a process leased by another terminal.
    if ($shared.Stream) { $shared.Stream.Dispose() }
    $shared.Stream=$shared.Hello=$shared.Connect=$shared.Writer=$shared.Reader=$null
    $shared.Server=0
    $shared.WorkerPID=0
    $shared.Probes=0
    $shared.Key=''
}

function Get-SharedIdentity {
    $user=[Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $admin=([Security.Principal.WindowsPrincipal]::new($user)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $stamp=[File]::GetLastWriteTimeUtc($zshHostPath).Ticks
        $engineStamp=[File]::GetLastWriteTimeUtc($engine).Ticks
        $buf=[Text.StringBuilder]::new("$($user.User.Value)|$admin|$zshHostPath|$stamp|$zshDir|$engine|$engineStamp")
    } finally { $user.Dispose() }
    $envMap=[Environment]::GetEnvironmentVariables()
    $names=[string[]]$envMap.Keys
    [Array]::Sort($names,[StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        if ($name -in 'WT_SESSION','WT_PROFILE_ID','TERM_SESSION_ID','PWD','OLDPWD','SHLVL','_') { continue }
        $null=$buf.Append([char]0).Append($name.ToUpperInvariant()).Append('=').Append($envMap[$name])
    }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($buf.ToString())))
}

function Start-SharedCompletion([string]$command='', [string]$plugin='', [switch]$Background) {
    if (!$shared.Identity) { $shared.Identity=Get-SharedIdentity }
    $key=$shared.Identity
    if ($plugin) {
        $stamp=[File]::GetLastWriteTimeUtc($plugin).Ticks
        $bytes=[Text.Encoding]::UTF8.GetBytes("$key|$command|$plugin|$stamp")
        $key=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    }
    if ($shared.Key -ceq $key -and $shared.Stream -and ($shared.Connect -or $shared.Stream.IsConnected)) {return}
    Close-SharedCompletion
    $options=[PipeOptions]::CurrentUserOnly -bor [PipeOptions]::Asynchronous
    $pipe=[NamedPipeClientStream]::new('.',"pwsh-completion-v2-$key",[PipeDirection]::InOut,$options,[Security.Principal.TokenImpersonationLevel]::Identification)
    $shared.Stream=$pipe
    $shared.Key=$key
    try {
        $pipe.Connect(1)
        $shared.Joins++
    } catch [TimeoutException] {
        $info=New-CompletionProcessInfo
        $info.FileName=$zshHostPath
        $info.ArgumentList.Add('--serve')
        $info.ArgumentList.Add($key)
        $info.ArgumentList.Add("$zshDir\usr\bin\zsh.exe")
        $info.ArgumentList.Add($engine)
        $saved=@{}
        foreach ($keyName in 'PATH','XDG_CONFIG_HOME','TERM') { $saved[$keyName]=$info.Environment[$keyName] }
        Set-ZshChildEnvironment $info $command $plugin
        foreach ($keyName in $saved.Keys) {
            if ($null -eq $saved[$keyName]) { $null=$info.Environment.Remove($keyName) }
            else { $info.Environment[$keyName]=$saved[$keyName] }
        }
        foreach($name in 'WT_SESSION','WT_PROFILE_ID','TERM_SESSION_ID','PWD','OLDPWD','SHLVL','_'){
            $null=$info.Environment.Remove($name)
        }
        if ($Background) {
            # Queue only Process.Start. No script block or PowerShell session
            # state is accessed from the thread pool.
            $proc=[Diagnostics.Process]::new()
            $proc.StartInfo=$info
            $start=[Diagnostics.Process].GetMethod('Start',[type[]]@()).CreateDelegate([Func[bool]],$proc)
            $shared.Launch=[Threading.Tasks.Task[bool]]::Factory.StartNew($start)
            $shared.Process=$proc
        } else {
            $proc=[Diagnostics.Process]::Start($info)
            $proc.Dispose()
        }
        $shared.NewHosts++
        $shared.Connect=$pipe.ConnectAsync(5000)
    }
    $transport.ZshStarts++
}

function Confirm-SharedConnection([int]$wait) {
    if ($shared.Server) { return $true }
    if ($shared.Launch) {
        if (!$shared.Launch.Wait($wait)) { return $false }
        Complete-HostLaunch
    }
    if (!$shared.Stream) { return $false }
    if ($shared.Connect) {
        if (!$shared.Connect.Wait($wait)) {return $false}
        $shared.Connect=$null
    }
    if (!$shared.Hello) {
        $encoding=[Text.UTF8Encoding]::new($false)
        $shared.Reader=[StreamReader]::new($shared.Stream,$encoding)
        $shared.Writer=[StreamWriter]::new($shared.Stream,$encoding)
        $shared.Writer.AutoFlush=$true
        $shared.Hello=$shared.Reader.ReadLineAsync()
    }
    if (!$shared.Hello.Wait($wait)) {return $false}
    $hello=$shared.Hello.Result | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if (!$hello.pid -or $hello.protocol -ne 2) {throw 'Shared host handshake failed'}
    $shared.Server=[int]$hello.pid
    $shared.Error=''
    return $true
}

function Invoke-SharedCompletion([string[]]$words,[string]$plugin,[switch]$Carapace,[string]$ProviderBridge,[switch]$Index,$Install) {
    if (!$Index -or !$shared.Stream) { Start-SharedCompletion $words[0] $plugin }
    if (!(Confirm-SharedConnection $timeoutMs)) {throw [TimeoutException]::new('Shared host startup timed out')}
    $id=++$transport.Serial
    $message=@{id=$id;args=$words;cwd=$PWD.ProviderPath}
    if ($Index) {
        $message.provider='index'
        $message.bridge=$ProviderBridge
        if ($Install) {
            $message.stamp=$Install.Stamp
            $message.length=[FileInfo]::new($Install.Path).Length
        }
    } elseif ($liveCompletion -or $shared.Priming) { $message.live=$true }
    if ($Carapace) { $message.provider='carapace'; $message.bridge=$ProviderBridge }
    $request=$message | ConvertTo-Json -Depth 3 -Compress
    $shared.Writer.WriteLine($request)
    $read=$shared.Reader.ReadLineAsync()
    if (!$read.Wait($timeoutMs)) {throw [TimeoutException]::new('Shared completion timed out')}
    if (!$read.Result) {throw [EndOfStreamException]::new('Shared host closed the pipe')}
    $reply=$read.Result | ConvertFrom-Json -ErrorAction Stop
    if ($reply.id -ne $id -or $reply.error -or $reply.version -ne 'zsh-host/1'){throw 'Unexpected shared host response'}
    $shared.HostUs=$reply.hostUs
    $shared.ZleUs=[long]$reply.zleUs
    $shared.Source=$reply.source
    $shared.LastHit=[bool]$reply.cached
    $shared.Generation=$reply.generation
    if ($Index) {
        if (!$ProviderBridge) { $shared.Groups=$reply.groups }
        if ($reply.values.Count) { $shared.IndexHits++ }
        return $reply
    }
    if ($reply.cached) {
        $shared.CacheHits++
        $transport.Hits++
        if ($Carapace) { return $reply.payload }
        return $reply
    }
    if ($Carapace) {
        if (!$reply.payload.version) {throw 'Missing MCP payload'}
        $shared.WorkerPID=$reply.workerPid
        $shared.McpRequests++
        return $reply.payload
    }
    if ($shared.Priming) { $shared.Probes++ } else { $transport.ZshRequests++ }
    $reply
}

# Existing registrations and explicit plugins take priority over imported PSC data.
function Get-SharedPscMatches([string[]]$before,[string]$word) {
    if (!$liveCompletion -and [File]::Exists([Path]::Combine([Path]::GetDirectoryName($engine),"psc-$($before[0]).json"))) {
        $used=$false
        Get-SharedMatches $before $word @{Bridge='psc'} ([ref]$used)
    }
}

# Index lookup never executes a CLI. Leave command-specific registrations,
# project data and any explicitly selected bridge in the caller's control.
function Get-SharedMatches([string[]]$before,[string]$word,$route,[ref]$handled) {
    if ($PWD.Provider.Name -ne 'FileSystem' -or $disableDiscovery -or
        ![File]::Exists($zshHostPath)) {return}
    try {
        if (!$shared.Stream) {
            if (!(Test-TrialZshRuntime)) {return}
            Start-SharedCompletion
        }
        # Imported rules can be the only provider for a command. On a cold
        # connection, give them the same handshake budget as a live query.
        if (!$shared.Server -and $route.Bridge -ne 'psc' -and !(Confirm-SharedConnection 0)) {return}
        if ($staticIndex.Count) { $script:staticIndex=@{} }
        $reply=Invoke-SharedCompletion ($before+@($word)) '' -Index -ProviderBridge $route.Bridge -Install $route.Install
        $handled.Value=$true
        if (!$reply.values.Count) {return}
        $transport.IndexHits++
        foreach ($candidate in $reply.values) {
            $value=$candidate.value
            $tip=if ($candidate.description) {$candidate.description} else {$value}
            [Management.Automation.CompletionResult]::new($value,$value,'ParameterValue',$tip)
        }
    } catch {
        $shared.Error=$_.Exception.GetType().Name
        Close-SharedCompletion
    }
}

Set-Item Function:global:Start-CompletionKit -Value {
    param([switch]$Wait,[string[]]$Warmup,[switch]$ConnectOnly)
    if ($mode -ne 'Shared' -or $PWD.Provider.Name -ne 'FileSystem' -or
        !(Test-Path -LiteralPath $zshHostPath -PathType Leaf) -or !(Test-TrialZshRuntime)) {return}
    try {
        Start-SharedCompletion -Background:$ConnectOnly
        if ($ConnectOnly -and !$Wait -and !$Warmup) { return }
        $null=Test-ZshCommandName ''
        if (($Wait -or $Warmup) -and !(Confirm-SharedConnection 6000)) {throw 'Shared host startup timed out'}
        if (!$shared.Probes -and ($shared.Server -or !$shared.Connect)) {
            $line='pwsh-completion-probe --p'
            $ast=[Management.Automation.Language.Parser]::ParseInput($line,[ref]$null,[ref]$null)
            $shared.Priming=$true
            try {
                $null=Get-CliInstall 'pwsh'
                $null=Complete-TrialArgument 'pwsh-completion-probe' $ast.EndBlock.Statements[0].PipelineElements[0] $line.Length '--p' @{Bridge='zsh'}
            } finally { $shared.Priming=$false }
        }
        foreach ($line in $Warmup) { $null=TabExpansion2 $line $line.Length }
    } catch {
        $shared.Error=$_.Exception.GetType().Name
        Close-SharedCompletion
        if ($Wait -or $Warmup) {throw}
    }
}
