# Tasks use the same non-interactive PowerShell shell locally and on CI.
set windows-shell := ["pwsh.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command"]

# Show available tasks.
default:
    @just --list

# Check and compile without installing anything.
all: check build

# Apply Go formatting.
fmt:
    go fmt ./...

# Reject unformatted sources without modifying them.
fmt-check:
    @$files = @(gofmt -l cmd internal); if ($LASTEXITCODE -or $files.Count) { throw "Run just fmt to format $files" }

# Run static analysis.
vet: _target
    go vet -buildvcs=false ./...

# Run all unit tests once.
test: _target
    go test -trimpath -buildvcs=false -count=1 ./...

# Check formatting, static analysis and tests.
check: fmt-check vet test

# Build the Windows x64 host.
build: _target
    go build -trimpath -buildvcs=false -ldflags '-s -w' -o bin/pwsh-completion-host.exe ./cmd/pwsh-completion-host
    @Get-FileHash -LiteralPath ./bin/pwsh-completion-host.exe

# Mirror the full Windows CI workflow.
ci: all
    @$files = Get-ChildItem -Path ./scripts/*.ps1,./powershell/*.ps1; foreach ($file in $files) { $errors = $null; $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors); if ($errors) { throw "$file $errors" } }
    @$PSNativeCommandUseErrorActionPreference = $false; & ./bin/pwsh-completion-host.exe zsh.exe 2>$null; if ($LASTEXITCODE -ne 1) { throw "Expected the host to reject a relative runtime path" }; exit 0

# Check, build and deploy to the kit named by COMPLETION_KIT.
install: all
    ./scripts/Kit.ps1 -Task Install

# Exercise two requests in one Zsh session with the local build.
smoke: build
    ./scripts/Kit.ps1 -Task Smoke

# Exercise two independent PowerShell clients against the installed kit.
shared:
    ./scripts/Test-Shared.ps1

# Compare an independent ZLE session with real, indexed and alias-assisted queries.
compare:
    ./scripts/Compare-Zsh.ps1

# Compare Direct and Shared using fresh PowerShell processes.
bench:
    ./scripts/Kit.ps1 -Task Bench

_target:
    @if ((go env GOOS) -ne 'windows' -or (go env GOARCH) -ne 'amd64') { throw 'Windows x64 is required' }
