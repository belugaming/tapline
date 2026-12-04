using System.IO;
using System.Text.Json.Serialization;
using Tapline.Core;
using Tapline.Infrastructure;

namespace Tapline.Model;

/// A FIR filter imported for the convolution filter (Effects).
sealed record ConvolutionFilterInfo(string Id, string Name, bool IsStereo, double SampleRate, int Length, int Delay, double PeakGainDb)
{
    [JsonIgnore] public double Duration => SampleRate > 0 ? Length / SampleRate : 0;
    [JsonIgnore] public double DelaySeconds => SampleRate > 0 ? Delay / SampleRate : 0;
}

/// The imported filters (as ConvolutionLibrary.swift). They are stored as mono or stereo float WAVs
/// in %APPDATA%\Tapline\Convolution and listed in the state file.
sealed class ConvolutionLibrary(List<ConvolutionFilterInfo> filters, Action changed)
{
    private readonly Dictionary<string, ConvolutionFilter> loaded = [];

    public IReadOnlyList<ConvolutionFilterInfo> Filters => filters;

    /// The filter an id from the settings stands for; null for none or one that was removed.
    public ConvolutionFilterInfo? Resolve(string? id) => string.IsNullOrEmpty(id) ? null : filters.FirstOrDefault(f => f.Id == id);

    public ConvolutionFilter Load(ConvolutionFilterInfo info)
    {
        if (loaded.TryGetValue(info.Id, out var filter)) return filter;
        filter = ConvolutionFilter.FromWav(WavFile.Parse(File.ReadAllBytes(Path.Combine(Folder, info.Id + ".wav")))).Trimmed();
        loaded[info.Id] = filter;
        return filter;
    }

    /// Reads one mono or stereo file, or two mono files (the left channel's and the right one's, in
    /// the order of their names: "… L" before "… R"), and adds them as a new filter.
    public ConvolutionFilterInfo Import(IReadOnlyList<string> paths)
    {
        var sorted = paths.OrderBy(p => Path.GetFileName(p), StringComparer.OrdinalIgnoreCase).ToList();
        var files = sorted.Select(p => WavFile.Parse(File.ReadAllBytes(p))).ToList();
        var filter = ConvolutionFilter.FromFiles(files).Trimmed();
        var id = Guid.NewGuid().ToString().ToUpperInvariant();
        var info = new ConvolutionFilterInfo(id, NameFor(sorted), filter.IsStereo, filter.SampleRate, filter.Length, filter.Delay, filter.PeakGainDb);
        Directory.CreateDirectory(Folder);
        File.WriteAllBytes(Path.Combine(Folder, id + ".wav"), filter.ToWav().Encode());
        loaded[id] = filter;
        filters.Add(info);
        changed();
        return info;
    }

    public void Remove(string id)
    {
        var index = filters.FindIndex(f => f.Id == id);
        if (index < 0) return;
        filters.RemoveAt(index);
        loaded.Remove(id);
        try { File.Delete(Path.Combine(Folder, id + ".wav")); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        changed();
    }

    private static string Folder => Path.Combine(AppPaths.Data, "Convolution");

    /// The file name, or for two files their common start ("Room L" + "Room R" → "Room").
    private static string NameFor(IReadOnlyList<string> paths)
    {
        var names = paths.Select(p => Path.GetFileNameWithoutExtension(p) ?? "").ToList();
        if (names.Count != 2) return names.FirstOrDefault() is { Length: > 0 } n ? n : L.T("Imported filter");
        var common = new string(names[0].Zip(names[1]).TakeWhile(p => p.First == p.Second).Select(p => p.First).ToArray())
            .TrimEnd(' ', '-', '_', '.', '(');
        return common.Length >= 3 ? common : names[0];
    }

    /// What went wrong with an import or a load, for the user.
    public static string Message(Exception error) => error switch
    {
        ConvolutionImportException { Error: ConvolutionImportError.UnsupportedChannelCount } e =>
            L.F("That file has %lld channels. Tapline reads a mono filter (played on both channels), a stereo filter (left and right), or two mono files (left, then right).", e.Count),
        ConvolutionImportException { Error: ConvolutionImportError.Silent } => L.T("That filter is silent, on one channel at least."),
        ConvolutionImportException { Error: ConvolutionImportError.SampleRateMismatch } => L.T("The two files have different sample rates."),
        ConvolutionImportException { Error: ConvolutionImportError.WrongFileCount } => L.T("Choose one file, or two mono files (left and right)."),
        WavFormatException => L.T("That is not a WAV file Tapline can read (PCM or 32/64-bit float)."),
        _ => error.Message,
    };
}
