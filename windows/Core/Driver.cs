// The brand-neutral layer between the app and a headphone's control protocol.
// Mirrors Sources/Driver.swift in the Mac app.

namespace HeadphoneCatalyst.Core;

/// One step the connection should perform: send a packet, or pause before the next one.
public abstract record Step
{
    public sealed record Send(byte[] Bytes) : Step;
    public sealed record Wait(double Seconds) : Step;
}

/// A selectable option shown in the UI (a noise mode, an EQ preset, …).
public sealed record Option(int Id, string Label, string Icon = "");

/// What a headphone model can do. The UI shows only what is listed here.
public sealed class Capabilities
{
    public string ModelName { get; set; } = "";
    public List<Option> NoiseButtons { get; set; } = new();
    public List<Option> AncLevels { get; set; } = new();
    public int? AncButtonId { get; set; }
    public List<Option> EqPresets { get; set; } = new();
    public int? CustomPresetId { get; set; }
    public List<string> CustomBands { get; set; } = new();
    public int CustomMin { get; set; } = -6;
    public int CustomMax { get; set; } = 6;
    public bool LowLatency { get; set; }
    public bool EnergySlider { get; set; }
    public int BassBoostLevels { get; set; }
    public bool BudsBattery { get; set; }
    public string? Note { get; set; }
}

/// What the physical Energy Slider on the CMF Headphone Pro adjusts.
public enum SliderMode : byte { Bass = 0x23, Treble = 0x24 }

/// Live state read from the headphone.
public sealed class DeviceState
{
    public int? Battery { get; set; }
    public bool BatteryApprox { get; set; }
    public bool Charging { get; set; }
    public int? BatteryLeft { get; set; }
    public int? BatteryRight { get; set; }
    public int? BatteryCase { get; set; }
    public int? Noise { get; set; }
    public int? EqPreset { get; set; }
    public List<int> CustomBands { get; set; } = new();
    public bool? LowLatency { get; set; }
    public SliderMode? Slider { get; set; }
    public bool BassOn { get; set; }
    public int BassLevel { get; set; } = 1;
    public string? Firmware { get; set; }
}

public interface IHeadphoneDriver
{
    /// RFCOMM service UUIDs to look for, in priority order.
    IReadOnlyList<Guid> ServiceUuids { get; }
    Capabilities Caps { get; }

    List<Step> Refresh();
    List<Step> Poll() => Refresh();
    void Receive(byte[] bytes, DeviceState state);

    List<Step> SetNoise(int id);
    List<Step> SetEq(int id);
    List<Step> SetCustomEq(IReadOnlyList<int> bands) => new();
    List<Step> SetLowLatency(bool on) => new();
    List<Step> SetSlider(SliderMode mode) => new();
    List<Step> SetBassBoost(bool on, int level) => new();
}

/// All known drivers. The first one that claims a device name wins.
public static class DriverRegistry
{
    public static IHeadphoneDriver? ForDeviceName(string name)
    {
        if (NothingDriver.ModelFor(name) is { } n) return new NothingDriver(n);
        if (SoundcoreDriver.ModelFor(name) is { } s) return new SoundcoreDriver(s);
        if (RealmeDriver.ModelFor(name) is { } r) return new RealmeDriver(r);
        return null;
    }
}

public static class Bytes
{
    public static ushort Crc16Modbus(IEnumerable<byte> data)
    {
        ushort crc = 0xFFFF;
        foreach (var b in data)
        {
            crc ^= b;
            for (var i = 0; i < 8; i++) crc = (crc & 1) != 0 ? (ushort)((crc >> 1) ^ 0xA001) : (ushort)(crc >> 1);
        }
        return crc;
    }

    public static byte[] LeFloat(float f) => BitConverter.IsLittleEndian
        ? BitConverter.GetBytes(f)
        : BitConverter.GetBytes(f).Reverse().ToArray();

    public static float LeFloat(IReadOnlyList<byte> p, int o)
    {
        if (o + 3 >= p.Count) return 0;
        var bits = p[o] | p[o + 1] << 8 | p[o + 2] << 16 | p[o + 3] << 24;
        return BitConverter.Int32BitsToSingle(bits);
    }

    public static byte[] Hex(string s) =>
        s.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(x => Convert.ToByte(x, 16)).ToArray();

    public static string ToHex(IEnumerable<byte> b) => string.Join(" ", b.Select(x => x.ToString("X2")));
}
