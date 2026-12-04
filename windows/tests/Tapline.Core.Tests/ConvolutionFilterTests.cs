using Tapline.Core;

namespace Tapline.Core.Tests;

/// The Windows port of ConvolutionFilterTests.swift: reading, trimming, delay, peak gain and
/// resampling of a convolution filter, and its settings.
public class ConvolutionFilterTests
{
    private static WavFile File(float[][] channels, double rate = 48_000) => new(rate, channels);

    [Fact]
    public void ReadsMonoStereoAndTwoMonoFiles()
    {
        var mono = ConvolutionFilter.FromFiles([File([[1, 0.5f]])]);
        Assert.False(mono.IsStereo);
        Assert.Equal(new float[] { 1, 0.5f }, mono.Left);

        var stereo = ConvolutionFilter.FromFiles([File([[1, 0.5f], [0.25f]])]);
        Assert.Equal(new float[] { 1, 0.5f }, stereo.Left);
        Assert.Equal(new float[] { 0.25f, 0 }, stereo.Right);

        var pair = ConvolutionFilter.FromFiles([File([[1]]), File([[0, 0.5f]])]);
        Assert.Equal(new float[] { 1, 0 }, pair.Left);
        Assert.Equal(new float[] { 0, 0.5f }, pair.Right);

        // The same on both channels is one filter.
        Assert.False(ConvolutionFilter.FromWav(File([[1, 0.5f], [1, 0.5f]])).IsStereo);
        // Through the WAV file it is stored as.
        var again = ConvolutionFilter.FromWav(WavFile.Parse(stereo.ToWav().Encode()));
        Assert.Equal(stereo.Left, again.Left);
        Assert.Equal(stereo.Right, again.Right);
    }

    [Fact]
    public void RefusesWhatIsNotAFilter()
    {
        Assert.Equal(ConvolutionImportError.UnsupportedChannelCount,
            Assert.Throws<ConvolutionImportException>(() => ConvolutionFilter.FromWav(File([[1], [1], [1], [1]]))).Error);
        Assert.Equal(ConvolutionImportError.UnsupportedChannelCount,
            Assert.Throws<ConvolutionImportException>(() => ConvolutionFilter.FromFiles([File([[1], [0.5f]]), File([[1]])])).Error);
        Assert.Equal(ConvolutionImportError.SampleRateMismatch,
            Assert.Throws<ConvolutionImportException>(() => ConvolutionFilter.FromFiles([File([[1]]), File([[1]], 44_100)])).Error);
        Assert.Equal(ConvolutionImportError.Silent,
            Assert.Throws<ConvolutionImportException>(() => ConvolutionFilter.FromWav(File([[1], [0, 0]]))).Error);
        Assert.Equal(ConvolutionImportError.WrongFileCount,
            Assert.Throws<ConvolutionImportException>(() => ConvolutionFilter.FromFiles([File([[1]]), File([[1]]), File([[1]])])).Error);
    }

    [Fact]
    public void TrimsSilenceButKeepsTheChannelsInTime()
    {
        var trimmed = new ConvolutionFilter(48_000, [0, 0, 0, 1, 0.5f, 0, 0], [0, 0, 0, 0, 1, 0.25f, 0]).Trimmed();
        Assert.Equal(new float[] { 1, 0.5f, 0 }, trimmed.Left);
        Assert.Equal(new float[] { 0, 1, 0.25f }, trimmed.Right);
        Assert.Equal(0, trimmed.Delay);

        var longOne = new ConvolutionFilter(48_000, Enumerable.Repeat(0.5f, 4000).ToArray()).Trimmed(1000);
        Assert.Equal(1000, longOne.Length);
        Assert.Equal(0.5f, longOne.Left[0]);
        Assert.True(MathF.Abs(longOne.Left[999]) < 1e-6f);
    }

    [Fact]
    public void ReportsItsDelayAndPeakGain()
    {
        var symmetric = new float[1025];
        symmetric[512] = 0.5f;
        var linear = new ConvolutionFilter(48_000, symmetric);
        Assert.Equal(512, linear.Delay);
        Assert.InRange(linear.PeakGainDb, -6.03, -6.01);
        Assert.InRange(new ConvolutionFilter(48_000, [1, 1]).PeakGainDb, 6.01, 6.03);
        Assert.InRange(new ConvolutionFilter(48_000, [0.5f], [2]).PeakGainDb, 6.01, 6.03);
    }

    [Fact]
    public void ResamplingKeepsTheGainAndTheTiming()
    {
        var h = new float[2000];
        for (var i = 0; i < 64; i++) h[480 + i] = (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / 64)) / 32;
        var filter = new ConvolutionFilter(48_000, h);
        var up = filter.Prepared(96_000);
        Assert.Equal(96_000, up.SampleRate);
        Assert.InRange(up.Left.Sum() - h.Sum(), -0.02, 0.02);
        Assert.InRange(up.Delay, 60, 68);
        Assert.True(filter.Prepared(48_000).Length <= 66);
    }

    [Fact]
    public void WritesOneFilePerChannelAtTheDeviceRate()
    {
        var stereo = ConvolutionFilterFiles.Build(new ConvolutionFilter(44_100, [1, 0.5f], [0.5f, 1]), "ID", 48_000);
        Assert.Equal(["ID-48000-L.wav", "ID-48000-R.wav"], stereo.Select(f => f.Name));
        Assert.Equal(48_000, WavFile.Parse(stereo[0].Data).SampleRate);
        var reference = ConvolutionFilterFiles.Reference(stereo);
        Assert.Equal(@"Tapline\Convolution\ID-48000-L.wav", reference.Left);
        Assert.Equal(@"Tapline\Convolution\ID-48000-R.wav", reference.Right);

        var mono = ConvolutionFilterFiles.Build(new ConvolutionFilter(48_000, [1, 0.5f]), "ID", 48_000);
        Assert.Equal(["ID-48000.wav"], mono.Select(f => f.Name));
        Assert.Null(ConvolutionFilterFiles.Reference(mono).Right);
    }

    [Fact]
    public void SettingsKeepTheFilterAndReadOlderOnes()
    {
        var old = System.Text.Json.JsonSerializer.Deserialize<EffectsSettings>("{\"balance\":0.25}", TaplineJson.Options);
        Assert.Equal(0.25, old.Balance);
        Assert.False(old.ConvolutionEnabled);
        Assert.Equal("", old.Convolution);
        var fx = new EffectsSettings { ConvolutionEnabled = true, Convolution = "abc" };
        var json = System.Text.Json.JsonSerializer.Serialize(fx, TaplineJson.Options);
        Assert.Contains("\"convolutionEnabled\":true", json);
        Assert.Contains("\"convolution\":\"abc\"", json);
        Assert.Equal(fx, System.Text.Json.JsonSerializer.Deserialize<EffectsSettings>(json, TaplineJson.Options));
    }
}
