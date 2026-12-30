# Protocol zsh-host/1

## Startup

Run `pwsh-completion-host.exe <absolute-path-to-zsh.exe>` with redirected stdin and stdout. The host expects the private MSYS2 layout used by the PowerShell kit.

~~~text
<root>/
  usr/bin/                    zsh.exe and matching MSYS2 DLLs
  usr/lib/zsh/                ZLE, zpty, complete, datetime and zutil modules
  usr/share/zsh/functions/    completion functions
  config/carapace/bridge/zsh/
    .zcompdump_capture        trusted compinit dump
    .zshrc                    private registration script
  tmp/                        writable temporary directory
~~~

The client prepends `usr\bin` to the child PATH and sets TERM to xterm-256color. For a trusted external plugin, the client supplies PWSH_COMP_NAME and PWSH_COMP_FILE using an MSYS2-visible file path. Leave both empty for built-in completions. In stdio mode the client sets the working directory and restarts the host if it changes. In shared mode the server sets Zsh-specific environment variables on the Zsh child only.

## Request and reply

One UTF-8 JSON object per line. Send requests in order, with one outstanding request per connection. An integer ID is echoed in the reply. The last argument is the token at the cursor. A final empty string represents a trailing space.

~~~json
{"id":1,"args":["base64","--de"]}
~~~

~~~json
{"id":1,"version":"zsh-host/1","values":[{"value":"--decode","description":"decode input from base64"}]}
~~~

The description is optional. No matches produce an empty array. Invalid tokens produce an error for that ID and the client may send another request. A malformed JSON record, a broken backend stream or an I/O error ends the session. Diagnostics use stderr.

## Shared mode

Start `pwsh-completion-host.exe --serve KEY <absolute-zsh.exe> <absolute-carapace.exe>`. KEY consists of 64 uppercase hexadecimal characters. Connect to `\\.\pipe\pwsh-completion-v2-KEY`. Wait for the server greeting `{"pid":123,"protocol":2}` before sending requests. All shared requests include an absolute drive-qualified directory.

~~~json
{"id":1,"cwd":"C:\\work","args":["base64","--de"]}
{"id":2,"cwd":"C:\\work","provider":"carapace","args":["go","help","ver"]}
~~~

Zsh replies add optional `hostUs` and `zleUs`. The first measures backend time including lock contention and directory changes. The second measures the ZLE complete-word widget with the capture hook. Neither measures the terminal render or PowerShell processing. Carapace requests accept an optional bridge and preserve the argument array as data. They return `workerPid`, `hostUs` and the original export JSON under `payload`. The server only invokes the MCP complete_command tool. The client must treat an error or a broken connection as a failed query.

## Zsh limits

- A command plus at least one argument is required. Only the last argument may be empty.
- The command starts with an ASCII letter or digit and may contain letters, digits, periods, underscores, plus signs and hyphens.
- Tokens accept Unicode letters and numbers and the punctuation `_+./:@,=%-`. Whitespace within an argument, terminal controls and shell expressions are rejected.
- The joined command line is limited to 2048 UTF-8 bytes. Each protocol record must fit Go's default line scanner buffer.
- At most 1000 distinct, prefix-matching values are returned. The backend drains the end marker even when the limit is reached.

The embedded driver uses a separate private line protocol. READY marks initialization, ITEM carries a value and optional description separated by tabs, and END terminates a result set.
