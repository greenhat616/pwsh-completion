using System;
using System.Collections;
using System.Management.Automation;
using System.Threading;
using System.Threading.Tasks;

namespace CompletionKit;

// The worker owns its runspace. Only completed data and an idle, exclusively
// owned pipe can cross back to the foreground. No script runs on its event loop.
public sealed class SessionPreparation : IDisposable
{
    readonly Task<Hashtable> task;
    readonly CancellationTokenSource cancel = new();
    int taken;
    public bool IsCompleted => task.IsCompleted;

    public SessionPreparation(string path, Hashtable options)
    {
        task = Task.Run(() => Prepare(path, options, cancel.Token));
    }

    static Hashtable Prepare(string path, Hashtable options, CancellationToken token)
    {
        var result = new Hashtable(StringComparer.OrdinalIgnoreCase);
        try
        {
            using var shell = PowerShell.Create();
            shell.AddCommand(path).AddParameter("Settings",options).AddParameter("Prepared",result);
            using var stop = token.Register(() => shell.Stop());
            token.ThrowIfCancellationRequested();
            shell.Invoke();
            token.ThrowIfCancellationRequested();
            if (shell.InvocationStateInfo.State != PSInvocationState.Completed || !result.ContainsKey("Finished"))
                throw new InvalidOperationException(shell.InvocationStateInfo.Reason?.Message ??
                    (shell.Streams.Error.Count > 0 ? shell.Streams.Error[0].ToString() : "Preparation did not finish"));
            return result;
        }
        catch { Release(result); throw; }
    }

    // The caller must check IsCompleted unless the user explicitly chose -Wait.
    public Hashtable Take()
    {
        if (Interlocked.Exchange(ref taken, 1) != 0) throw new ObjectDisposedException(nameof(SessionPreparation));
        try { return task.GetAwaiter().GetResult(); }
        finally { cancel.Dispose(); }
    }

    public static void Release(Hashtable data)
    {
        if (data == null) return;
        if (data["Connection"] is Hashtable connection)
            (connection["Stream"] as IDisposable)?.Dispose();
        (data["RulesDocument"] as IDisposable)?.Dispose();
        (data["Discovery"] as IDisposable)?.Dispose();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref taken, 1) != 0) return;
        // Stopping PowerShell and disposing its runspace can wait for a pipeline.
        // Never put that wait on the editor thread, including during reset.
        _ = Task.Run(async () => {
            try { cancel.Cancel(); } catch (AggregateException) { }
            try { Release(await task.ConfigureAwait(false)); }
            catch (Exception) when (task.IsCanceled || task.IsFaulted) { }
            finally { cancel.Dispose(); }
        });
    }
}
