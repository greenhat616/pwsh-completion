using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Security.Cryptography;
using System.Collections.Generic;
using System.Management.Automation;

namespace LocalDiscovery
{
    // The snapshot is shared data, never command definitions or executable paths.
    public sealed class Snapshot
    {
        public string Signature { get; set; }
        public string Generation { get; set; }
        public string[] Names { get; set; }
        public int Modules { get; set; }
        public long Created { get; set; }
    }

    public sealed partial class Trial : IDisposable
    {
        private CommandInvocationIntrinsics api;
        private bool transferable;
        private readonly string path, folder;
        private readonly Dictionary<string, long> roots = new(StringComparer.OrdinalIgnoreCase);
        private readonly List<FileSystemWatcher> watches = new();
        private static readonly StringComparer Ci = StringComparer.OrdinalIgnoreCase;
        private readonly HashSet<string> seen = new(Ci);
        private HashSet<string> names;
        // A positive hint only delegates to normal discovery. It never pins an executable.
        private readonly HashSet<string> ordinary = new(Ci);
        private Snapshot snapshot;
        private bool predict, attached, busy;
        private volatile bool dirty;
        public int LocalChecks { get; private set; }
        public int Hits { get; private set; }
        public int Writes { get; private set; }
        public int Predictions { get; private set; }
        public int Errors { get; private set; }
        public string Signature { get; private set; }
        public string IndexFile => Path.Combine(folder, "index.json");
        public string Key { get; }
        public string Generation => snapshot?.Generation;
        public int ModuleCount => snapshot?.Modules ?? 0;
        public int NameCount => names?.Count ?? 0;
        public bool Reused { get; private set; }
        public bool Stale => !Current();
        public bool Predict => predict;
        public int WatchCount => watches.Count;
        private static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
        private static long Now => DateTime.UtcNow.Ticks;
        private static readonly long Lifetime = TimeSpan.FromMinutes(10).Ticks;
        private static readonly long IndexLife = TimeSpan.FromHours(12).Ticks;
        private static string ModulePath => Environment.GetEnvironmentVariable("PSModulePath") ?? "";

        public Trial(CommandInvocationIntrinsics api, string cache, string environment)
        {
            this.api = api;
            path = ModulePath;
            Key = Hash("v1\n" + environment + "\n" + path);
            folder = Path.Combine(cache, Key);
            Directory.CreateDirectory(folder);
        }
        private void Watch(string dir)
        {
            if (watches.Count >= 64) throw new IOException("Too many module roots or junctions");
            var w = new FileSystemWatcher(dir) {
                IncludeSubdirectories = true,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName |
                    NotifyFilters.LastWrite | NotifyFilters.Size | NotifyFilters.Attributes
            };
            watches.Add(w);
            w.Changed += Invalidate;
            w.Created += Invalidate;
            w.Deleted += Invalidate;
            w.Renamed += Invalidate;
            w.Error += (s, e) => dirty = true;
            w.EnableRaisingEvents = true;
        }
        public string Invalidation { get; private set; }
        private void Invalidate(object sender, FileSystemEventArgs e) {
            Invalidation=e.ChangeType+" "+e.FullPath;
            dirty=true;
        }
        // Cloud Files entries have a reparse tag but no link target. Query the
        // entry itself with zero data access. Unknown tags retain the link checks.
        [StructLayout(LayoutKind.Sequential)]
        private struct AttributeTag { public uint Attributes, Tag; }

        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        private static extern SafeFileHandle CreateFileW(string path, uint access,
            FileShare share, IntPtr security, FileMode mode, uint flags, IntPtr template);

        [DllImport("kernel32.dll")]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file,
            int infoClass, out AttributeTag info, uint size);

        // MS-FSCC 2.1.2.1 defines IO_REPARSE_TAG_CLOUD and variants 1 through F.
        private static bool CloudTag(uint tag) => (tag & 0xffff0fffu) == 0x9000001au;

        private static bool RequiresLinkCheck(FileSystemInfo entry)
        {
            if ((entry.Attributes & FileAttributes.ReparsePoint) == 0) return false;
            const uint openReparsePoint = 0x00200000, backupSemantics = 0x02000000;
            const int fileAttributeTagInfo = 9;
            using var handle = CreateFileW(entry.FullName, 0, FileShare.ReadWrite | FileShare.Delete,
                IntPtr.Zero, FileMode.Open, openReparsePoint | backupSemantics, IntPtr.Zero);
            return handle.IsInvalid || !GetFileInformationByHandleEx(handle, fileAttributeTagInfo,
                out var info, (uint)Marshal.SizeOf<AttributeTag>()) || !CloudTag(info.Tag);
        }

        private static long Stamp(string p) => Directory.GetLastWriteTimeUtc(p).Ticks;
        private void Scan(DirectoryInfo dir, StringBuilder b, int depth, bool watch)
        {
            if (depth > 48 || seen.Count > 25000 || b.Length > 16000000)
                throw new IOException("Module tree exceeds trial limits");
            if (RequiresLinkCheck(dir)) {
                var target = dir.ResolveLinkTarget(true) as DirectoryInfo;
                if (target == null || target.FullName.StartsWith(@"\\"))
                    throw new IOException("Unsupported link in module tree");
                b.Append("link:").AppendLine(target.FullName);
                dir = target;
                watch = true;
            }
            if (!seen.Add(dir.FullName)) return;
            if (watch) Watch(dir.FullName);
            foreach (var f in dir.EnumerateFileSystemInfos().OrderBy(f => f.Name, Ci)) {
                b.Append(f.FullName).Append('|').Append(f.LastWriteTimeUtc.Ticks).Append('|');
                if (f is DirectoryInfo d) Scan(d,b,depth+1,false);
                else {
                    if (RequiresLinkCheck(f))
                        throw new IOException("Unsupported module file link");
                    b.Append(((FileInfo)f).Length);
                }
                b.AppendLine();
            }
        }
        public void Inspect()
        {
            var b = new StringBuilder();
            foreach(var p in path.Split(';',StringSplitOptions.RemoveEmptyEntries)) {
                if (!Path.IsPathFullyQualified(p) || p.StartsWith(@"\\") || p.Contains('%'))
                    throw new IOException("Only absolute local PSModulePath entries are supported.");
                var dir = new DirectoryInfo(p);
                roots[dir.FullName] = Stamp(dir.FullName);
                b.AppendLine(dir.FullName).AppendLine(roots[dir.FullName].ToString());
                if(dir.Exists) Scan(dir,b,0,true);
            }
            Signature = Hash(b.ToString());
        }
        private bool Current()
        {
            if (dirty || path != ModulePath || (snapshot != null && (Now < snapshot.Created || Now - snapshot.Created > IndexLife))) return false;
            foreach(var root in roots) if(Stamp(root.Key) != root.Value) { dirty = true; return false; }
            return !dirty;
        }
        private static void Publish(string file, string text)
        {
            string temp = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try {
                File.WriteAllText(temp,text);
                File.Move(temp,file,true);
            } finally { if(File.Exists(temp)) File.Delete(temp); }
        }
        public bool ReadIndex()
        {
            if (!File.Exists(IndexFile) || new FileInfo(IndexFile).Length>16000000) return false;
            try {
                var s = System.Text.Json.JsonSerializer.Deserialize<Snapshot>(File.ReadAllText(IndexFile));
                if(s == null || s.Signature != Signature || s.Names == null || s.Names.Length == 0 ||
                   !Guid.TryParseExact(s.Generation,"N",out _) || Now < s.Created || Now-s.Created > IndexLife) return false;
                snapshot=s;
                names=new HashSet<string>(s.Names,Ci);
                Reused=true;
                return true;
            } catch (System.Text.Json.JsonException) { return false; }
        }
        public void Build(string[] exports,int modules)
        {
            if(exports.Length==0 || !Current()) throw new IOException("Empty or changed module inventory. Retry in a stable session. "+Invalidation);
            names=new HashSet<string>(exports,Ci);
            snapshot=new Snapshot { Signature=Signature, Created=Now, Generation=Guid.NewGuid().ToString("N"),
                Names=names.OrderBy(n=>n,Ci).ToArray(), Modules=modules };
            Publish(IndexFile,System.Text.Json.JsonSerializer.Serialize(snapshot));
        }
        // No cached result can supply a command. Only native lookup is allowed to resolve one.
        private bool Eligible(string n)
        {
            if (dirty || string.IsNullOrEmpty(n) || n.Length>96 || !char.IsAsciiLetter(n[0])) return false;
            foreach(char c in n) if(!char.IsAsciiLetterOrDigit(c) && c!='-' && c!='_') return false;
            return !names.Contains(n) && (n.Contains('-') || !names.Contains("Get-"+n));
        }
        private bool Live(string n)
        {
            // GetCommands iterates the engine's ordinary search, without the module auto-discovery pass.
            foreach (var result in api.GetCommands(n,CommandTypes.All,false)) return true;
            return false;
        }
        private string Slot(string n,out string key)
        {
            key=Hash(snapshot.Generation + "|" + n.ToUpperInvariant());
            return Path.Combine(folder, key.Substring(0,2)+".miss");
        }
        private bool Cached(string n)
        {
            string file=Slot(n,out string key);
            if(!File.Exists(file) || new FileInfo(file).Length>128) return false;
            var v=File.ReadAllText(file).Split('|');
            return v.Length==2 && v[0]==key && long.TryParse(v[1],out long then) && Now>=then && Now-then < Lifetime;
        }
        private void Remember(string n)
        {
            string file=Slot(n,out string key);
            Publish(file,key+"|"+Now.ToString());
            Writes++;
        }
        private void Before(object sender, CommandLookupEventArgs e)
        {
            if(FeedbackEnabled && !busy && attached) Probe(e.CommandName);
            if (busy || !attached || e.StopSearch || e.Command!=null || !Eligible(e.CommandName)) return;
            busy=true;
            try {
                if(ordinary.Contains(e.CommandName)) return;
                if(api.CommandNotFoundAction != AfterMiss || api.PreCommandLookupAction != Before ||
                   !OwnPost) return;
                string n=e.CommandName;
                bool hit=Cached(n);
                bool first=predict && (!n.Contains('-') || NearExport(n));
                if(!hit && !first) return;
                LocalChecks++;
                if(!Current()) return;
                if(Live(n) || (!n.Contains('-') && Live("Get-"+n))) {
                    if(ordinary.Count<512) ordinary.Add(n);
                    return;
                }
                if(dirty) return;
                // StopSearch with no CommandInfo retains the engine's CommandNotFoundException.
                // Never record an inferred miss as a native-confirmed shared miss.
                if(hit) Hits++; else Predictions++;
                e.StopSearch=true;
            } catch { Errors++; }
            finally { busy=false; }
        }
        private void AfterMiss(object sender, CommandLookupEventArgs e)
        {
            if (!attached || busy || e.Command!=null || !Eligible(e.CommandName)) return;
            busy=true;
            try {
                if(api.CommandNotFoundAction==AfterMiss && api.PreCommandLookupAction==Before &&
                    OwnPost && Current()) {
                    ordinary.Remove(e.CommandName);
                    Remember(e.CommandName);
                }
            } catch { Errors++; }
            finally { busy=false; }
        }
        public void Enable(bool predict,bool feedback=false)
        {
            if(api.CommandNotFoundAction!=null || api.PreCommandLookupAction!=null || api.PostCommandLookupAction!=null)
                throw new InvalidOperationException("Existing lookup hook. Native behavior left intact.");
            if(snapshot==null || !Current()) throw new IOException("Stale snapshot, retry.");
            this.predict=predict;
            attached=true;
            if(feedback) EnableFeedback();
            api.CommandNotFoundAction=AfterMiss;
            api.PreCommandLookupAction=Before;
        }
        // Only transfer a fully built inventory. The worker must release all
        // session references before its runspace closes. Watchers stay live.
        public void DetachForTransfer()
        {
            if (!attached || busy || !FeedbackEnabled || inventory == null)
                throw new InvalidOperationException("Expected an idle fuzzy index.");
            Unhook();
            seen.Clear();
            ordinary.Clear();
            owner = null;
            pending = null;
            api = null;
            transferable = true;
        }

        public bool TryAttach(CommandInvocationIntrinsics caller, SessionState session,
                              string cache, string environment, bool predict)
        {
            if (!transferable || this.predict != predict || !Current() || !InDate(inventory) ||
                session.LanguageMode != PSLanguageMode.FullLanguage ||
                !Ci.Equals(Path.Combine(cache, Key), folder) ||
                Key != Hash("v1\n" + environment + "\n" + ModulePath)) return false;
            transferable = false;
            api = caller;
            if (Scope(session) != inventory.Signature) { api = null; return false; }
            try { Enable(predict, true); return true; }
            catch { Dispose(); throw; }
        }

        private void Unhook()
        {
            if(attached) {
                attached=false;
                DisableFeedback();
                api.PreCommandLookupAction-=Before;
                api.CommandNotFoundAction-=AfterMiss;
            }
        }
        public void Dispose()
        {
            transferable = false;
            Unhook();
            foreach(var w in watches) w.Dispose();
            watches.Clear();
        }
    }
}
