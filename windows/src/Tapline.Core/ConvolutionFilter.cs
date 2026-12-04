namespace Tapline.Core;

public enum ConvolutionImportError { UnsupportedChannelCount, Silent, SampleRateMismatch, WrongFileCount }

public sealed class ConvolutionImportException(ConvolutionImportError error, int count = 0) : Exception(error.ToString())
{
    public ConvolutionImportError Error { get; } = error;
    /// <summary>The channel or file count for UnsupportedChannelCount and WrongFileCount.</summary>
    public int Count { get; } = count;
}

/// <summary>A FIR filter from a WAV file for the convolution filter (as ConvolutionFilter.swift): a
/// room or headphone correction made elsewhere (REW, rePhase, DRC-FIR, AutoEq…), one impulse
/// response for both channels or one for each.</summary>
public sealed class ConvolutionFilter
{
    /// <summary>The longest filter Tapline plays, in samples at the device rate (as on macOS).</summary>
    public const int MaxLength = 131072;

    public double SampleRate { get; }
    /// <summary>The left channel's impulse response, or the one both channels share.</summary>
    public float[] Left { get; }
    /// <summary>The right channel's, as long as <see cref="Left"/>; null: the same as the left.</summary>
    public float[]? Right { get; }

    public bool IsStereo => Right != null;
    public int Length => Left.Length;
    public double Duration => SampleRate > 0 ? Length / SampleRate : 0;

    public ConvolutionFilter(double sampleRate, float[] left, float[]? right = null)
    {
        SampleRate = sampleRate;
        if (right != null && !right.AsSpan().SequenceEqual(left))
        {
            var n = Math.Max(left.Length, right.Length);
            Left = Padded(left, n);
            Right = Padded(right, n);
        }
        else
        {
            Left = left;
        }
    }

    private static float[] Padded(float[] x, int n)
    {
        if (x.Length == n) return x;
        var y = new float[n];
        x.CopyTo(y, 0);
        return y;
    }

    /// <summary>A mono file plays on both channels, a stereo file's channels on left and right.</summary>
    public static ConvolutionFilter FromWav(WavFile wav)
    {
        var c = wav.Channels;
        var filter = c.Length switch
        {
            1 => new ConvolutionFilter(wav.SampleRate, c[0]),
            2 => new ConvolutionFilter(wav.SampleRate, c[0], c[1]),
            _ => throw new ConvolutionImportException(ConvolutionImportError.UnsupportedChannelCount, c.Length),
        };
        filter.Validate();
        return filter;
    }

    /// <summary>Two mono files: the left channel's filter, then the right one's.</summary>
    public static ConvolutionFilter FromPair(WavFile left, WavFile right)
    {
        if (left.Channels.Length != 1) throw new ConvolutionImportException(ConvolutionImportError.UnsupportedChannelCount, left.Channels.Length);
        if (right.Channels.Length != 1) throw new ConvolutionImportException(ConvolutionImportError.UnsupportedChannelCount, right.Channels.Length);
        if (left.SampleRate != right.SampleRate) throw new ConvolutionImportException(ConvolutionImportError.SampleRateMismatch);
        var filter = new ConvolutionFilter(left.SampleRate, left.Channels[0], right.Channels[0]);
        filter.Validate();
        return filter;
    }

    /// <summary>One mono or stereo file, or two mono files (left, right).</summary>
    public static ConvolutionFilter FromFiles(IReadOnlyList<WavFile> files) => files.Count switch
    {
        1 => FromWav(files[0]),
        2 => FromPair(files[0], files[1]),
        _ => throw new ConvolutionImportException(ConvolutionImportError.WrongFileCount, files.Count),
    };

    private float[][] Channels => Right != null ? [Left, Right] : [Left];

    private void Validate()
    {
        if (SampleRate < 8000 || Channels.Any(c => c.Length == 0 || c.Max(MathF.Abs) <= 1e-9f))
            throw new ConvolutionImportException(ConvolutionImportError.Silent);
    }

    /// <summary>The filter as a mono or stereo WAV, the form Tapline stores imported filters in.</summary>
    public WavFile ToWav() => new(SampleRate, Channels.Select(c => (float[])c.Clone()).ToArray());

    // MARK: - What it does

    /// <summary>Samples before the filter's main peak: the delay it adds by itself. Next to none for
    /// a minimum-phase filter, half its length for a linear-phase one.</summary>
    public int Delay
    {
        get
        {
            var best = 0;
            var peak = 0f;
            foreach (var c in Channels)
                for (var i = 0; i < c.Length; i++)
                    if (MathF.Abs(c[i]) > peak) { peak = MathF.Abs(c[i]); best = i; }
            return best;
        }
    }

    /// <summary>The filter's highest gain at any frequency, on either channel, in dB.</summary>
    public double PeakGainDb
    {
        get
        {
            if (Length == 0) return 0;
            var n = Math.Max(4096, Fft.NextPowerOfTwo(Length));
            var peak = 0.0;
            foreach (var c in Channels)
            {
                var (re, im) = Fft.RealForward(c, n);
                for (var k = 0; k < re.Length; k++) peak = Math.Max(peak, re[k] * re[k] + im[k] * im[k]);
            }
            return peak > 0 ? 10 * Math.Log10(peak) : 0;
        }
    }

    // MARK: - Preparing for playback

    /// <summary>Drops the silence before the first and after the last sound (more than 100 dB below the
    /// peak, the same on both channels so they stay in time), then cuts what is left to
    /// <paramref name="maxLength"/> samples with a short fade-out.</summary>
    public ConvolutionFilter Trimmed(int maxLength = MaxLength)
    {
        var all = Channels;
        var peak = all.Max(c => c.Length == 0 ? 0 : c.Max(MathF.Abs));
        if (peak <= 0 || Length == 0 || maxLength <= 0) return this;
        var floor = peak * 1e-5f;
        var start = all.Select(c => Array.FindIndex(c, v => MathF.Abs(v) > floor)).Where(i => i >= 0).DefaultIfEmpty(0).Min();
        var end = all.Select(c => Array.FindLastIndex(c, v => MathF.Abs(v) > floor)).Where(i => i >= 0).DefaultIfEmpty(Length - 1).Max() + 1;
        var cut = false;
        if (end - start > maxLength)
        {
            end = start + maxLength;
            cut = true;
        }
        var output = all.Select(c => c[start..end]).ToArray();
        if (cut)
        {
            var fade = Math.Min((int)(0.005 * SampleRate), maxLength / 8);
            foreach (var c in output)
                for (var i = 0; i < fade; i++)
                    c[end - start - fade + i] *= (float)(0.5 + 0.5 * Math.Cos(Math.PI * (i + 1) / fade));
        }
        return new ConvolutionFilter(SampleRate, output[0], output.Length > 1 ? output[1] : null);
    }

    /// <summary>Band-limited resampling (Kaiser-windowed sinc), scaled so the filter keeps its gain.
    /// Stops after <paramref name="maxLength"/> output samples.</summary>
    public ConvolutionFilter Resampled(double rate, int maxLength = MaxLength)
    {
        if (rate <= 0 || SampleRate <= 0 || Math.Abs(rate - SampleRate) < 1e-9) return this;
        var ratio = rate / SampleRate;
        var count = (int)Math.Min(maxLength, Math.Ceiling(Length * ratio));
        var resampler = new BinauralIrs.Resampler(ratio);
        return new ConvolutionFilter(rate, resampler.Run(Left, count), Right == null ? null : resampler.Run(Right, count));
    }

    /// <summary>Ready for Equalizer APO at <paramref name="rate"/> (its convolver does not resample):
    /// trimmed, cut (with a fade) to what fits at that rate, and resampled.</summary>
    public ConvolutionFilter Prepared(double rate)
    {
        var fits = rate > 0 ? (int)(MaxLength * SampleRate / rate) : MaxLength;
        return Trimmed(Math.Max(1, Math.Min(MaxLength, fits))).Resampled(rate);
    }
}

/// <summary>The files the convolution filter needs in Equalizer APO's config folder: one mono 32-bit
/// float WAV per channel (one for both when the filter is mono), at the device's sample rate.</summary>
public static class ConvolutionFilterFiles
{
    /// <summary>Subfolder of Equalizer APO's config folder, as written in the configuration.</summary>
    public const string Folder = @"Tapline\Convolution";

    public sealed record FilterFile(string Name, byte[] Data);

    /// <summary>File name stem for one filter at one rate; ids are GUIDs.</summary>
    public static string Stem(string id, double sampleRate) => VirtualSpeakerFiles.Stem(id, sampleRate);

    /// <summary>The left (or only) file, then the right one of a stereo filter.</summary>
    public static IReadOnlyList<FilterFile> Build(ConvolutionFilter filter, string id, double sampleRate)
    {
        var prepared = filter.Prepared(sampleRate);
        var stem = Stem(id, sampleRate);
        if (prepared.Right is not { } right) return [new($"{stem}.wav", new WavFile(sampleRate, [prepared.Left]).Encode())];
        return [new($"{stem}-L.wav", new WavFile(sampleRate, [prepared.Left]).Encode()),
                new($"{stem}-R.wav", new WavFile(sampleRate, [right]).Encode())];
    }

    /// <summary>What the configuration refers to: the files' paths relative to config.txt.</summary>
    public static ApoConfig.FilterFiles Reference(IReadOnlyList<FilterFile> files) =>
        new(Folder + @"\" + files[0].Name, files.Count > 1 ? Folder + @"\" + files[1].Name : null);
}
