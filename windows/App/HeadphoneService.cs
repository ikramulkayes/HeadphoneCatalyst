// Finds a connected headphone, picks the driver for its brand/model, keeps a live control
// connection (Bluetooth RFCOMM via Windows' Bluetooth API) and exposes state to the UI.
// Windows counterpart of Sources/HeadphoneModel.swift + DeviceList.swift. Everything runs on the
// UI thread (WinRT awaits resume there).

using HeadphoneCatalyst.Core;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Devices.Enumeration;
using Windows.Networking.Sockets;
using Windows.Storage.Streams;

namespace HeadphoneCatalyst.App;

public sealed record KnownHeadphone(string Id, string Name, bool Connected, bool Supported, int? Battery, bool IsBuds);

public sealed class HeadphoneService
{
    public static HeadphoneService Shared { get; } = new();

    public event Action? Changed;

    public string DeviceName { get; private set; } = "Headphones";
    public string Status { get; private set; } = "Searching…";
    public bool IsLinked { get; private set; }
    public bool IsSupported { get; private set; }
    public bool ControlsBusy { get; private set; }
    public Capabilities Caps { get; private set; } = new();
    public DeviceState State { get; private set; } = new();
    public int? LastAncLevel { get; private set; }
    public string? CurrentId => device?.DeviceId;
    public IReadOnlyList<KnownHeadphone> Devices { get; private set; } = Array.Empty<KnownHeadphone>();

    IHeadphoneDriver? driver;
    BluetoothDevice? device;
    StreamSocket? socket;
    DataWriter? writer;
    CancellationTokenSource? readCts;
    bool connecting;
    int openFailures;
    readonly Queue<Step> queue = new();
    bool draining;
    DateTime lastReceive = DateTime.MinValue;
    System.Windows.Threading.DispatcherTimer? timer;
    readonly HashSet<ulong> watched = new();

    const string BatteryKey = "{104EA319-6EE2-4701-BD47-8DDBF425BBE5} 2";   // DEVPKEY_Bluetooth_Battery

    public void Start()
    {
        timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        timer.Tick += async (_, _) => await TickAsync();
        timer.Start();
        // After the PC wakes, check the link straight away (a dead link is caught by the reply check).
        Microsoft.Win32.SystemEvents.PowerModeChanged += (_, e) =>
        {
            if (e.Mode == Microsoft.Win32.PowerModes.Resume)
                System.Windows.Application.Current?.Dispatcher.InvokeAsync(async () => { await Task.Delay(3000); await TickAsync(); });
        };
        _ = TickAsync();
    }

    async Task TickAsync()
    {
        await ReloadDevicesAsync();
        if (socket == null) await ConnectAsync();
        else if (driver != null) Enqueue(driver.Poll());
        await ApplySystemBatteryAsync();
    }

    void Notify() => Changed?.Invoke();

    // MARK: Paired headphones

    async Task<List<BluetoothDevice>> PairedAudioAsync()
    {
        var result = new List<BluetoothDevice>();
        var infos = await DeviceInformation.FindAllAsync(BluetoothDevice.GetDeviceSelectorFromPairingState(true));
        foreach (var info in infos)
        {
            try
            {
                var d = await BluetoothDevice.FromIdAsync(info.Id);
                if (d == null || d.ClassOfDevice.MajorClass != BluetoothMajorClass.AudioVideo) continue;
                if (watched.Add(d.BluetoothAddress))
                    d.ConnectionStatusChanged += (_, _) => System.Windows.Application.Current.Dispatcher.InvokeAsync(OnConnectionChanged);
                result.Add(d);
            }
            catch { /* device vanished between listing and opening */ }
        }
        return result;
    }

    public async Task ReloadDevicesAsync()
    {
        var s = Settings.Current;
        var list = new List<KnownHeadphone>();
        foreach (var d in await PairedAudioAsync())
        {
            var connected = d.ConnectionStatus == BluetoothConnectionStatus.Connected;
            if (connected) s.LastUsed[d.DeviceId] = DateTime.UtcNow;
            var lower = d.Name.ToLowerInvariant();
            list.Add(new KnownHeadphone(d.DeviceId, d.Name, connected,
                DriverRegistry.ForDeviceName(d.Name) != null,
                connected ? await SystemBatteryAsync(d) : null,
                lower.Contains("buds") || lower.Contains(" ear") || lower.StartsWith("ear")));
        }
        Devices = list.OrderByDescending(x => x.Connected)
                      .ThenByDescending(x => s.LastUsed.TryGetValue(x.Id, out var t) ? t : DateTime.MinValue)
                      .ToList();
        s.Save();
        Notify();
    }

    async void OnConnectionChanged()
    {
        if (device != null && device.ConnectionStatus != BluetoothConnectionStatus.Connected)
        {
            Drop("Headphones not connected");
        }
        await Task.Delay(2000);   // let audio profiles settle
        await ReloadDevicesAsync();
        if (socket == null) await ConnectAsync();
    }

    /// Make this (connected) headphone the one the controls apply to.
    public async Task ControlAsync(string id)
    {
        Settings.Current.PreferredDevice = id;
        Settings.Current.LastUsed[id] = DateTime.UtcNow;
        Settings.Current.Save();
        if (device?.DeviceId == id) return;
        Drop("Switching…");
        await ConnectAsync();
    }

    // MARK: Connecting

    async Task<(BluetoothDevice Dev, IHeadphoneDriver? Drv)?> PickDeviceAsync()
    {
        var connected = (await PairedAudioAsync()).Where(d => d.ConnectionStatus == BluetoothConnectionStatus.Connected).ToList();
        var preferred = connected.FirstOrDefault(d => d.DeviceId == Settings.Current.PreferredDevice);
        if (preferred != null) return (preferred, DriverRegistry.ForDeviceName(preferred.Name));
        foreach (var d in connected)
            if (DriverRegistry.ForDeviceName(d.Name) is { } drv) return (d, drv);
        if (connected.Count == 0) return null;
        return (connected[0], (IHeadphoneDriver?)null);
    }

    public async Task ConnectAsync()
    {
        if (socket != null || connecting) return;
        connecting = true;
        try
        {
            var pick = await PickDeviceAsync();
            if (pick is not { } p)
            {
                device = null; driver = null; IsSupported = false; Caps = new(); State = new();
                DeviceName = "Headphones";
                SetUnlinked("Headphones not connected");
                return;
            }
            if (device?.DeviceId != p.Dev.DeviceId || (driver == null) != (p.Drv == null))
            {
                State = new(); LastAncLevel = null; openFailures = 0; ControlsBusy = false;
            }
            device = p.Dev; driver = p.Drv;
            DeviceName = p.Dev.Name;
            IsSupported = p.Drv != null;
            Caps = p.Drv?.Caps ?? new Capabilities { ModelName = p.Dev.Name };
            await ApplySystemBatteryAsync();
            if (p.Drv == null) { SetUnlinked("Connected · settings not supported for this model yet"); return; }

            if (!ControlsBusy) { Status = "Connecting…"; Notify(); }
            RfcommDeviceService? service = null;
            foreach (var uuid in p.Drv.ServiceUuids)
            {
                var r = await p.Dev.GetRfcommServicesForIdAsync(RfcommServiceId.FromUuid(uuid), BluetoothCacheMode.Uncached);
                if (r.Services.Count > 0) { service = r.Services[0]; break; }
            }
            if (service == null) { SetUnlinked("This headphone's control service wasn't found"); return; }

            var s = new StreamSocket();
            using (var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(8)))
                await s.ConnectAsync(service.ConnectionHostName, service.ConnectionServiceName).AsTask(timeout.Token);
            socket = s;
            writer = new DataWriter(s.OutputStream);
            openFailures = 0; ControlsBusy = false; IsLinked = true; Status = "Connected";
            readCts = new CancellationTokenSource();
            _ = ReadLoopAsync(s, readCts.Token);
            Enqueue(p.Drv.Refresh());
            Notify();
        }
        catch
        {
            OpenFailed();
        }
        finally
        {
            connecting = false;
        }
    }

    /// Retry once quickly; after that assume another device (a phone app) holds the controls.
    void OpenFailed()
    {
        CloseSocket();
        openFailures++;
        if (openFailures < 2)
        {
            SetUnlinked("Connecting…");
            _ = Task.Delay(2000).ContinueWith(_ => ConnectAsync(), TaskScheduler.FromCurrentSynchronizationContext());
            return;
        }
        ControlsBusy = true;
        var app = driver switch { SoundcoreDriver => "Soundcore", RealmeDriver => "realme Link", _ => "Nothing X" };
        SetUnlinked($"Controls are in use by another device — close the {app} app on your phone, or disconnect your phone from these headphones, then click Try Again.");
    }

    public async Task TryAgainAsync()
    {
        openFailures = 0; ControlsBusy = false;
        await ConnectAsync();
    }

    void SetUnlinked(string text)
    {
        IsLinked = false; Status = text;
        queue.Clear();
        Notify();
    }

    void Drop(string text)
    {
        CloseSocket();
        SetUnlinked(text);
    }

    void CloseSocket()
    {
        readCts?.Cancel(); readCts = null;
        try { writer?.DetachStream(); } catch { }
        writer = null;
        socket?.Dispose(); socket = null;
    }

    async Task ReadLoopAsync(StreamSocket s, CancellationToken ct)
    {
        using var reader = new DataReader(s.InputStream) { InputStreamOptions = InputStreamOptions.Partial };
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var n = await reader.LoadAsync(1024).AsTask(ct);
                if (n == 0) break;
                var buf = new byte[n];
                reader.ReadBytes(buf);
                await OnDataAsync(buf);
            }
        }
        catch { /* closed or cancelled */ }
        if (!ct.IsCancellationRequested && socket == s) Drop("Headphones not connected");
    }

    async Task OnDataAsync(byte[] bytes)
    {
        if (driver == null) return;
        lastReceive = DateTime.UtcNow;
        driver.Receive(bytes, State);
        if (State.Noise is { } n && Caps.AncLevels.Any(l => l.Id == n)) LastAncLevel = n;
        if (device != null && await SystemBatteryAsync(device) is { } b) { State.Battery = b; State.BatteryApprox = false; }
        Notify();
    }

    // MARK: Battery from Windows (the same headset report the Bluetooth settings page shows)

    async Task ApplySystemBatteryAsync()
    {
        if (device == null || await SystemBatteryAsync(device) is not { } b) return;
        State.Battery = b; State.BatteryApprox = false;
        Notify();
    }

    static async Task<int?> SystemBatteryAsync(BluetoothDevice d)
    {
        try
        {
            var aep = await DeviceInformation.CreateFromIdAsync(d.DeviceId,
                new[] { "System.Devices.Aep.ContainerId" }, DeviceInformationKind.AssociationEndpoint);
            if (!aep.Properties.TryGetValue("System.Devices.Aep.ContainerId", out var c) || c is not Guid container) return null;
            var nodes = await DeviceInformation.FindAllAsync($"System.Devices.ContainerId:=\"{{{container}}}\"",
                new[] { BatteryKey }, DeviceInformationKind.Device);
            foreach (var node in nodes)
                if (node.Properties.TryGetValue(BatteryKey, out var v) && v is byte level && level > 0) return level;
        }
        catch { }
        return null;
    }

    // MARK: Sending (one packet at a time)

    void Enqueue(IEnumerable<Step> steps)
    {
        if (writer == null) return;
        foreach (var s in steps) queue.Enqueue(s);
        if (!draining) _ = DrainAsync();
    }

    async Task DrainAsync()
    {
        draining = true;
        try
        {
            while (queue.Count > 0 && writer != null)
            {
                switch (queue.Dequeue())
                {
                    case Step.Send send:
                        writer.WriteBytes(send.Bytes);
                        await writer.StoreAsync();
                        WatchForReply(socket);
                        await Task.Delay(120);
                        break;
                    case Step.Wait wait:
                        await Task.Delay(TimeSpan.FromSeconds(wait.Seconds));
                        break;
                }
            }
        }
        catch { LinkLost(); }
        finally { draining = false; }
    }

    /// Every command gets a reply or acknowledgement. If nothing arrives, the link is dead (often
    /// after the PC sleeps) even though Windows hasn't said so: reconnect.
    void WatchForReply(StreamSocket? sentOn)
    {
        var sentAt = DateTime.UtcNow;
        _ = Task.Delay(4000).ContinueWith(_ =>
        {
            if (socket != null && socket == sentOn && lastReceive < sentAt) LinkLost();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    void LinkLost()
    {
        Drop("Reconnecting…");
        _ = Task.Delay(1000).ContinueWith(_ => ConnectAsync(), TaskScheduler.FromCurrentSynchronizationContext());
    }

    // MARK: Actions (optimistic UI update, then send)

    public async Task RefreshAsync()
    {
        if (socket == null) { await TryAgainAsync(); return; }
        if (driver != null) Enqueue(driver.Refresh());
        await ReloadDevicesAsync();
    }

    public void SetNoise(int id)
    {
        if (driver == null) return;
        State.Noise = id;
        if (Caps.AncLevels.Any(l => l.Id == id)) LastAncLevel = id;
        Enqueue(driver.SetNoise(id));
        Notify();
    }

    public void SelectAnc() =>
        SetNoise(LastAncLevel ?? Caps.AncLevels.LastOrDefault()?.Id ?? Caps.AncButtonId ?? 0);

    public void SetEq(int id)
    {
        if (driver == null) return;
        State.EqPreset = id;
        var steps = driver.SetEq(id);
        Enqueue(steps.Count == 0 && id == Caps.CustomPresetId ? driver.SetCustomEq(State.CustomBands) : steps);
        Notify();
    }

    public void SetCustomBand(int index, int value)
    {
        if (index < State.CustomBands.Count) State.CustomBands[index] = value;
    }

    public void ApplyCustomEq()
    {
        if (driver == null) return;
        if (Caps.CustomPresetId is { } c) State.EqPreset = c;
        Enqueue(driver.SetCustomEq(State.CustomBands));
        Notify();
    }

    public void SetLowLatency(bool on)
    {
        if (driver == null) return;
        State.LowLatency = on;
        Enqueue(driver.SetLowLatency(on));
        Notify();
    }

    public void SetSlider(SliderMode m)
    {
        if (driver == null) return;
        State.Slider = m;
        Enqueue(driver.SetSlider(m));
        Notify();
    }

    public void SetBassBoost(bool on, int level)
    {
        if (driver == null) return;
        State.BassOn = on; State.BassLevel = level;
        Enqueue(driver.SetBassBoost(on, level));
        Notify();
    }
}
