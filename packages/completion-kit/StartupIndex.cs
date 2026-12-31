using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Text.Json;

namespace CompletionKit;

// Data-only startup reader. A miss hands the original AST back to the normal kit.
public sealed class StartupIndex : IDisposable
{
    readonly string directory;
    readonly JsonDocument groups, selection, bridges;
    readonly HashSet<string> commands;
    public StartupIndex(string directory, string selected)
    {
        this.directory = directory;
        commands = new(File.ReadLines(Path.Combine(directory, "commands.txt")), StringComparer.OrdinalIgnoreCase);
        groups = Read(Path.Combine(directory, "static.json"));
        bridges = Read(Path.Combine(directory, "bridges.json"));
        if (!string.IsNullOrEmpty(selected)) selection = Read(selected);
    }

    static JsonDocument Read(string file)
    {
        var info = new FileInfo(file);
        if (!info.Exists) return null;
        if (info.Length > 16 * 1024 * 1024) throw new InvalidDataException("Completion index exceeds 16 MiB");
        return JsonDocument.Parse(File.ReadAllBytes(file));
    }

    public void Dispose()
    {
        groups?.Dispose();
        bridges?.Dispose();
        selection?.Dispose();
    }

    static JsonElement Get(JsonElement obj, string key) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var value) ? value : default;
    static string Text(JsonElement obj, string key) => Get(obj,key).ValueKind == JsonValueKind.String ? Get(obj,key).GetString() : null;
    static CompletionResult Result(string value, string tip) =>
        new(value, value, CompletionResultType.ParameterValue, string.IsNullOrEmpty(tip) ? value : tip);

    public static string[] Arguments(CommandAst ast, int cursor)
    {
        var name = ast.GetCommandName();
        if (string.IsNullOrEmpty(name) || !char.IsAsciiLetterOrDigit(name[0]) ||
            name.Any(c => !char.IsAsciiLetterOrDigit(c) && !"._+-".Contains(c))) return null;
        if (name.EndsWith(".exe",StringComparison.OrdinalIgnoreCase)) name = name[..^4];
        var args = new List<string>{name.ToLowerInvariant()};
        foreach (var node in ast.CommandElements.Skip(1))
        {
            if (node.Extent.EndOffset >= cursor) break;
            args.Add(node is StringConstantExpressionAst s ? s.Value : node.Extent.Text);
        }
        return args.ToArray();
    }

    public CompletionResult[] Match(string[] args, string word, CommandInvocationIntrinsics api)
    {
        var cmd = args[0];
        var rule = Get(selection?.RootElement ?? default,cmd);
        if (rule.ValueKind == JsonValueKind.Object) return SimpleValue(rule,args,word);
        var key = string.Join(" ",args) + " ";
        if (word.StartsWith("--",StringComparison.Ordinal)) key += "--";
        else if (word.StartsWith('-')) return null;
        var pool = Get(groups?.RootElement ?? default,key);
        if (commands.Contains(cmd))
            return Options(pool,word);
        if (args.Length != 1 || !word.StartsWith("--",StringComparison.Ordinal)) return null;
        var bridge = Text(bridges?.RootElement ?? default,cmd) ?? "zsh";
        if (bridge != "zsh" && bridge != "cobra") return null;
        using var snapshot = Read(Path.Combine(directory,bridge+"-"+cmd+".json"));
        if (snapshot == null) return null;
        var data = snapshot.RootElement;
        var app = api.GetCommand(cmd, CommandTypes.Application);
        if (app == null || !Path.IsPathFullyQualified(app.Source)) return null;
        var exe = new FileInfo(app.Source);
        // Scoop shims have their own timestamps. Validate the actual binary,
        // without executing it or following a UNC path from the sidecar.
        if (string.Equals(exe.Directory?.Name,"shims",StringComparison.OrdinalIgnoreCase))
        {
            var shim = new FileInfo(Path.ChangeExtension(exe.FullName,".shim"));
            if (shim.Exists && shim.Length < 8192)
            {
                foreach (var line in File.ReadLines(shim.FullName))
                {
                    if (!line.StartsWith("path = \"",StringComparison.Ordinal) || !line.EndsWith('"')) continue;
                    var target = line[8..^1];
                    if (!Path.IsPathFullyQualified(target) || target.Length < 3 || !char.IsAsciiLetter(target[0]) ||
                        target[1] != ':' || target[2] != '\\') return null;
                    exe = new FileInfo(target);
                    break;
                }
            }
        }
        if (!exe.Exists || Text(data,"name") != cmd || Get(data,"stamp").GetInt64() != exe.LastWriteTimeUtc.Ticks ||
            Get(data,"length").GetInt64() != exe.Length) return null;
        return Options(Get(Get(data,"groups"),key),word);
    }

    static CompletionResult[] Options(JsonElement pool, string word)
    {
        if (pool.ValueKind != JsonValueKind.Object) return null;
        var matches = new List<CompletionResult>();
        foreach (var entry in pool.EnumerateObject())
            if (entry.Name.StartsWith(word,StringComparison.Ordinal) && entry.Name.Length > 0 &&
                entry.Name.All(c => char.IsLetterOrDigit(c) || "-._:/+".Contains(c)))
                matches.Add(Result(entry.Name,entry.Value.ToString()));
        return matches.ToArray();
    }

    // Only unconditional first positions and one required, separate argument.
    // Delegate exclusions, subcommands, custom providers and attached values.
    static CompletionResult[] SimpleValue(JsonElement rule,string[] args,string word)
    {
        if (Get(rule,"children").ValueKind != JsonValueKind.Undefined) return null;
        JsonElement spec = default;
        if (args.Length == 1 && !word.StartsWith('-'))
        {
            var positions = Get(rule,"positions");
            spec = Get(positions,"1");
            if (spec.ValueKind == JsonValueKind.Undefined) spec = Get(positions,"*");
        }
        else if (args.Length == 2 && args[1].StartsWith('-') && args[1] != "--" &&
                 Get(rule,"flags").ValueKind == JsonValueKind.Array)
        {
            foreach (var flag in Get(rule,"flags").EnumerateArray())
                if (Text(flag,"name") == args[1] && Get(flag,"args").ValueKind == JsonValueKind.Array &&
                    Get(flag,"args").GetArrayLength() > 0) spec = Get(flag,"args")[0];
            if (Get(spec,"optional").ValueKind == JsonValueKind.True) return null;
        }
        var values = Get(spec,"values");
        switch (Text(spec,"kind"))
        {
            case "environment":
                return Environment.GetEnvironmentVariables().Keys.Cast<string>()
                    .Where(x => x.StartsWith(word,StringComparison.OrdinalIgnoreCase) && x.Length > 0 && !x.Any(char.IsControl))
                    .Select(x => new CompletionResult(CodeGeneration.EscapeSingleQuotedStringContent(x) == x &&
                        x.All(c => char.IsAsciiLetterOrDigit(c) || "_-.".Contains(c)) ? x :
                        "'" + CodeGeneration.EscapeSingleQuotedStringContent(x) + "'",x,CompletionResultType.ParameterValue,x))
                    .Take(500).ToArray();
            case "enum" when values.ValueKind == JsonValueKind.Array:
                return values.EnumerateArray().Select(x => x.GetString())
                    .Where(x => !string.IsNullOrEmpty(x) && x.StartsWith(word,StringComparison.Ordinal) &&
                        x.All(c => char.IsLetterOrDigit(c) || "-._:/+".Contains(c)))
                    .Select(x => Result(x,x)).ToArray();
            case "file":
            case "directory":
                var directories = Text(spec,"kind") == "directory";
                var filters = values.ValueKind == JsonValueKind.Array ?
                    values.EnumerateArray().Select(x => new WildcardPattern(x.GetString(),WildcardOptions.IgnoreCase)).ToArray() :
                    Array.Empty<WildcardPattern>();
                return CompletionCompleters.CompleteFilename(word).Where(m =>
                    m.ResultType == CompletionResultType.ProviderContainer ||
                    (!directories && (filters.Length == 0 || filters.Any(f => f.IsMatch(m.ListItemText))))).ToArray();
            default: return null;
        }
    }
}
