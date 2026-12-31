set windows-shell := ["pwsh.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "$ErrorActionPreference = 'Stop';"]

default:
    @just --list

# Build and check every package.
all: check build

fmt:
    go fmt ./...

fmt-check:
    @$files = @(gofmt -l packages/completion-host packages/zsh-lite/cmd); if ($LASTEXITCODE -or $files.Count) { throw "Run just fmt to format $files" }

vet: _target
    go vet -buildvcs=false ./...

test-host: _target
    go test -trimpath -buildvcs=false -count=1 ./packages/completion-host/...

test-lite: build-lite
    go test -trimpath -buildvcs=false -count=1 ./packages/zsh-lite/...
    ./packages/zsh-lite/Test-Lite.ps1

test-discovery: build-discovery
    ./packages/command-discovery/tests/Invoke-Tests.ps1

test-kit: build-kit
    ./packages/completion-kit/Test-Kit.ps1
    ./packages/completion-kit/Test-Quick.ps1

test: test-host test-lite test-kit test-discovery

check: fmt-check vet test

build-host: _target
    go build -trimpath -buildvcs=false -ldflags '-s -w' -o bin/pwsh-completion-host.exe ./packages/completion-host/cmd/pwsh-completion-host

build-lite: _target
    go build -trimpath -buildvcs=false -ldflags '-s -w' -o bin/zsh-lite.exe ./packages/zsh-lite/cmd/zsh-lite

build-discovery:
    ./packages/command-discovery/Build.ps1

build-kit:
    ./packages/completion-kit/Build-Startup.ps1

build: build-host build-lite build-discovery build-kit

# Produce independent ZIP archives from an explicit file list.
package-host: build-host
    ./scripts/Pack.ps1 completion-host

package-lite: build-lite
    ./scripts/Pack.ps1 zsh-lite

package-discovery: build-discovery
    ./scripts/Pack.ps1 command-discovery

package-kit: build-host build-kit
    ./scripts/Pack.ps1 completion-kit

package: package-host package-lite package-discovery package-kit

# Mirror GitHub Actions including tests on unpacked artifacts.
ci: all package
    ./scripts/Test-Packages.ps1

# Deploy only the host and adapters to the kit named by COMPLETION_KIT.
install: test-host build-host
    ./scripts/Kit.ps1 -Task Install

smoke: build-host
    ./scripts/Kit.ps1 -Task Smoke

shared:
    ./scripts/Test-Shared.ps1

compare:
    ./scripts/Compare-Zsh.ps1

bench:
    ./scripts/Kit.ps1 -Task Bench

_target:
    @if ((go env GOOS) -ne 'windows' -or (go env GOARCH) -ne 'amd64') { throw 'Windows x64 is required' }
