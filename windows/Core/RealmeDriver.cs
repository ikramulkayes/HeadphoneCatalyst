// realme earbuds (realme Link protocol, shared with OPPO / OnePlus). Mirrors Sources/RealmeDriver.swift.
// Reference: BudsLink opoBuds (maniacx, GPL-3.0). Reading state confirmed on a realme Buds T300.
//
// Frame: AA [7 + payloadLen] 00 00 [cmd u16 LE] [seq] [payloadLen u16 LE] [payload]  (no checksum)

namespace HeadphoneCatalyst.Core;

public sealed record RealmeModel(string Name, bool Buds = true, bool AncLevels = false, bool Verified = false);

public sealed class RealmeDriver : IHeadphoneDriver
{
    public static readonly IReadOnlyList<RealmeModel> Models = new List<RealmeModel>
    {
        new("Buds T300", Verified: true),
        new("Buds Air 7 Pro", AncLevels: true),
        new("Buds Air 7", AncLevels: true),
        new("Buds Air 8", AncLevels: true),
        new("Buds Wireless 5 ANC", Buds: false, AncLevels: true),
        new("Buds Wireless 3", Buds: false),
    };

    public static RealmeModel? ModelFor(string name)
    {
        var l = name.ToLowerInvariant();
        if (!l.StartsWith("realme")) return null;
        return Models.OrderByDescending(m => m.Name.Length).FirstOrDefault(m => l.EndsWith(m.Name.ToLowerInvariant()));
    }

    public IReadOnlyList<Guid> ServiceUuids { get; } = new[] { Guid.Parse("0000079a-d102-11e1-9b23-00025b00a5a5") };
    public Capabilities Caps { get; }

    readonly RealmeModel m;
    byte seq;
    readonly List<byte> rx = new();

    const ushort Handshake = 0x0100, Version = 0x0105, Battery = 0x0106, Anc = 0x010C, Eq = 0x010F;
    const ushort RegisterEvents = 0x0205, Event = 0x0204, EqNotify = 0x0504, SetAnc = 0x0404, SetEqCmd = 0x0406;
    const int Off = 0x01, Transparency = 0x02, Low = 0x04, High = 0x08, Mid = 0x10, Auto = 0x20;

    public RealmeDriver(RealmeModel model)
    {
        m = model;
        var c = new Capabilities { ModelName = "realme " + model.Name, BudsBattery = model.Buds };
        c.NoiseButtons.Add(new Option(Off, "Off", "speaker"));
        c.NoiseButtons.Add(new Option(Transparency, "Transparency", "ear"));
        if (model.AncLevels)
        {
            c.NoiseButtons.Add(new Option(Auto, "Adaptive", "adaptive"));
            c.AncLevels = new List<Option> { new(Low, "Low"), new(Mid, "Mid"), new(High, "High") };
        }
        c.NoiseButtons.Add(new Option(High, "Noise Cancel", "anc"));
        c.AncButtonId = High;
        c.EqPresets = new List<Option> { new(0, "Balanced"), new(1, "Deep Bass"), new(2, "Vocal"), new(3, "Clear Bass") };
        c.Note = model.Verified
            ? "Battery and current settings are confirmed on this model; changing noise mode and EQ hasn't been tested yet."
            : "Features for this model come from community docs and haven't been tested yet.";
        Caps = c;
    }

    Step Packet(ushort cmd, params byte[] payload)
    {
        seq = seq >= 250 ? (byte)1 : (byte)(seq + 1);
        var n = payload.Length;
        var p = new List<byte> { 0xAA, (byte)(7 + n), 0x00, 0x00, (byte)(cmd & 0xFF), (byte)(cmd >> 8), seq, (byte)(n & 0xFF), (byte)(n >> 8) };
        p.AddRange(payload);
        return new Step.Send(p.ToArray());
    }

    public List<Step> Refresh() => new()
    {
        Packet(Handshake),
        Packet(RegisterEvents, 0x06, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06),  // battery, in-ear, noise mode, …
        Packet(Version), Packet(Battery), Packet(Anc, 0x01, 0x01), Packet(Eq),
    };

    public List<Step> Poll() => new() { Packet(Battery) };

    public List<Step> SetNoise(int id) =>
        new() { Packet(SetAnc, 0x01, 0x01, (byte)id), new Step.Wait(0.6), Packet(Anc, 0x01, 0x01) };

    public List<Step> SetEq(int id) => new() { Packet(SetEqCmd, (byte)id), Packet(Eq) };

    public void Receive(byte[] bytes, DeviceState s)
    {
        rx.AddRange(bytes);
        while (true)
        {
            var i = rx.IndexOf(0xAA);
            if (i < 0) { rx.Clear(); break; }
            if (i > 0) rx.RemoveRange(0, i);
            if (rx.Count < 9) break;
            var total = rx[1] + 2;
            if (total < 9) { rx.RemoveAt(0); continue; }
            if (rx.Count < total) break;
            var f = rx.GetRange(0, total).ToArray();
            rx.RemoveRange(0, total);
            var cmd = (ushort)(f[4] | f[5] << 8);
            var len = Math.Min(f[7] | f[8] << 8, total - 9);
            Handle(cmd, f[9..(9 + len)], s);
        }
        if (rx.Count > 4096) rx.Clear();
    }

    void Handle(ushort cmd, byte[] p, DeviceState s)
    {
        switch (cmd)
        {
            case Version | 0x8000:
                if (p.Length > 2 && p[0] == 0x00)
                {
                    var text = System.Text.Encoding.UTF8.GetString(p, 2, p.Length - 2);
                    s.Firmware = text.Split(',').FirstOrDefault(x => x.Split('.').Length >= 2 && x.All(ch => char.IsDigit(ch) || ch == '.'));
                }
                break;
            case Battery | 0x8000:
                if (p.Length > 0 && p[0] == 0x00) ParseBattery(p[1..], s);
                break;
            case Anc | 0x8000:
                if (p.Length >= 4 && p[0] == 0x00 && p[1] == 0x01) s.Noise = p[3];
                break;
            case Eq | 0x8000:
                if (p.Length >= 2 && p[0] == 0x00) s.EqPreset = p[1];
                break;
            case EqNotify:
                if (p.Length > 0) s.EqPreset = p.Length >= 2 && p[0] == 0x00 ? p[1] : p[0];
                break;
            case Event:
                if (p.Length == 0) break;
                var data = p[1..];
                if (p[0] == 0x01) ParseBattery(data, s);
                if (p[0] == 0x03 && data.Length >= 3 && data[0] == 0x01) s.Noise = data[2];
                break;
        }
    }

    /// [count] then [component][level | 0x80 charging]; 1 = left, 2 = right, 3 = case (0 = not reported).
    void ParseBattery(byte[] b, DeviceState s)
    {
        if (b.Length == 0) return;
        for (var i = 0; i < b[0]; i++)
        {
            var o = 1 + i * 2;
            if (o + 1 >= b.Length) break;
            int level = b[o + 1] & 0x7F; var charging = (b[o + 1] & 0x80) != 0;
            switch (b[o])
            {
                case 1: s.BatteryLeft = level; if (!m.Buds) { s.Battery = level; s.Charging = charging; } break;
                case 2: s.BatteryRight = level; break;
                case 3: s.BatteryCase = level; break;
            }
        }
        if (m.Buds) s.Battery = new[] { s.BatteryLeft, s.BatteryRight }.Where(x => x is > 0).Min();
    }
}
