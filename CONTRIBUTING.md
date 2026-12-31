# Contributing

## Project boundaries

Keep independently usable source under `packages/<project>` with its README and tests. Go projects share the root module. Keep host internals inside the host tree. The kit consumes the host executable and adapters at packaging time. Changes that affect both must pass both sets of tests. The other projects have no runtime dependency on the host.

Add a named recipe to `justfile`, an explicit allowlist to `scripts/Pack.ps1`, an unpacked smoke test and the exact artifact name to the workflow for each new distributable. Use synthetic fixtures. Keep third-party downloads, copied rule libraries, caches, benchmarks and machine-specific reports outside Git. Do not publish archives generated from local data.

## Local checks

Use Windows x64 and follow the [project setup](README.md#build-on-windows). Run `mise exec -- just ci` before opening a pull request. To apply Go formatting, run `mise exec -- just fmt`. GitHub Actions installs the locked toolchain and runs the same CI recipe on Windows.

Keep build and test commands in `justfile`. The recipes use PowerShell without loading user profiles. Put kit-specific operations in `scripts/Kit.ps1` and keep `Build.ps1` as a compatibility adapter. Preserve LF endings in the embedded Zsh files.

For changes to the widget or process lifecycle, run the [integration checks](README.md#integration-checks) with a trusted local runtime. Test both the private stream and shared named pipe. Use `just shared` to verify Zsh and Carapace reuse across independent terminals. Record the OS, Go and PowerShell versions, cold and warm times, and any fallback or cache hits. Keep binaries, local installation paths, shell history and private completion data out of commits.

## Toolchain changes

- Update the exact Go or Just version in `mise.toml`. The version in `go.mod` is the Go language baseline.
- Review the modified config before trusting it. Regenerate the Windows lockfile, review the changes to URLs and checksums, and verify the build.

~~~powershell
mise trust
mise lock --platform windows-x64
mise install --locked
mise exec -- just ci
~~~

Commit `mise.toml` and `mise.lock` together for version bumps. If updating the CI version of mise itself, update the version in the README and the workflow, verify the Windows x64 archive SHA256 against the upstream release, and test lockfile compatibility. Changes to protocol fields or behavior should include tests and updates to [the protocol](docs/protocol.md).

Discovery tests use the PowerShell installation's modules, Windows system tools and disposable fixtures. This isolates the module watchers from unrelated servicing of the runner's Windows PowerShell modules. The suite still mutates test module files and search paths to verify invalidation. To include the local machine's full search paths, set `$env:PWSH_COMPLETION_TEST_ENVIRONMENT = 'live'` in a disposable shell before running `mise exec -- just test-discovery`.
