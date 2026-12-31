using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Text.Json;

namespace LocalDiscovery
{
    public sealed class FuzzyInventory
    {
        public string Signature {get;set;}
        public string[] Ordered {get;set;}
        public long Created {get;set;}
        public string Check {get;set;}
    }

    public sealed partial class Trial
    {
        // General Feedback uses a maximum distance of one UTF-16 edit.
        private const int Width=48;
        private const char Marker='\uE000';
        private FuzzyInventory inventory;
        private readonly List<(string Name,string Upper)>[] buckets = new List<(string,string)>[Width+1];
        public bool FuzzyEnabled {get;private set;}
        public bool FuzzyReused {get;private set;}
        public int FuzzySize => inventory?.Ordered.Length ?? 0;
        public int FuzzyMatches {get;private set;}
        public int FuzzyAmbiguous {get;private set;}
        public int FuzzyFallbacks {get;private set;}
        public string FuzzyStatus {get;private set;}="Off";
        private static readonly long FuzzyLife=TimeSpan.FromMinutes(30).Ticks;
        private static string CheckInventory(FuzzyInventory a) =>
            Hash(JsonSerializer.Serialize(new {a.Signature,a.Created,a.Ordered}));
        private static bool InDate(FuzzyInventory a) => Now>=a.Created && Now-a.Created<FuzzyLife;
        private string Scope(SessionState ss){
            Fingerprint("inventory",ss,out string scope);
            return scope;
        }
        private static bool ValidEntry(string x) => !string.IsNullOrEmpty(x) &&
            x.Length<=Width && !x.Contains(Marker) && !x.Any(char.IsControl);
        private static FuzzyInventory LoadInventory(string file,string signature)
        {
            if(!File.Exists(file) || new FileInfo(file).Length>16000000) return null;
            try {
                var a=JsonSerializer.Deserialize<FuzzyInventory>(File.ReadAllText(file));
                if(a!=null && a.Signature==signature && InDate(a) && a.Ordered!=null &&
                   a.Ordered.Length>0 && a.Ordered.Length<=100000 && a.Ordered.All(ValidEntry) &&
                   a.Check==CheckInventory(a)) return a;
            }catch(JsonException){}
            return null;
        }
        // A repeated private-use character, absent from the names, gives every
        // eligible name the same score. The native stable sort then preserves its
        // enumeration order across aliases, functions, programs and module exports.
        private const CommandTypes LiveKinds=CommandTypes.Alias | CommandTypes.Cmdlet |
            CommandTypes.Function | CommandTypes.Filter | CommandTypes.Configuration;
        private string[] EnumerateOrdered()
        {
            using var ps=PowerShell.Create(RunspaceMode.CurrentRunspace);
            var cmd=new CmdletInfo("Get-Command",typeof(Microsoft.PowerShell.Commands.GetCommandCommand));
            var items=ps.AddCommand(cmd).AddParameter("Name",new string(Marker,Width))
                .AddParameter("UseFuzzyMatching").AddParameter("FuzzyMinimumDistance",Width).Invoke();
            if(ps.HadErrors || items.Count==0 || items.Count>100000) return null;
            var list=new List<string>(items.Count);
            foreach(var p in items){
                if(p.BaseObject is not CommandInfo c || !ValidEntry(c.Name)) return null;
                list.Add(c.Name);
            }
            // The global host and a script scope enumerate AllScope aliases differently.
            // Strip the live prefix only after verifying its exact boundaries.
            int prefix=0;
            foreach(var c in api.GetCommands("*",LiveKinds,true)){
                if(c.Visibility!=SessionStateEntryVisibility.Public || c.Name.Length>Width) continue;
                if(prefix>=list.Count || list[prefix]!=c.Name) return null;
                prefix++;
            }
            return list.Skip(prefix).ToArray();
        }
        public void PrepareFuzzy(SessionState ss, bool cachedOnly = false)
        {
            if(!FeedbackEnabled) throw new InvalidOperationException("Feedback must be enabled first.");
            FuzzyEnabled=true;
            FuzzyStatus="Unavailable";
            try{
                // Ensure the same downstream command is present as during feedback.
                if(api.GetCommand("Select-Object",CommandTypes.All) is not CmdletInfo select ||
                   select.ImplementingType.FullName!="Microsoft.PowerShell.Commands.SelectObjectCommand") return;
                for(int pass=0;pass<2;pass++){
                    string signature=Scope(ss);
                    if(signature==null) return;
                    string file=Path.Combine(folder,signature[..2]+".order");
                    var data=LoadInventory(file,signature);
                    FuzzyReused=data!=null;
                    if(data==null){
                        if (cachedOnly) { FuzzyStatus="Pending"; return; }
                        var ordered=EnumerateOrdered();
                        if(ordered==null) return;
                        if(signature!=Scope(ss)) continue;
                        data=new FuzzyInventory {Signature=signature,Ordered=ordered,Created=Now};
                        data.Check=CheckInventory(data);
                        Publish(file,JsonSerializer.Serialize(data));
                    }
                    // Each bucket keeps all three possible lengths interleaved in native order.
                    for(int i=0;i<=Width;i++) buckets[i]=new();
                    foreach(var raw in data.Ordered){
                        var upper=raw.ToUpper(CultureInfo.CurrentCulture);
                        for(int i=Math.Max(1,upper.Length-1);i<=Math.Min(Width-1,upper.Length+1);i++)
                            buckets[i].Add((raw,upper));
                    }
                    inventory=data;
                    FuzzyStatus="Ready";
                    return;
                }
                FuzzyStatus="Unstable";
            }catch{FuzzyStatus="BuildError";}
        }
        // Exact membership test for a single substitution, adjacent transposition,
        // insertion or deletion. Both inputs are already in the current culture's upper case.
        private static bool OneEdit(ReadOnlySpan<char> x,ReadOnlySpan<char> y)
        {
            if(x.Length>y.Length) return OneEdit(y,x);
            if(y.Length-x.Length>1) return false;
            int i=0;
            while(i<x.Length && x[i]==y[i]) i++;
            if(i==x.Length) return x.Length!=y.Length;
            if(x.Length<y.Length) return x[i..].SequenceEqual(y[(i+1)..]);
            if(x[(i+1)..].SequenceEqual(y[(i+1)..])) return true;
            return i+1<x.Length && x[i]==y[i+1] && x[i+1]==y[i] && x[(i+2)..].SequenceEqual(y[(i+2)..]);
        }
        // Opt-in only. A known exported neighbour is additional evidence for a
        // mistyped verb-noun command. Never infer a hit or redirect execution.
        private bool NearExport(string name)
        {
            if(inventory==null || FuzzyStatus!="Ready" || !InDate(inventory) ||
               name.Length>=Width || name.Length<6) return false;
            int dash=name.IndexOf('-');
            if(dash<2 || dash!=name.LastIndexOf('-') || name.Length-dash<3) return false;
            string prefix=name[..(dash+1)], suffix=name[dash..];
            string u=name.ToUpper(CultureInfo.CurrentCulture);
            if(buckets[u.Length].Any(c=>c.Upper==u)) return false;
            foreach(var item in names){
                if(Math.Abs(item.Length-name.Length)<=1 &&
                   (item.StartsWith(prefix,StringComparison.OrdinalIgnoreCase) || item.EndsWith(suffix,StringComparison.OrdinalIgnoreCase))
                   && OneEdit(u,item.ToUpper(CultureInfo.CurrentCulture))) return true;
            }
            return false;
        }
        private string[] MatchOrdered(string n,string signature)
        {
            if(inventory==null || signature==null) return null;
            if(signature!=inventory.Signature || !InDate(inventory)){
                FuzzyStatus="Stale";
                return null;
            }
            FuzzyStatus="Ready";
            var u=n.ToUpper(CultureInfo.CurrentCulture);
            if(u.Length==0 || u.Length>=Width) return null;
            List<string> result=null;
            foreach(var c in api.GetCommands("*",LiveKinds,true)){
                if(c.Visibility!=SessionStateEntryVisibility.Public) continue;
                string folded=c.Name.ToUpper(CultureInfo.CurrentCulture);
                if(u==folded) return null;
                if(OneEdit(u,folded)) (result??=new List<string>()).Add(c.Name);
            }
            // Module analysis and import history can change the order of tied exports.
            // Let this window resolve the order when multiple new names compete.
            var prefix=result==null ? null : new HashSet<string>(result,StringComparer.Ordinal);
            string extra=null;
            foreach(var item in buckets[u.Length]){
                // Leave exact matches and non-simple output to the original provider.
                if(u==item.Upper) return null;
                if(!OneEdit(u,item.Upper)) continue;
                if(!Candidate(item.Name) && item.Name!="?" && item.Name!="%") return null;
                if((prefix?.Count??0)<5 && prefix?.Contains(item.Name)!=true){
                    if(extra!=null && extra!=item.Name){
                        FuzzyAmbiguous++;
                        return null;
                    }
                    extra=item.Name;
                }
                (result??=new List<string>()).Add(item.Name);
            }
            if(dirty) return null;
            FuzzyMatches++;
            return result?.ToArray() ?? Array.Empty<string>();
        }
    }
}
