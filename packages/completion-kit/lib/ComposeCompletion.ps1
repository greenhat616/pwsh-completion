using namespace System.Management.Automation
using namespace System.IO

# Invoke only the CLI's Cobra completion endpoint. Never evaluate the command line.
function Complete-ComposeArgument([string[]]$before, [string]$word, [ref]$handled) {
    if ($PWD.Provider.Name -ne 'FileSystem') { return }
    $standalone = $before[0] -eq 'docker-compose'
    $offset = if ($standalone) { 1 } else { [array]::IndexOf($before,'compose') + 1 }
    if (!$standalone -and $offset -ne 2 -and $before[1] -notmatch '^-') { return }
    $app = $ExecutionContext.InvokeCommand.GetCommand("$($before[0]).exe",[CommandTypes]::Application)
    if (!$app) { return }
    $exe = $app.Source
    $start = 1
    if (!$standalone -and $offset -eq 2) {
        # Docker Desktop ships the standalone Compose CLI next to docker.exe.
        # Keep docker.exe when the user supplied Docker-wide flags such as --context.
        $compose = [Path]::Combine([Path]::GetDirectoryName($exe),'docker-compose.exe')
        if ([File]::Exists($compose)) { $exe = $compose; $start = 2 }
    }
    $prefix = ''
    $current = $word
    $previous = $before[-1]
    if ($word -cmatch '^(--[a-z-]+)=(.*)$') {
        $previous = $Matches[1]
        $prefix = "$previous="
        $current = $Matches[2]
    }
    # This Compose build exposes the --pull flag but not its value choices.
    if ($previous -ceq '--pull' -and $before -ccontains 'up' -and $before -cnotcontains '--') {
        $argsForCompose = @('docker-compose') + $before[$offset..($before.Length-1)] + @($word)
        $response = Get-SessionCompletion $argsForCompose
        if ($response.values.Count) {
            $handled.Value = $true
            foreach ($entry in $response.values) {
                [CompletionResult]::new((ConvertTo-TrialArgument $entry.value),$entry.value,'ParameterValue',($entry.description ?? 'Image pull policy'))
            }
            return
        }
    }
    if ($previous -cin '-f','--file','--env-file','--project-directory' -and $before -cnotcontains '--') {
        # logs -f means follow, whereas compose -f takes a YAML file.
        if ($previous -cne '-f' -or ($before -cnotcontains 'logs' -and $before -cnotcontains 'rm')) {
            $handled.Value = $true
            $extensions = if ($previous -in '-f','--file') { @('yml','yaml') }
            Complete-TrialPath $current ($previous -eq '--project-directory') $prefix $extensions
            return
        }
    }
    $serviceOption = $previous -cin '--scale','--attach','--no-attach','--exit-code-from'
    $end = $before.Length
    if ($serviceOption -and !$prefix) { $end-- }
    $info = New-CompletionProcessInfo
    $info.FileName = $exe
    $info.ArgumentList.Add('__complete')
    for ($i=$start; $i -lt $end; $i++) { $info.ArgumentList.Add($before[$i]) }
    if ($serviceOption) { $info.ArgumentList.Add($current) }
    else { $info.ArgumentList.Add($word) }
    try {
        $transport.ComposeRequests++
        $raw = Invoke-CompletionProcess $info
    } catch {
        $transport.Failures++
        $transport.LastError = 'Compose ' + $_.Exception.GetType().Name
        if ($_.Exception -is [TimeoutException]) { $handled.Value = $true; $script:skipFiles = $true }
        return
    }
    $lines = $raw.TrimEnd() -split '\r?\n'
    if ($lines[-1] -notmatch '^:(\d+)$') { return }
    $flags = [int]$Matches[1]
    if ($flags -band 1) { return }
    $handled.Value = $true
    $script:skipFiles = [bool]($flags -band 4)
    if ($flags -band 24) {
        $extensions = if (($flags -band 8) -and $lines.Count -gt 1) { $lines[0..($lines.Count-2)] }
        Complete-TrialPath $current ([bool]($flags -band 16)) $prefix $extensions
        return
    }
    if ($lines.Count -eq 1 -and !$flags) { $handled.Value = $false; return }

    # Compose may return already-selected services, even after exec/run's single service.
    $picked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $verb = ''
    for ($i=$offset; $i -lt $end; $i++) {
        $arg = $before[$i]
        if ($arg -cin '-f','--file','-p','--project-name','--env-file','--project-directory','--profile','--parallel','--ansi','--progress',
            '--pull','--scale','--attach','--no-attach','--exit-code-from','-t','--timeout','--wait-timeout','--since','--until','--tail',
            '-e','--env','-u','--user','-w','--workdir','--index','--entrypoint','--name','-v','--volume','--publish','--label') {
            if ($verb -ne 'logs' -or $arg -cne '-f') { $i++ }
            continue
        }
        if ($arg.StartsWith('-')) { continue }
        if (!$verb) { $verb = $arg; continue }
        $null = $picked.Add($arg)
    }
    if ($verb -in 'exec','run' -and $picked.Count) { $script:skipFiles = $true; return }
    for ($i=0; $i -lt $lines.Count-1; $i++) {
        $parts = $lines[$i].Split([char]9,2)
        $value = $parts[0]
        if (!$value -or $value.StartsWith('_activeHelp_') -or $value -match '[\x00-\x1f]') { continue }
        if (!$serviceOption -and $picked.Contains($value)) { continue }
        if ($serviceOption) {
            $value = $prefix + $value
            if ($previous -eq '--scale') { $value += '=' }
        }
        $tip = if ($parts[1]) { $parts[1] }
               elseif ($previous -eq '--profile') { 'Compose profile' }
               elseif ($verb) { 'Compose service' } else { 'Docker Compose' }
        [CompletionResult]::new((ConvertTo-TrialArgument $value),$value,'ParameterValue',$tip)
    }
}
