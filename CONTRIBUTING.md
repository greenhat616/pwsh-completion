# Contributing

Use a Windows x64 checkout with Go 1.24+ and PowerShell 7.2+. Run `.\Build.ps1` or `make` before opening a pull request. Use `make fmt` to apply Go formatting. GitHub Actions runs the same PowerShell build on Windows and checks that a relative runtime path is rejected.

Keep changes focused and describe the observable behavior. Update the protocol documentation and tests together if the request or response schema changes. Preserve LF endings in the embedded Zsh scripts.

For changes to the widget or process lifecycle, run the [integration checks](README.md#integration-checks) with a trusted local runtime. Record the host OS, Go and PowerShell versions, cold and warm times, and whether fallback or cache hits occurred. Do not commit generated binaries, local installation paths, shell history or private completion data.
