# Architecture and lifecycle

Each PowerShell session owns its helper process. A session processes one completion at a time.

~~~text
PowerShell client
    |  newline-delimited JSON over anonymous pipes
cmd/pwsh-completion-host
    |-- internal/host       request validation and JSON replies
    |-- internal/zsh        private process, completion collection, Windows job
           |-- session.zsh  zpty driver
           |-- widget.zsh   ZLE widget and compadd hook
                    |
              Zsh completion functions
~~~

## Responsibilities

The command accepts one absolute path to zsh.exe. It connects the transport to the Zsh backend and reports startup failures on stderr. The transport validates each argument before it can reach the interactive channel. The backend owns all process handles and embedded scripts. Internal packages keep the integration surface limited to the [wire protocol](protocol.md).

The caller selects the completion provider. Ordinary PowerShell and Carapace completions do not need this process. Carapace MCP and the host use independent pipes. The host reads no editor history and stores no result cache. The PowerShell client may cache short-lived results.

## Lifecycle

1. The client checks the runtime layout, sets the working directory and environment, and launches the host with redirected input and output.
2. The host joins a Windows job with kill-on-close semantics before spawning Zsh. If the job cannot be established, startup fails.
3. The driver starts an interactive shell on a private pseudo-terminal. The widget loads the private completion dump, sources the kit's bridge file and signals readiness.
4. For each valid query, the driver clears the previous line, types the validated text and requests completion with Tab. The adapter captures candidate text and descriptions. The backend filters, deduplicates and sorts candidates before the transport replies.
5. The client closes stdin to stop the host. If Zsh does not exit after one second, the host stops it. The job closes when the host exits, including abnormal exits. The client owns the request deadline and must discard the session on timeout or a broken stream.

The caller replaces the host when the working directory, environment or selected plugin changes. Windows x64 is the supported target because the current job information layout is specific to that ABI.

## Scope and trust

A completion function can execute other programs and access project data. Treat the runtime and plugins as executable code. Plain argument filtering reduces unintended terminal input but does not sandbox a plugin. Zsh plugins that need personal startup files, a full interactive framework, or quoted arguments may produce incomplete results.

See [Go module layout](https://go.dev/doc/modules/layout), [Zsh completion functions](https://zsh.sourceforge.io/Doc/Release/Completion-System.html) and [Windows jobs](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects).
