# Command discovery

An opt-in command lookup accelerator for Windows x64 and PowerShell 7.6 in FullLanguage mode. Its C# assembly is compiled with the current PowerShell references using `Add-Type`. Build from the repository root with `mise exec -- just package-discovery` or run `.\Build.ps1` here. Use a fresh process when replacing a loaded DLL.

~~~powershell
.\Try-Shared.ps1
.\Try-Shared.ps1 -Status
.\Try-Shared.ps1 -Undo
.\Try-Shared.ps1 -Fuzzy -Predict
.\Try-Shared.ps1 -Undo
~~~

## Background startup

In a fresh session run `./Start-Discovery.ps1` to request fuzzy feedback and lookup acceleration. A valid shared cache attaches immediately. On a miss or a busy builder, native lookup stays active while a separate runspace builds or reuses the same files under the existing mutex. A PowerShell event rechecks the cache and attaches the hooks in the calling session. Changed inputs or a failed build can leave native lookup active. The worker never shares session hooks. Pass `-CacheDir` or opt into `-Predict` on the initial call.

Use `./Start-Discovery.ps1 -Wait` to finish pending work and inspect the active state. Use `./Start-Discovery.ps1 -Cancel` to cancel a pending build and `./Try-Shared.ps1 -Undo` to remove active hooks. For a synchronous cache check alone, `./Try-Shared.ps1 -CachedOnly -Fuzzy` returns no object on a miss or lock contention. Do not combine this with `-Refresh`.

| Mode | Behavior |
| --- | --- |
| Default | Index module exports, cache confirmed misses for up to ten minutes and reuse the index for up to twelve hours |
| `-Feedback` | Memoize eligible General Feedback queries while preserving native display and current-directory checks |
| `-Fuzzy` | Enable feedback and an ordered command index for supported distance-one queries, checking session aliases and functions live |
| `-Predict` | Also shortcut eligible first misses. Dynamic or undeclared module exports can be missed. With fuzzy mode, hyphenated names require a similar indexed export |

The feedback modes require a verified implementation of PowerShell's internal General Feedback method. Tested on 7.6.11. A different method body is rejected. Retry in base mode when unsupported. No existing command lookup hook is replaced. Use `-Undo` before changing options. Closing the shell also removes hooks.

Shells with compatible user, engine, culture and module settings share local files and a build mutex. Set `-CacheDir` to the same private writable directory to share across installations. The default is `cache` next to the script. Indexes can contain command names and local paths. Never commit or redistribute them. Changes to module roots invalidate the index. Windows Cloud Files entries are recognized by their [documented reparse tags](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-fscc/c8e77b37-3909-4fe6-a4ea-2b9d423b1ee4). Module enumeration may need to download files from your sync provider. If the inventory changes during initial discovery, the runner discards it and retries once. Persistent changes still prevent activation. Use `-Refresh` to rebuild. Removing hooks leaves the cache on disk.

`mise exec -- just test-discovery` runs disposable child processes for module autoload, cache corruption, concurrent readers, hook ownership, native feedback equivalence and ordered matching. Unverified engines test clean rejection of the feedback hooks.

### Handing off a prepared index

An in-process worker can call `DetachForTransfer()` on a ready fuzzy trial. This unregisters its hooks, drops runspace references and keeps the file watchers alive. Remove the worker's global trial reference without calling Undo. Pass the instance in the Discovery field of the table supplied to `Try-Shared.ps1 -Prepared $data -CachedOnly -Fuzzy` in the caller. The caller checks the cache path, identity, lifetime, module roots, environment, mode and existing hooks. Success removes the field. Dispose unclaimed instances on failure or cancellation. Other shells share the ordinary on-disk indexes.
