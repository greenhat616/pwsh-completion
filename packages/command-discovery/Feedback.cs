using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace LocalDiscovery
{
    public sealed class FeedbackRecord
    {
        public long Created { get; set; }
        public string Key { get; set; }
        public string[] Names { get; set; }
        public string Checksum { get; set; }
    }

    public sealed partial class Trial
    {
        public bool FeedbackEnabled { get; private set; }
        public int FeedbackHits { get; private set; }
        public int FeedbackQueries { get; private set; }
        public int FeedbackWrites { get; private set; }
        public int FeedbackErrors { get; private set; }
        private Runspace owner;
        private static readonly ConditionalWeakTable<Runspace,Trial> owners = new();
        private const string ProviderType = "System.Management.Automation.Subsystem.Feedback.GeneralCommandErrorFeedback";
        private const string QueryHash = "59A09156EE8A055D65735EFF5E4554E274E0B7DC8FE8274C2A1ECA1AB38DB124";
        private static readonly long FeedbackLife = TimeSpan.FromMinutes(5).Ticks;

        internal static Trial Find() => Runspace.DefaultRunspace is Runspace r &&
            owners.TryGetValue(r,out var t) && t.attached && t.FeedbackEnabled ? t : null;
        private bool OwnPost => FeedbackEnabled ? api.PostCommandLookupAction==OnResolved : api.PostCommandLookupAction==null;
        private void EnableFeedback()
        {
            // This interception point is specific to the locally tested version of General Feedback.
            var method=typeof(PSObject).Assembly.GetType(ProviderType)?.GetMethod("GetFeedback");
            var il=method?.GetMethodBody()?.GetILAsByteArray();
            if(il==null || Convert.ToHexString(SHA256.HashData(il))!=QueryHash)
                throw new NotSupportedException("Unverified General Feedback version. Retry without -Feedback.");
            owner=Runspace.DefaultRunspace ?? throw new InvalidOperationException("Missing default runspace");
            owners.Add(owner,this);
            FeedbackEnabled=true;
            api.PostCommandLookupAction=OnResolved;
        }
        private void DisableFeedback()
        {
            if(!FeedbackEnabled) return;
            api.PostCommandLookupAction-=OnResolved;
            owners.Remove(owner);
            FeedbackEnabled=false;
        }
        private static bool IsGeneralQuery()
        {
            // An unrelated Get-Command, even one using the same parameters, must stay native.
            var trace=new StackTrace(false);
            for(int i=0;i<trace.FrameCount;i++){
                var m=trace.GetFrame(i)?.GetMethod();
                if(m?.DeclaringType==typeof(PowerShell) && m.Name=="Invoke"){
                    var caller=trace.GetFrame(i+1)?.GetMethod();
                    if(caller?.DeclaringType==typeof(PowerShell)) continue;
                    return caller?.Name=="GetFeedback" && caller.DeclaringType?.FullName==ProviderType &&
                        caller.DeclaringType.Assembly==typeof(PSObject).Assembly;
                }
            }
            return false;
        }
        // Interactive hosts run GetFeedback on the input thread and its PowerShell pipeline
        // on a worker. Match the preceding current-directory probe and verify the pipeline.
        private string pending;
        private long pendingTick;
        private void Probe(string name)
        {
            if(name=="Get-Command") return;
            Interlocked.Exchange(ref pending,null);
            if(!name.StartsWith(@".\",StringComparison.Ordinal) || !Simple(name.Substring(2))) return;
            try {
                foreach(var f in new StackTrace(false).GetFrames()){
                    var m=f.GetMethod();
                    if(m?.Name=="GetFeedback" && m.DeclaringType?.FullName==ProviderType &&
                        m.DeclaringType.Assembly==typeof(PSObject).Assembly) {
                        pendingTick=Environment.TickCount64;
                        Interlocked.Exchange(ref pending,name.Substring(2));
                        return;
                    }
                }
            } catch { FeedbackErrors++; }
        }
        private bool IsWorkerQuery(string target)
        {
            if(target==null || Environment.TickCount64-pendingTick>1000) return false;
            var method=owner.GetType().GetMethod("GetCurrentlyRunningPipeline",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            if(method?.Invoke(owner,null) is not Pipeline pipeline || pipeline.Commands.Count!=2) return false;
            var get=pipeline.Commands[0];
            var select=pipeline.Commands[1];
            var a=get.Parameters;
            var b=select.Parameters;
            return !get.IsScript && !select.IsScript && get.CommandText=="Get-Command" &&
                select.CommandText=="Select-Object" && a.Count==3 && b.Count==3 &&
                a[0].Name=="UseFuzzyMatching" && a[1].Name=="FuzzyMinimumDistance" &&
                Equals(a[1].Value,1) && a[2].Name=="Name" && Equals(a[2].Value,target) &&
                b[0].Name=="First" && Equals(b[0].Value,5) && b[1].Name=="Unique" &&
                b[2].Name=="ExpandProperty" && Equals(b[2].Value,"Name");
        }
        private void OnResolved(object sender, CommandLookupEventArgs e)
        {
            if(e.CommandName.StartsWith(@".\",StringComparison.Ordinal)) Interlocked.Exchange(ref pending,null);
            if(e.CommandName!="Get-Command" || busy || dirty || !attached || !FeedbackEnabled ||
               e.Command is not CmdletInfo info || info.ImplementingType!=typeof(Microsoft.PowerShell.Commands.GetCommandCommand)) return;
            try{
                if(api.PreCommandLookupAction!=Before || api.CommandNotFoundAction!=AfterMiss || !OwnPost ||
                   Find()!=this || (!IsWorkerQuery(Interlocked.Exchange(ref pending,null)) && !IsGeneralQuery()) || !Current()) return;
                // Do not substitute Name-only records when the downstream command has been shadowed.
                var select=api.GetCommand("Select-Object",CommandTypes.All);
                if(select is not CmdletInfo cmd || cmd.ImplementingType.FullName!="Microsoft.PowerShell.Commands.SelectObjectCommand") return;
                e.Command=new CmdletInfo("Get-Command",typeof(FeedbackQueryCommand));
            }catch{FeedbackErrors++;}
        }
        private static bool Simple(string n)
        {
            if(string.IsNullOrEmpty(n) || n.Length>128) return false;
            foreach(char c in n)
                if(!char.IsAsciiLetterOrDigit(c) && c!='-' && c!='_' && c!='.' && c!='+') return false;
            return true;
        }
        private static bool Candidate(string n) =>
            Simple(n) || (n?.Length==2 && char.IsAsciiLetter(n[0]) && n[1]==':');
        private static void Part(StringBuilder b,string s)
        {
            b.Append(s?.Length??-1).Append(':').Append(s);
        }
        private string Fingerprint(string name,SessionState ss) => Fingerprint(name,ss,out _);
        private string Fingerprint(string name,SessionState ss,out string scope)
        {
            scope=null;
            if(!Simple(name) || !Current() || ss.Path.CurrentLocation.Provider.Name!="FileSystem" ||
                ss.LanguageMode!=PSLanguageMode.FullLanguage) return null;
            if(ss.PSVariable.GetValue("PSDefaultParameterValues") is IDictionary prefs && prefs.Count>0) return null;
            var b=new StringBuilder();
            Part(b,"gf1");Part(b,Generation);
            int offset=b.Length;
            Part(b,name);
            int skip=b.Length-offset;
            Part(b,CultureInfo.CurrentCulture.Name);
            Part(b,CultureInfo.CurrentUICulture.Name);
            Part(b,Environment.GetEnvironmentVariable("PATHEXT"));
            Part(b,ss.PSVariable.GetValue("PSModuleAutoLoadingPreference")?.ToString());
            var env=Environment.GetEnvironmentVariable("PATH");
            if(string.IsNullOrEmpty(env)) return null;
            Part(b,env);
            var checkedDirs=new HashSet<string>(Ci);
            foreach(string d in env.Split(';')){
                if(d.Length==0) continue;
                if(!Path.IsPathFullyQualified(d) || !char.IsAsciiLetter(d[0]) || d[1]!=':' || d.Contains('%')) return null;
                if(checkedDirs.Add(d)) b.Append('|').Append(Stamp(d));
            }
            if(FuzzyEnabled) scope=Hash("fuzzy2|"+b.ToString().Remove(offset,skip));
            foreach(var c in api.GetCommands("*",LiveKinds,true)){
                b.Append('|').Append((int)c.CommandType);
                Part(b,c.Name);Part(b,c.ModuleName);Part(b,c.Visibility.ToString());
                if(c is AliasInfo a) Part(b,a.Definition);
            }
            if(dirty){scope=null;return null;}
            return Hash(b.ToString());
        }
        private static string Seal(FeedbackRecord r) => Hash(r.Key+"|"+r.Created+"|"+string.Join("\n",r.Names));
        // A tied module ranking depends on this runspace's module analysis history.
        private string LocalRankKey(string key) => Hash("rank|"+owner.InstanceId+"|"+key);
        internal string[] Lookup(string n,SessionState ss,out string key)
        {
            key=null;
            try{
                key=Fingerprint(n,ss,out var scope);
                if(FuzzyEnabled) {
                    int ambiguous=FuzzyAmbiguous;
                    var ordered=MatchOrdered(n,scope);
                    if(ordered!=null) return ordered;
                    if(FuzzyAmbiguous!=ambiguous && key!=null) key=LocalRankKey(key);
                    FuzzyFallbacks++;
                }
                if(key==null) return null;
                string file=Path.Combine(folder,key[..2]+".feedback");
                if(!File.Exists(file) || new FileInfo(file).Length>32768) return null;
                var r=JsonSerializer.Deserialize<FeedbackRecord>(File.ReadAllText(file));
                if(r==null || r.Key!=key || Now<r.Created || Now-r.Created>=FeedbackLife ||
                   r.Names==null || r.Names.Length>128 || !r.Names.All(Candidate) || r.Checksum!=Seal(r) || dirty) return null;
                FeedbackHits++;
                return r.Names;
            } catch(JsonException){ return null; }
              catch {FeedbackErrors++;key=null;return null;}
        }
        internal void Record(string name,string key,SessionState ss,IList<PSObject> items)
        {
            FeedbackQueries++;
            if(key==null || items.Count>128) return;
            try {
                var r=new FeedbackRecord {Key=key,Created=Now,Names=items.Select(o=>o.Properties["Name"]?.Value as string).ToArray()};
                var current=Fingerprint(name,ss);
                if(!r.Names.All(Candidate) || current==null ||
                   (key!=current && (!FuzzyEnabled || key!=LocalRankKey(current)))) return;
                r.Checksum=Seal(r);
                Publish(Path.Combine(folder,key[..2]+".feedback"),JsonSerializer.Serialize(r));
                FeedbackWrites++;
            }catch {FeedbackErrors++;}
        }
    }

    // Installed as a CmdletInfo only for the built-in provider's internal fuzzy query.
    // No command, alias or function is exported. The provider still runs Select-Object.
    [Cmdlet("Get","Command")]
    public sealed class FeedbackQueryCommand : PSCmdlet
    {
        [Parameter] public string Name {get;set;}
        [Parameter] public SwitchParameter UseFuzzyMatching {get;set;}
        [Parameter] public int FuzzyMinimumDistance {get;set;}
        protected override void ProcessRecord()
        {
            var trial=Trial.Find();
            string key=null;
            if(trial!=null && UseFuzzyMatching && FuzzyMinimumDistance==1){
                var matches=trial.Lookup(Name,SessionState,out key);
                if(matches!=null){
                    foreach(string n in matches){
                        var obj=new PSObject();
                        obj.Properties.Add(new PSNoteProperty("Name",n));
                        WriteObject(obj);
                    }
                    return;
                }
            }
            using var ps=PowerShell.Create(RunspaceMode.CurrentRunspace);
            var original=new CmdletInfo("Get-Command",typeof(Microsoft.PowerShell.Commands.GetCommandCommand));
            var output=ps.AddCommand(original).AddParameter("Name",Name)
                .AddParameter("UseFuzzyMatching",UseFuzzyMatching)
                .AddParameter("FuzzyMinimumDistance",FuzzyMinimumDistance).Invoke();
            if(!ps.HadErrors) trial?.Record(Name,key,SessionState,output);
            foreach(var item in output) WriteObject(item);
        }
    }
}
