using namespace System.IO
using namespace System.IO.Pipes

# Private adapter, dot-sourced in the completion kit module.
$shared = @{ Stream=$null; Reader=$null; Writer=$null; Hello=$null; Connect=$null; Server=0
    Key=''; Identity=''; Joins=0; NewHosts=0; ZleUs=0L; HostUs=0L; Environment=''; Error='' }

function Close-SharedCompletion {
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

function Start-SharedCompletion([string]$command='', [string]$plugin='') {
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
        $proc=[Diagnostics.Process]::Start($info)
        $proc.Dispose()
        $shared.NewHosts++
        $shared.Connect=$pipe.ConnectAsync(5000)
    }
    $transport.ZshStarts++
}

function Confirm-SharedConnection([int]$wait) {
    if ($shared.Server) { return $true }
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

function Invoke-SharedCompletion([string[]]$words,[string]$plugin,[switch]$Carapace,[string]$ProviderBridge) {
    Start-SharedCompletion $words[0] $plugin
    if (!(Confirm-SharedConnection $timeoutMs)) {throw [TimeoutException]::new('Shared host startup timed out')}
    $id=++$transport.Serial
    $message=@{id=$id;args=$words;cwd=$PWD.ProviderPath}
    if ($Carapace) { $message.provider='carapace'; $message.bridge=$ProviderBridge }
    $request=$message | ConvertTo-Json -Depth 3 -Compress
    $shared.Writer.WriteLine($request)
    $read=$shared.Reader.ReadLineAsync()
    if (!$read.Wait($timeoutMs)) {throw [TimeoutException]::new('Shared completion timed out')}
    if (!$read.Result) {throw [EndOfStreamException]::new('Shared host closed the pipe')}
    $reply=$read.Result | ConvertFrom-Json -ErrorAction Stop
    if ($reply.id -ne $id -or $reply.error -or $reply.version -ne 'zsh-host/1'){throw 'Unexpected shared host response'}
    $shared.HostUs=$reply.hostUs
    $shared.ZleUs=$reply.zleUs
    if ($Carapace) {
        if (!$reply.payload.version) {throw 'Missing MCP payload'}
        $shared.WorkerPID=$reply.workerPid
        $shared.McpRequests++
        return $reply.payload
    }
    if ($shared.Priming) { $shared.Probes++ } else { $transport.ZshRequests++ }
    $reply
}

Set-Item Function:global:Start-CompletionKit -Value {
    param([switch]$Wait,[string[]]$Warmup)
    if ($mode -ne 'Shared' -or $PWD.Provider.Name -ne 'FileSystem' -or
        !(Test-Path -LiteralPath $zshHostPath -PathType Leaf) -or !(Test-TrialZshRuntime)) {return}
    try {
        Start-SharedCompletion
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
