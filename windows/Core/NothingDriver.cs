// Nothing / CMF headphones and earbuds. Mirrors Sources/NothingDriver.swift.
// References: BudsLink + Bluetooth-Battery-Meter (maniacx), ear-web (radiance-project), earctl (DaanHessen).

namespace HeadphoneCatalyst.Core;

public sealed record NothingModel(
    string Id,
    string Name,                         // device-name suffix
    bool Buds = true,
    NothingNoise? Noise = null,          // null = default (levels incl. adaptive)
    bool ListeningEq = false,
    byte? Dirac = 0x00,
    bool CustomEq = true,
    bool LowLatency = true,
    int BassLevels = 0,
    bool BassThreeStage = false,
    bool EnergySlider = false,
    bool Verified = false);

public abstract record NothingNoise
{
    public sealed record None : NothingNoise;
    public sealed record Single(byte Off, byte Anc, byte? Transparency) : NothingNoise;
    public sealed record Levels(bool Low, bool Mid, bool Adaptive) : NothingNoise;
}

public sealed class NothingDriver : IHeadphoneDriver
{
    static readonly NothingNoise.Single SingleAnc = new(0x05, 0x04, 0x07);

    public static readonly IReadOnlyList<NothingModel> Models = new List<NothingModel>
    {
        new("B175", "CMF Headphone Pro", Buds: false, ListeningEq: true, EnergySlider: true, Verified: true),
        new("B170", "Nothing Headphone (1)", Buds: false, BassLevels: 5),
        new("B198", "Nothing Headphone (a)", Buds: false, BassLevels: 3),
        new("B164", "Neckband Pro", Buds: false, BassLevels: 5),
        new("B171", "Nothing Ear", BassLevels: 5),
        new("B173", "Nothing Ear (3)", BassLevels: 5),
        new("B190", "Nothing Ear (3a)"),
        new("B183", "Nothing Ear (a)"),
        new("B155", "Ear (2)"),
        new("B181", "Nothing ear (1)", Noise: new NothingNoise.Levels(true, false, false), CustomEq: false),
        new("B174", "Nothing Ear (open)", Noise: new NothingNoise.None()),
        new("B157", "Ear (Stick)", Noise: new NothingNoise.None()),
        new("B163", "Buds Pro", Noise: new NothingNoise.Levels(true, true, false)),
        new("B184", "CMF Buds 2 Plus", ListeningEq: true, Dirac: null, BassLevels: 5),
        new("B185", "CMF Buds 2a", Noise: SingleAnc, ListeningEq: true, Dirac: 0x07, BassLevels: 5),
        new("B179", "CMF Buds 2", ListeningEq: true, BassLevels: 5),
        new("B172", "CMF Buds Pro 2", ListeningEq: true, BassLevels: 5),
        new("B193", "CMF Buds Neo", Noise: SingleAnc, ListeningEq: true),
        new("B168", "CMF Buds", Noise: SingleAnc, ListeningEq: true, BassLevels: 5),
    };

    /// Matches by device-name suffix (longest first). Unknown "Nothing …"/"CMF …" devices get a generic profile.
    public static NothingModel? ModelFor(string name)
    {
        var m = Models.OrderByDescending(x => x.Name.Length).FirstOrDefault(x => name.EndsWith(x.Name, StringComparison.Ordinal));
        if (m != null) return m;
        if (name.StartsWith("Nothing") || name.StartsWith("CMF"))
            return new NothingModel("?", name, Buds: !name.Contains("Headphone"));
        return null;
    }

    public IReadOnlyList<Guid> ServiceUuids { get; } = new[] { Guid.Parse("aeac4a03-dff5-498f-843a-34487cf133eb") };
    public Capabilities Caps { get; }

    readonly NothingModel m;
    readonly NothingNoise noise;
    byte seq;
    readonly List<byte> rx = new();
    byte[]? customPayload;            // last custom EQ read from the device
    int[] bandOrder = Array.Empty<int>();
    static readonly byte[] SliderSlot = { 0x06, 0x05, 0x01 };

    const ushort FirmwareGet = 0xC042, Firmware = 0x4042;
    const ushort BatteryGet = 0xC007, BatteryPush = 0xE001, BatteryRet = 0x4007;
    const ushort AncGet = 0xC01E, AncSet = 0xF00F, AncPush = 0xE003, AncRet = 0x401E;
    const ushort EqGet = 0xC01F, EqSet = 0xF010, EqRet = 0x401F;
    const ushort LmGet = 0xC050, LmSet = 0xF01D, LmRet = 0x4050;
    const ushort CustomGet = 0xC044, CustomSet = 0xF041, CustomRet = 0x4044;
    const ushort LatencyGet = 0xC041, LatencySet = 0xF040, LatencyRet = 0x4041, LatencyPush = 0x7040;
    const ushort BassGet = 0xC04E, BassSet = 0xF051, BassRet = 0x404E, BassPush = 0x7051;
    const ushort GestureGet = 0xC018, GestureSet = 0xF003, GestureRet = 0x4018;

    public NothingDriver(NothingModel model)
    {
        m = model;
        noise = model.Noise ?? new NothingNoise.Levels(true, true, true);
        var c = new Capabilities { ModelName = model.Name, BudsBattery = model.Buds };
        switch (noise)
        {
            case NothingNoise.Single s:
                c.NoiseButtons.Add(new Option(s.Off, "Off", "speaker"));
                if (s.Transparency is { } t) c.NoiseButtons.Add(new Option(t, "Transparency", "ear"));
                c.NoiseButtons.Add(new Option(s.Anc, "Noise Cancel", "anc"));
                c.AncButtonId = s.Anc;
                break;
            case NothingNoise.Levels l:
                c.NoiseButtons.Add(new Option(0x05, "Off", "speaker"));
                c.NoiseButtons.Add(new Option(0x07, "Transparency", "ear"));
                if (l.Adaptive) c.NoiseButtons.Add(new Option(0x04, "Adaptive", "adaptive"));
                c.NoiseButtons.Add(new Option(0x01, "Noise Cancel", "anc"));
                c.AncButtonId = 0x01;
                if (l.Low) c.AncLevels.Add(new Option(0x03, "Low"));
                if (l.Mid) c.AncLevels.Add(new Option(0x02, "Mid"));
                c.AncLevels.Add(new Option(0x01, "High"));
                break;
        }
        if (model.ListeningEq)
        {
            if (model.Dirac is { } d) c.EqPresets.Add(new Option(d, "Dirac Opteo"));
            c.EqPresets.AddRange(new[] { new Option(3, "Pop"), new Option(1, "Rock"), new Option(5, "Classical"),
                                         new Option(2, "Electronic"), new Option(4, "Enhance Vocals") });
            if (model.CustomEq) { c.EqPresets.Add(new Option(6, "Custom")); c.CustomPresetId = 6; }
        }
        else
        {
            c.EqPresets.AddRange(new[] { new Option(0, "Balanced"), new Option(1, "Voice"),
                                         new Option(2, "More Treble"), new Option(3, "More Bass") });
            if (model.CustomEq) { c.EqPresets.Add(new Option(5, "Custom")); c.CustomPresetId = 5; }
        }
        if (model.CustomEq) c.CustomBands = new List<string> { "Bass", "Mid", "Treble" };
        c.LowLatency = model.LowLatency;
        c.EnergySlider = model.EnergySlider;
        c.BassBoostLevels = model.BassLevels;
        if (!model.Verified) c.Note = "Features for this model come from community docs and haven't been tested yet.";
        Caps = c;
    }

    Step Packet(ushort type, params byte[] payload)
    {
        seq = seq >= 250 ? (byte)1 : (byte)(seq + 1);
        var p = new List<byte> { 0x55, 0x60, 0x01, (byte)(type & 0xFF), (byte)(type >> 8), (byte)payload.Length, 0x00, seq };
        p.AddRange(payload);
        var crc = Bytes.Crc16Modbus(p);
        p.Add((byte)(crc & 0xFF)); p.Add((byte)(crc >> 8));
        return new Step.Send(p.ToArray());
    }

    public List<Step> Refresh()
    {
        var s = new List<Step> { Packet(FirmwareGet), Packet(BatteryGet) };
        if (noise is not NothingNoise.None) s.Add(Packet(AncGet));
        s.Add(Packet(m.ListeningEq ? LmGet : EqGet));
        if (m.CustomEq) s.Add(Packet(CustomGet));
        if (m.LowLatency) s.Add(Packet(LatencyGet));
        if (m.BassLevels > 0) s.Add(Packet(BassGet));
        if (m.EnergySlider) s.Add(Packet(GestureGet));
        return s;
    }

    public List<Step> Poll() => new() { Packet(BatteryGet) };

    public List<Step> SetNoise(int id) =>
        new() { Packet(AncSet, 0x01, (byte)id, 0x00), new Step.Wait(0.6), Packet(AncGet) };

    public List<Step> SetEq(int id)
    {
        var s = m.ListeningEq
            ? new List<Step> { Packet(LmSet, (byte)id, 0x00), Packet(LmGet) }
            : new List<Step> { Packet(EqSet, (byte)id, 0x00), Packet(EqGet) };
        if (id == Caps.CustomPresetId) s.Add(Packet(CustomGet));
        return s;
    }

    public List<Step> SetCustomEq(IReadOnlyList<int> bands)
    {
        if (customPayload is null || bandOrder.Length != bands.Count) return new() { Packet(CustomGet) };
        var p = (byte[])customPayload.Clone();
        var gains = bands.Select(b => (float)Math.Clamp(b, -6, 6)).ToArray();
        for (var i = 0; i < bandOrder.Length; i++)
            Bytes.LeFloat(gains[i]).CopyTo(p, 6 + bandOrder[i] * 13);
        var peak = gains.Select(g => Math.Abs(g)).DefaultIfEmpty(0f).Max();
        (peak == 0 ? new byte[] { 0x00, 0x00, 0x00, 0x80 } : Bytes.LeFloat(-peak)).CopyTo(p, 1);
        var s = new List<Step> { Packet(CustomSet, p) };
        if (Caps.CustomPresetId is { } c) s.AddRange(SetEq(c)); else s.Add(Packet(CustomGet));
        return s;
    }

    public List<Step> SetLowLatency(bool on) =>
        new() { Packet(LatencySet, on ? (byte)0x01 : (byte)0x02, 0x00), Packet(LatencyGet) };

    public List<Step> SetSlider(SliderMode mode) =>
        new() { Packet(GestureSet, 0x01, SliderSlot[0], SliderSlot[1], SliderSlot[2], (byte)mode), Packet(GestureGet) };

    public List<Step> SetBassBoost(bool on, int level)
    {
        var wire = m.BassThreeStage ? new byte[] { 0, 5, 10 }[Math.Clamp(level - 1, 0, 2)] : (byte)(level * 2);
        return new() { Packet(BassSet, on ? (byte)1 : (byte)0, wire), Packet(BassGet) };
    }

    public void Receive(byte[] bytes, DeviceState s)
    {
        rx.AddRange(bytes);
        while (true)
        {
            var i = rx.IndexOf(0x55);
            if (i < 0) { rx.Clear(); break; }
            if (i > 0) rx.RemoveRange(0, i);
            if (rx.Count < 8) break;
            var control = rx[1] | rx[2] << 8;
            var len = rx[5] | rx[6] << 8;
            var total = 8 + len + ((control & 0x20) != 0 ? 2 : 0);
            if (rx.Count < total) break;
            var type = (ushort)(rx[3] | rx[4] << 8);
            var p = rx.GetRange(8, len).ToArray();
            rx.RemoveRange(0, total);
            Handle(type, p, s);
        }
        if (rx.Count > 4096) rx.Clear();
    }

    void Handle(ushort type, byte[] p, DeviceState s)
    {
        switch (type)
        {
            case BatteryRet or BatteryPush:
                if (p.Length == 0) return;
                for (var i = 0; i < p[0]; i++)
                {
                    var o = 1 + i * 2;
                    if (o + 1 >= p.Length) break;
                    int level = p[o + 1] & 0x7F; var charging = (p[o + 1] & 0x80) != 0;
                    switch (p[o])
                    {
                        case 0x02: s.BatteryLeft = level; break;
                        case 0x03: s.BatteryRight = level; break;
                        case 0x04: s.BatteryCase = level; break;
                        case 0x06: s.Battery = level; s.Charging = charging; break;
                    }
                }
                if (m.Buds) s.Battery = new[] { s.BatteryLeft, s.BatteryRight }.Where(x => x != null).Min();
                break;
            case AncRet or AncPush:
                if (p.Length >= 2) s.Noise = p[1];
                break;
            case EqRet:
                if (!m.ListeningEq && p.Length > 0) s.EqPreset = p[0];
                break;
            case LmRet:
                if (m.ListeningEq && p.Length > 0) s.EqPreset = p[0];
                break;
            case CustomRet:
                ParseCustom(p, s);
                break;
            case LatencyRet or LatencyPush:
                if (p.Length > 0) s.LowLatency = p[0] == 0x01;
                break;
            case BassRet or BassPush:
                if (p.Length >= 2)
                {
                    s.BassOn = p[0] == 0x01;
                    if (m.BassThreeStage) s.BassLevel = Math.Max(0, Array.IndexOf(new byte[] { 0, 5, 10 }, p[1])) + 1;
                    else if (p[1] > 0) s.BassLevel = Math.Clamp(p[1] / 2, 1, Math.Max(1, m.BassLevels));
                }
                break;
            case GestureRet:
                if (p.Length == 0) return;
                for (var i = 0; i < p[0]; i++)
                {
                    var o = 1 + i * 4;
                    if (o + 3 >= p.Length) break;
                    if (p[o] == SliderSlot[0] && p[o + 1] == SliderSlot[1] && p[o + 2] == SliderSlot[2]
                        && Enum.IsDefined(typeof(SliderMode), p[o + 3]))
                        s.Slider = (SliderMode)p[o + 3];
                }
                break;
            case Firmware:
                s.Firmware = System.Text.Encoding.ASCII.GetString(p);
                break;
        }
    }

    /// [bandCount][total f32] then per band [filter][gain f32][freq f32][Q f32]; bands sorted by frequency.
    void ParseCustom(byte[] p, DeviceState s)
    {
        if (p.Length < 1 || p[0] < 1 || p.Length < 5 + p[0] * 13) return;
        var bands = Enumerable.Range(0, p[0])
            .Select(i => (Index: i, Gain: Bytes.LeFloat(p, 6 + i * 13), Freq: Bytes.LeFloat(p, 10 + i * 13)))
            .OrderBy(b => b.Freq).ToList();
        customPayload = p;
        bandOrder = bands.Select(b => b.Index).ToArray();
        s.CustomBands = bands.Select(b => (int)Math.Round(b.Gain)).ToList();
    }
}
