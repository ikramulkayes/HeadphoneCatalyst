// Soundcore (Anker) headphones: Space One (A3035). Mirrors Sources/SoundcoreDriver.swift.
// Protocol from OpenSCQ30 (Oppzippy, GPL-3.0). Tested on a Space One (firmware 05.94).
//
// Packet: [direction 5][command 2][total length u16 LE][body][checksum = byte sum]
//   to headphone: 08 EE 00 00 00      from headphone: 09 FF 00 00 01

namespace HeadphoneCatalyst.Core;

public sealed record SoundcoreModel(string Id, string Name, Func<string, bool> Matches);

public sealed class SoundcoreDriver : IHeadphoneDriver
{
    public static readonly IReadOnlyList<SoundcoreModel> Models = new List<SoundcoreModel>
    {
        // Space One Pro (A3062) uses a different state layout.
        new("A3035", "Soundcore Space One", n =>
        {
            var l = n.ToLowerInvariant();
            return l.Contains("space one") && !l.Contains("pro");
        }),
    };

    public static SoundcoreModel? ModelFor(string name) => Models.FirstOrDefault(m => m.Matches(name));

    public IReadOnlyList<Guid> ServiceUuids { get; }
    public Capabilities Caps { get; }

    readonly List<byte> rx = new();
    byte ambient = 2, manualNc = 5, adaptiveNc = 1, ncMode, wind, transparency = 5;

    const int Off = 100, Transparency = 101, Adaptive = 102, AncButton = 110;
    static int Manual(int level) => 110 + level;
    public const int CustomPreset = 0xFEFE;

    static readonly (int Id, string Name, int[] Bands)[] Presets =
    {
        (0, "Soundcore Signature", new[] { 0, 0, 0, 0, 0, 0, 0, 0 }),
        (1, "Acoustic", new[] { 40, 10, 20, 20, 40, 40, 40, 20 }),
        (0x7E7E, "Bass Booster", new[] { 40, 30, 10, 0, 0, 0, 0, 0 }),
        (3, "Bass Reducer", new[] { -40, -30, -10, 0, 0, 0, 0, 0 }),
        (4, "Classical", new[] { 30, 30, -20, -20, 0, 20, 30, 40 }),
        (5, "Podcast", new[] { -30, 20, 40, 40, 30, 20, 0, -20 }),
        (6, "Dance", new[] { 20, -30, -10, 10, 20, 20, 10, -30 }),
        (7, "Deep", new[] { 20, 10, 30, 30, 20, -20, -40, -50 }),
        (8, "Electronic", new[] { 30, 20, -20, 20, 10, 20, 30, 30 }),
        (9, "Flat", new[] { -20, -20, -10, 0, 0, 0, -20, -20 }),
        (10, "Hip-Hop", new[] { 20, 30, -10, -10, 20, -10, 20, 30 }),
        (11, "Jazz", new[] { 20, 20, -20, -20, 0, 20, 30, 40 }),
        (12, "Latin", new[] { 0, 0, -20, -20, -20, 0, 30, 50 }),
        (13, "Lounge", new[] { -10, 20, 40, 30, 0, -20, 20, 10 }),
        (14, "Piano", new[] { 0, 30, 30, 20, 40, 50, 30, 40 }),
        (15, "Pop", new[] { -10, 10, 30, 30, 10, -10, -20, -30 }),
        (16, "R&B", new[] { 60, 20, -20, -20, 20, 30, 30, 40 }),
        (17, "Rock", new[] { 30, 20, -10, -10, 10, 30, 40, 50 }),
        (18, "Small Speakers", new[] { 40, 30, 10, 0, -20, -30, -40, -40 }),
        (19, "Spoken Word", new[] { -30, -20, 10, 20, 20, 10, 0, -30 }),
        (20, "Treble Booster", new[] { -20, -20, -20, -10, 10, 20, 20, 40 }),
        (21, "Treble Reducer", new[] { 0, 0, 0, -20, -30, -40, -40, -60 }),
    };

    public SoundcoreDriver(SoundcoreModel model)
    {
        // Vendor UUID 0CF12D31-FAC3-4553-BD80-D6832E7Bxxxx (last digits = model number), then serial port.
        ServiceUuids = new[]
        {
            Guid.Parse($"0cf12d31-fac3-4553-bd80-d6832e7b{model.Id[1..].ToLowerInvariant()}"),
            Guid.Parse("00001101-0000-1000-8000-00805f9b34fb"),
        };
        var c = new Capabilities { ModelName = model.Name };
        c.NoiseButtons.AddRange(new[]
        {
            new Option(Off, "Off", "speaker"), new Option(Transparency, "Transparency", "ear"),
            new Option(Adaptive, "Adaptive", "adaptive"), new Option(AncButton, "Noise Cancel", "anc"),
        });
        c.AncButtonId = AncButton;
        c.AncLevels = Enumerable.Range(1, 5).Select(i => new Option(Manual(i), i.ToString())).ToList();
        c.EqPresets = Presets.Select(p => new Option(p.Id, p.Name)).Append(new Option(CustomPreset, "Custom")).ToList();
        c.CustomPresetId = CustomPreset;
        c.CustomBands = new List<string> { "100", "200", "400", "800", "1.6k", "3.2k", "6.4k", "12.8k" };
        Caps = c;
    }

    static Step Packet(byte c1, byte c2, params byte[] body)
    {
        var total = 5 + 2 + 2 + body.Length + 1;
        var p = new List<byte> { 0x08, 0xEE, 0x00, 0x00, 0x00, c1, c2, (byte)(total & 0xFF), (byte)(total >> 8) };
        p.AddRange(body);
        p.Add((byte)p.Sum(b => (int)b));
        return new Step.Send(p.ToArray());
    }

    static Step RequestState => Packet(0x01, 0x01);

    public List<Step> Refresh() => new() { RequestState };
    public List<Step> Poll() => new() { RequestState };

    Step ModePacket() =>
        Packet(0x06, 0x81, ambient, (byte)(manualNc << 4 | adaptiveNc), ambient, ncMode, wind, transparency);

    /// Walk through valid states: change NC mode only while in NC, manual level only in manual mode.
    public List<Step> SetNoise(int id)
    {
        var s = new List<Step>();
        switch (id)
        {
            case Off: ambient = 2; s.Add(ModePacket()); break;
            case Transparency: ambient = 1; s.Add(ModePacket()); break;
            case Adaptive:
                if (ambient != 0) { ambient = 0; s.Add(ModePacket()); }
                ncMode = 1; s.Add(ModePacket());
                break;
            default:
                var level = (byte)Math.Clamp(id - 110, 1, 5);
                if (ambient != 0) { ambient = 0; s.Add(ModePacket()); }
                if (ncMode != 0) { ncMode = 0; s.Add(ModePacket()); }
                if (manualNc != level || s.Count == 0) { manualNc = level; s.Add(ModePacket()); }   // skip if already sent
                break;
        }
        s.Add(new Step.Wait(0.5)); s.Add(RequestState);
        return s;
    }

    public List<Step> SetEq(int id)
    {
        // Custom is applied by the app with the current band values (SetCustomEq).
        var preset = Presets.FirstOrDefault(p => p.Id == id);
        if (preset.Bands is null) return new();
        return new() { EqPacket(id, preset.Bands, custom: false), new Step.Wait(0.3), RequestState };
    }

    public List<Step> SetCustomEq(IReadOnlyList<int> bands)
    {
        var tenths = bands.Take(8).Select(b => Math.Clamp(b * 10, -60, 60)).ToArray();
        return new() { EqPacket(CustomPreset, tenths, custom: true), new Step.Wait(0.3), RequestState };
    }

    /// 03 87: [preset u16 LE][genre u16][10 bands][HearID (disabled)…][10 DRC bands][00]
    static Step EqPacket(int id, int[] bands, bool custom)
    {
        var ten = bands.Concat(custom ? new[] { 0, 0 } : new[] { 0, -120 });
        var body = new List<byte> { (byte)(id & 0xFF), (byte)(id >> 8 & 0xFF), 0x00, 0x00 };
        body.AddRange(ten.Select(v => (byte)Math.Clamp(v + 120, 0, 255)));
        body.AddRange(new byte[] { 0xFF, 0xFF, 0x00 });
        body.AddRange(Enumerable.Repeat((byte)0xFF, 9)); body.Add(0x00);
        body.AddRange(new byte[] { 0x00, 0x00, 0x00, 0x00, 0x00 });
        body.AddRange(Enumerable.Repeat((byte)0xFF, 9)); body.Add(0x00);
        body.AddRange(Drc(bands).Select(v => (byte)Math.Clamp(v + 120, 0, 255)));
        body.Add(0x00);
        return Packet(0x03, 0x87, body.ToArray());
    }

    /// Soundcore's "DRC" pre-processing of the first 8 bands (ported from OpenSCQ30 apply_drc).
    /// Input and output in tenths of dB; returns 10 bands.
    public static int[] Drc(IReadOnlyList<int> tenths)
    {
        var a = tenths.Take(8).Select(v => v / 10.0).ToArray();
        const double s = 0.85, l = 0.95;
        double lowsSub = a[2] * 0.81 * s, highsSub = a[5] * 0.81 * s;
        double[][] k =
        {
            new[] { 1.26, -0.71 * s, 0.177, -0.0494, 0.0345, -0.0197, 0.0075, -0.00217 },
            new[] { -0.71 * s, 1.73 * l, 0, 0.204, -0.068, 0.045, -0.0235, 0.0075 },
            new[] { 0.177, -0.81 * s, 1.73 * l, -0.81 * s, 0.208, -0.07, 0.045, -0.0197 },
            new[] { -0.0494, 0.204, 0, 1.73 * l, -0.82 * s, 0.208, -0.068, 0.0345 },
            new[] { 0.0345, -0.068, 0.208, -0.82 * s, 1.73 * l, 0, 0.204, -0.0494 },
            new[] { -0.0197, 0.045, -0.07, 0.208, -0.81 * s, 1.73 * l, -0.81 * s, 0.177 },
            new[] { 0.0075, -0.0235, 0.045, -0.068, 0.204, 0, 1.83 * l, -0.71 * s },
            new[] { -0.00217, 0.0075, -0.0197, 0.0345, -0.0494, 0.177, -0.71 * s, 1.5 },
        };
        var o = new int[10];
        for (var row = 0; row < 8; row++)
        {
            double acc = 0;
            for (var i = 0; i < a.Length; i++)
            {
                if ((row == 1 || row == 3) && i == 2) acc -= lowsSub;
                else if ((row == 4 || row == 6) && i == 5) acc -= highsSub;
                else acc += a[i] * k[row][i];
            }
            // Swift's .rounded() rounds half away from zero.
            o[row] = (int)Math.Round(acc / 10 * 10, MidpointRounding.AwayFromZero);
        }
        o[8] = 0; o[9] = -120;
        return o;
    }

    public void Receive(byte[] bytes, DeviceState s)
    {
        rx.AddRange(bytes);
        while (rx.Count >= 10)
        {
            var start = FindHeader();
            if (start < 0) { rx.Clear(); return; }
            if (start > 0) rx.RemoveRange(0, start);
            if (rx.Count < 10) return;
            var total = rx[7] | rx[8] << 8;
            if (total < 10 || total >= 2048) { rx.RemoveAt(0); continue; }
            if (rx.Count < total) return;
            var pkt = rx.GetRange(0, total).ToArray();
            rx.RemoveRange(0, total);
            var sum = (byte)pkt.Take(total - 1).Sum(b => (int)b);
            if (sum != pkt[^1]) continue;
            Handle(pkt[5], pkt[6], pkt[9..(total - 1)], s);
        }
    }

    int FindHeader()
    {
        for (var i = 0; i + 5 <= rx.Count; i++)
            if (rx[i] == 0x09 && rx[i + 1] == 0xFF && rx[i + 2] == 0 && rx[i + 3] == 0 && rx[i + 4] == 0x01) return i;
        return -1;
    }

    void Handle(byte c1, byte c2, byte[] b, DeviceState s)
    {
        if (c1 == 0x01 && c2 == 0x01 && b.Length >= 75)
        {
            s.Battery = Math.Min(100, b[0] * 20); s.BatteryApprox = true;
            s.Firmware = System.Text.Encoding.ASCII.GetString(b, 2, 5);
            s.EqPreset = b[23] | b[24] << 8;
            s.CustomBands = Enumerable.Range(25, 8).Select(i => (int)Math.Round((b[i] - 120) / 10.0, MidpointRounding.AwayFromZero)).ToList();
            ApplyModes(b[69..75], s);
        }
        else if (c1 == 0x01 && c2 == 0x03 && b.Length > 0)
        {
            s.Battery = Math.Min(100, b[0] * 20); s.BatteryApprox = true;
        }
        else if (c1 == 0x06 && c2 == 0x01 && b.Length >= 6)
        {
            ApplyModes(b[..6], s);
        }
    }

    /// [ambient][manual<<4 | adaptive][ambient][ncMode][wind][transparency]
    void ApplyModes(byte[] b, DeviceState s)
    {
        ambient = b[0];
        manualNc = (byte)Math.Clamp(b[1] >> 4, 1, 5);
        adaptiveNc = (byte)Math.Clamp(b[1] & 0x0F, 1, 5);
        ncMode = b[3]; wind = b[4];
        transparency = (byte)Math.Clamp((int)b[5], 1, 5);
        s.Noise = ambient switch
        {
            1 => Transparency,
            2 => Off,
            _ => ncMode == 1 ? Adaptive : Manual(manualNc),
        };
    }
}
