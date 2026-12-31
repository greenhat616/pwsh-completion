# Native sources only. Plugin text and candidate text never become script blocks.
$script:providers=@{}
$script:commandCache=@{}
function Register-ZshLiteProvider {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.+-]*$')][string]$CommandName,
          [Parameter(Mandatory)][ValidatePattern('^[-A-Za-z0-9_]+$')][string]$Name,
          [Parameter(Mandatory)][scriptblock]$ScriptBlock)
    $script:providers["$CommandName/$Name"]=$ScriptBlock
}
function Read-LiteLines([string]$path) {
    $f=[IO.FileInfo]::new($path)
    if (!$f.Exists -or $f.Length -gt 2MB -or $f.LinkTarget) {return}
    [IO.File]::ReadLines($f.FullName)
}
function Find-LiteProject([string[]]$files,[string]$start) {
    if ($PWD.Provider.Name -ne 'FileSystem') {return}
    $dir=[IO.DirectoryInfo]::new($start)
    while ($dir) {
        foreach ($file in $files) {
            $path=[IO.Path]::Combine($dir.FullName,$file)
            if ([IO.File]::Exists($path) -or ($file -eq '.git' -and [IO.Directory]::Exists($path))) {return $path}
        }
        $dir=$dir.Parent
    }
}
function Get-LiteRefs($kind,$context) {
    $git=Find-LiteProject '.git' $context.Directory
    if (!$git) {return}
    if ([IO.File]::Exists($git)) {
        $header=Read-LiteLines $git | Select-Object -First 1
        if ($header -notmatch '^gitdir:\s*(.+)$') {return}
        $git=[IO.Path]::GetFullPath($Matches[1],[IO.Path]::GetDirectoryName($git))
        if ($git.StartsWith('\\')) {return}
        $common=Read-LiteLines "$git/commondir" | Select-Object -First 1
        if ($common) {$git=[IO.Path]::GetFullPath($common,$git)}
    }
    if ($git.StartsWith('\\')) {return}
    $wanted=switch ($kind) {
        'git-heads' {'heads'}
        'git-tags' {'tags'}
        'git-refs' {'heads';'tags';'remotes'}
        default {'remotes'}
    }
    $options=[IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories=$true
    $options.AttributesToSkip=[IO.FileAttributes]::ReparsePoint
    $options.MaxRecursionDepth=16
    $refs=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($type in $wanted) {
        $dir=[IO.Path]::Combine($git,'refs',$type)
        if (![IO.Directory]::Exists($dir)) {continue}
        foreach ($p in [IO.Directory]::EnumerateFiles($dir,'*',$options)) {
            if ($p.EndsWith('.lock')) {continue}
            $null=$refs.Add($type+'/'+$p.Substring($dir.Length+1).Replace('\','/'))
            if ($refs.Count -ge 10000) {break}
        }
    }
    foreach ($line in (Read-LiteLines "$git/packed-refs")) {
        if ($line -cmatch '^[0-9a-f]{40,64} refs/(heads|tags|remotes)/(\S+)$' -and $Matches[1] -cin $wanted) {
            $null=$refs.Add($Matches[1]+'/'+$Matches[2])
        }
    }
    foreach ($entry in $refs) {
        $name=$entry.Split('/',2)[1]
        if ($kind -eq 'git-remotes') {$name.Split('/')[0]}
        elseif ($kind -eq 'git-remote-short') {$name.Split('/',2)[1]}
        else {$name}
    }
}
function Get-LiteSource([string]$kind,$spec,$context,[string]$prefix) {
    switch -Wildcard ($kind) {
        'git-*' { Get-LiteRefs $kind $context }
        'make-targets' {
            # Do not invoke make or evaluate includes and substitutions.
            foreach ($name in 'GNUmakefile','makefile','Makefile') {
                $path=[IO.Path]::Combine($context.Directory,$name)
                if (![IO.File]::Exists($path)) {continue}
                foreach($s in (Read-LiteLines $path)){
                    if ($s -cmatch '^([A-Za-z0-9_+./-]+(?: +[A-Za-z0-9_+./-]+)*)\s*:(?!=)' -and !$s.StartsWith('.')) {
                        $Matches[1] -split ' +'
                    }
                }
                break
            }
        }
        'npm-scripts' {
            $path=Find-LiteProject 'package.json' $context.Directory
            if ($path -and ([IO.FileInfo]::new($path)).Length -le 2MB) {
                $obj=[IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -Depth 64 -ErrorAction Stop
                if($obj.scripts -is [Collections.IDictionary]){$obj.scripts.psbase.Keys}
            }
        }
        'environment' {[Environment]::GetEnvironmentVariables().Keys}
        'users' {
            [Environment]::UserName
            if ($env:USERPROFILE) {
                $homeParent=[IO.Directory]::GetParent($env:USERPROFILE)
                if ($homeParent) {foreach ($f in $homeParent.EnumerateDirectories()) {if (!$f.LinkTarget){$f.Name}}}
            }
        }
        'groups' {
            $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
            try {foreach($g in $identity.Groups) {
                try {$g.Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]} catch {}
            }} finally {$identity.Dispose()}
        }
        'pids' { foreach($p in [Diagnostics.Process]::GetProcesses()) {try {[string]$p.Id} finally {$p.Dispose()}} }
        'processes' {foreach($p in [Diagnostics.Process]::GetProcesses()){try {$p.ProcessName}catch{}finally{$p.Dispose()}}}
        'interfaces' {foreach($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {$n.Name}}
        'addresses' {foreach($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            foreach($addr in $n.GetIPProperties().UnicastAddresses){$addr.Address.ToString()}
        }}
        'hosts' {
            $userPrefix=''
            if ($prefix -match '^([^@\s]+@)') {$userPrefix=$Matches[1]}
            $userPrefix+'localhost'
            $userPrefix+[Environment]::MachineName
            foreach($line in (Read-LiteLines "$HOME/.ssh/config")) {
                if($line -match '^\s*Host\s+(.+)$') {
                    foreach($hostName in ($Matches[1].Split('#')[0] -split '\s+')){
                        if ($hostName -match '^[A-Za-z0-9_.-]+$') {$userPrefix+$hostName}
                    }
                }
            }
            foreach($line in (Read-LiteLines "$env:SystemRoot/System32/drivers/etc/hosts")) {
                $names=$line.Split('#')[0].Trim() -split '\s+'
                for($i=1;$i -lt $names.Count;$i++) {$userPrefix+$names[$i]}
            }
        }
        'signals' {'HUP','INT','QUIT','ILL','ABRT','FPE','KILL','SEGV','PIPE','ALRM','TERM','STOP','CONT'}
        'filesystems' {foreach($drive in [IO.DriveInfo]::GetDrives()){if($drive.DriveType -eq 'Fixed' -and $drive.IsReady){$drive.DriveFormat}}}
        'cultures' {[Globalization.CultureInfo]::GetCultures([Globalization.CultureTypes]::AllCultures).Name}
        'zones' {[TimeZoneInfo]::GetSystemTimeZones().Id}
        'ports' {
            foreach($line in (Read-LiteLines "$env:SystemRoot/System32/drivers/etc/services")){
                if($line -match '^\S+\s+(\d+)/tcp'){$Matches[1]}
            }
        }
        'services' {foreach($line in (Read-LiteLines "$env:SystemRoot/System32/drivers/etc/services")) {
            if ($line -match '^([a-z0-9._-]+)\s+\d+/') {$Matches[1]}
        }}
        'commands' {
            if ($script:commandCache.path -cne $env:PATH -or $script:commandCache.until -lt [Environment]::TickCount64) {
                $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach($folder in $env:PATH.Split(';')){
                    if ($folder -notmatch '^[a-z]:\\' -or ![IO.Directory]::Exists($folder)) {continue}
                    try{
                        foreach($file in [IO.Directory]::EnumerateFiles($folder,'*.exe')){
                            $null=$names.Add([IO.Path]::GetFileNameWithoutExtension($file))
                        }
                    }catch{}
                }
                $script:commandCache=@{path=$env:PATH;until=[Environment]::TickCount64+15000;names=$names}
            }
            $script:commandCache.names
        }
        'functions' {(Get-ChildItem Function:).Name}
        'aliases' {(Get-Alias).Name}
        'hook' {
            $callback=$script:providers["$($context.Command)/$($spec.provider)"]
            if($callback){& $callback $context}
        }
    }
}
