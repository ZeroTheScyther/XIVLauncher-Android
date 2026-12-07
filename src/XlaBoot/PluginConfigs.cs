using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using XlaBoot.Localization;

namespace XlaBoot;

/// <summary>
/// Imports a zip of Dalamud's pluginConfigs folder copied from a PC, so a player's plugins come up configured.
///
/// Dalamud keeps plugin settings next to its config file: files/xlroaming/pluginConfigs, one &lt;Plugin&gt;.json
/// and/or a &lt;Plugin&gt; folder per plugin. The zip may hold that folder's contents at its root, or the folder
/// itself at any depth (zipping "pluginConfigs", the whole XIVLauncher folder, or a backup of it). Existing files are overwritten; nothing else is removed.
/// Only call this while the game is not running: Dalamud writes these files back as plugins save.
/// </summary>
public static class PluginConfigs
{
    private const string FolderName = "pluginConfigs";

    public static string Directory(string filesDir) => Path.Combine(filesDir, "xlroaming", FolderName);

    /// <returns>How many plugins had settings in the zip.</returns>
    public static int Import(string zipPath, string filesDir)
    {
        var target = Path.GetFullPath(Directory(filesDir));
        ZipArchive archive;
        try { archive = ZipFile.OpenRead(zipPath); }
        catch (InvalidDataException) { throw new InvalidDataException(Strings.Configs_NotZip); }
        using var _ = archive;

        var entries = archive.Entries
            .Select(e => (Entry: e, Path: e.FullName.Replace('\\', '/').TrimStart('/')))
            .Where(e => e.Path.Length > 0)
            .ToList();

        // A pluginConfigs/ folder anywhere in the zip is the one to import, the shallowest if there are several: the
        // zip may hold the whole XIVLauncher folder, or a backup with dalamudConfig.json beside it. Without one, the
        // zip's root is taken as the folder's contents.
        var prefix = entries
            .Select(e => e.Path.Split('/'))
            .Select(parts => Array.FindIndex(parts, 0, parts.Length - 1,
                p => p.Equals(FolderName, StringComparison.OrdinalIgnoreCase)) is var i and >= 0
                ? string.Join('/', parts[..(i + 1)]) + "/"
                : null)
            .Where(p => p != null)
            .OrderBy(p => p!.Count(c => c == '/'))
            .FirstOrDefault();
        if (prefix != null)
            entries = entries
                .Where(e => e.Path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                .Select(e => (e.Entry, Path: e.Path[prefix.Length..]))
                .Where(e => e.Path.Length > 0)
                .ToList();

        var files = entries.Where(e => !e.Path.EndsWith('/')).ToList();
        if (!files.Any(e => !e.Path.Contains('/') && e.Path.EndsWith(".json", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException(Strings.Configs_Empty);

        var plugins = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        System.IO.Directory.CreateDirectory(target);
        foreach (var (entry, path) in files)
        {
            var destination = Path.GetFullPath(Path.Combine(target, path));
            if (!destination.StartsWith(target + Path.DirectorySeparatorChar, StringComparison.Ordinal))
                continue; // "../" or an absolute path: never written outside the folder

            System.IO.Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            var temp = destination + ".importing";
            entry.ExtractToFile(temp, overwrite: true);
            File.Move(temp, destination, overwrite: true);

            // A plugin is its folder or its <Name>.json; backups and other loose files are copied but not counted.
            if (path.Contains('/'))
                plugins.Add(path.Split('/')[0]);
            else if (path.EndsWith(".json", StringComparison.OrdinalIgnoreCase))
                plugins.Add(path[..^".json".Length]);
        }
        return plugins.Count;
    }
}
