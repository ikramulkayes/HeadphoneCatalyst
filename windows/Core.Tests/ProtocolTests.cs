// Same known-good packets as the Mac app's tests/main.swift.
// Soundcore: OpenSCQ30 unit tests. Nothing/CMF and realme: replies recorded from real devices.

using HeadphoneCatalyst.Core;
using Xunit;
using static HeadphoneCatalyst.Core.Bytes;

public class ProtocolTests
{
    static List<byte[]> Sent(IEnumerable<Step> steps) => steps.OfType<Step.Send>().Select(s => s.Bytes).ToList();
    static void Same(string expectedHex, IEnumerable<byte> actual) => Assert.Equal(expectedHex.ToUpperInvariant(), ToHex(actual));

    // MARK: Soundcore Space One

    const string SpaceOneState =
        "09 ff 00 00 01 01 01 69 00 05 ff 30 36 2e 38 37 33 30 33 35 37 30 35 30 32 38 38 41 39 44 46 34 " +
        "00 00 78 78 78 78 78 78 78 78 78 00 1e ff 00 ff ff ff ff ff ff ff ff ff 00 00 00 00 00 00 ff ff " +
        "ff ff ff ff ff ff ff 00 00 00 04 04 07 03 00 50 00 00 01 05 00 01 00 00 00 31 01 00 01 00 01 02 " +
        "00 5a 00 01 01 00 00 00 2a";

    static SoundcoreDriver SpaceOne() => new(SoundcoreDriver.ModelFor("soundcore Space One")!);

    [Fact] public void Soundcore_SpaceOnePro_NotClaimed() => Assert.Null(SoundcoreDriver.ModelFor("soundcore Space One Pro"));

    [Fact] public void Soundcore_RequestState() => Same("08 ee 00 00 00 01 01 0a 00 02", Sent(SpaceOne().Refresh())[0]);

    [Fact]
    public void Soundcore_ParsesState()
    {
        var d = SpaceOne(); var s = new DeviceState();
        d.Receive(Hex(SpaceOneState), s);
        Assert.Equal(100, s.Battery);
        Assert.True(s.BatteryApprox);
        Assert.Equal("06.87", s.Firmware);
        Assert.Equal(0, s.EqPreset);
        Assert.Equal(115, s.Noise);   // manual noise cancelling, level 5
    }

    [Fact]
    public void Soundcore_NoiseCancelToTransparencyPacket()
    {
        var d = SpaceOne(); d.Receive(Hex(SpaceOneState), new DeviceState());
        Same("08 ee 00 00 00 06 81 10 00 01 51 01 00 01 05 e6", Sent(d.SetNoise(101))[0]);
    }

    [Fact]
    public void Soundcore_AcousticEqPacket() => Same(
        "08 ee 00 00 00 03 87 3f 00 01 00 00 00 a0 82 8c 8c a0 a0 a0 8c 78 00 ff ff 00 ff ff ff ff ff ff ff ff ff 00 " +
        "00 00 00 00 00 ff ff ff ff ff ff ff ff ff 00 7d 76 7b 78 7c 7a 7c 79 78 00 00 13",
        Sent(SpaceOne().SetEq(1))[0]);

    [Fact]
    public void Soundcore_CustomEq()
    {
        var p = Sent(SpaceOne().SetCustomEq(new[] { -6, 0, 0, 0, 0, 0, 0, 6 }))[0];
        Same("fe fe 00 00 3c 78 78 78 78 78 78 b4 78 78", p[9..23]);
        Same("70 7c 77 79 77 79 74 81 78 00", p[51..61]);
    }

    // MARK: Nothing / CMF Headphone Pro

    [Fact] public void Nothing_ModelId() => Assert.Equal("B175", NothingDriver.ModelFor("CMF Headphone Pro")!.Id);
    [Fact] public void Nothing_LongestNameWins() => Assert.Equal("B184", NothingDriver.ModelFor("CMF Buds 2 Plus")!.Id);
    [Fact] public void Nothing_UnknownCmfGetsGenericProfile() => Assert.NotNull(NothingDriver.ModelFor("CMF Watch X"));
    [Fact] public void Nothing_HeadphoneProHasNoBassEnhance() =>
        Assert.Equal(0, new NothingDriver(NothingDriver.ModelFor("CMF Headphone Pro")!).Caps.BassBoostLevels);

    [Fact]
    public void Nothing_EqUsesListeningModeCommand()
    {
        var eq = Sent(new NothingDriver(NothingDriver.ModelFor("CMF Headphone Pro")!).SetEq(6))[0];
        Same("55 60 01 1d f0 02 00 06 00", eq[0..7].Concat(eq[8..10]));
    }

    [Fact]
    public void Nothing_CustomEqReadAndWrite()
    {
        var d = new NothingDriver(NothingDriver.ModelFor("CMF Headphone Pro")!);
        var read = Hex("03 00 00 C0 C0 01 00 00 80 40 00 00 75 44 C3 F5 28 3F 02 00 00 00 40 00 C0 5A 45 00 00 80 3F 00 00 00 C0 40 00 00 0C 43 CD CC 4C 3F 00 00 00 00 00 00 00 00 00");
        var pkt = new List<byte> { 0x55, 0x60, 0x01, 0x44, 0x40, (byte)read.Length, 0x00, 0x01 };
        pkt.AddRange(read);
        var crc = Crc16Modbus(pkt); pkt.Add((byte)(crc & 0xFF)); pkt.Add((byte)(crc >> 8));
        var s = new DeviceState();
        d.Receive(pkt.ToArray(), s);
        Assert.Equal(new[] { 6, 4, 2 }, s.CustomBands);   // bass, mid, treble
        var w = Sent(d.SetCustomEq(new[] { 5, 4, 2 }))[0];
        Same("03 00 00 A0 C0 01 00 00 80 40 00 00 75 44 C3 F5 28 3F 02 00 00 00 40 00 C0 5A 45 00 00 80 3F 00 00 00 A0 40 00 00 0C 43 CD CC 4C 3F 00 00 00 00 00 00 00 00 00",
             w[8..^2]);
    }

    // MARK: realme Buds T300

    static byte[] OpoFrame(ushort cmd, byte seq, byte[] payload) =>
        new byte[] { 0xAA, (byte)(7 + payload.Length), 0, 0, (byte)(cmd & 0xFF), (byte)(cmd >> 8), seq, (byte)payload.Length, 0 }
            .Concat(payload).ToArray();

    static RealmeDriver T300() => new(RealmeDriver.ModelFor("realme Buds T300")!);

    [Fact] public void Realme_SpaceOneNotClaimed() => Assert.Null(RealmeDriver.ModelFor("soundcore Space One"));

    [Fact]
    public void Realme_RefreshPackets()
    {
        var p = Sent(T300().Refresh());
        Same("aa 07 00 00 00 01 01 00 00", p[0]);
        Same("aa 09 00 00 0c 01 05 02 00 01 01", p[4]);
    }

    [Fact]
    public void Realme_ParsesRecordedReplies()
    {
        var d = T300(); var s = new DeviceState();
        var version = new byte[] { 0x00, 0x03 }.Concat(System.Text.Encoding.UTF8.GetBytes("1,2,1.1.0.054,2,2,1.1.0.054,3,2,022")).ToArray();
        d.Receive(OpoFrame(0x8105, 3, version)
            .Concat(OpoFrame(0x8106, 4, Hex("00 03 01 64 02 64 03 00")))
            .Concat(OpoFrame(0x810C, 5, Hex("00 01 01 08")))
            .Concat(OpoFrame(0x810F, 6, Hex("00 00"))).ToArray(), s);
        Assert.Equal("1.1.0.054", s.Firmware);
        Assert.Equal(100, s.BatteryLeft);
        Assert.Equal(100, s.BatteryRight);
        Assert.Equal(0, s.BatteryCase);
        Assert.Equal(0x08, s.Noise);
        Assert.Equal(0, s.EqPreset);
    }

    [Fact]
    public void Realme_SetTransparencyPacket()
    {
        var d = T300(); d.Refresh();   // uses sequence numbers 1–6
        Same("aa 0a 00 00 04 04 07 03 00 01 01 02", Sent(d.SetNoise(0x02))[0]);
    }

    [Fact] public void Registry_PicksRightBrand()
    {
        Assert.IsType<NothingDriver>(DriverRegistry.ForDeviceName("CMF Headphone Pro"));
        Assert.IsType<SoundcoreDriver>(DriverRegistry.ForDeviceName("soundcore Space One"));
        Assert.IsType<RealmeDriver>(DriverRegistry.ForDeviceName("realme Buds T300"));
        Assert.Null(DriverRegistry.ForDeviceName("Sony WH-1000XM5"));
    }
}
