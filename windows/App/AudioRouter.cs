// Music / Call mode on Windows.
//
// Windows shows a Bluetooth headset as two devices: "Headphones" (stereo, high quality, A2DP) and
// "Headset" (hands-free: mono, call quality, with the mic). Whenever anything uses the Headset
// device, the headphone drops to call quality and music sounds muffled.
//   Music mode (default each time a headset connects): default mic = another mic (e.g. the laptop's),
//     and the Headset device is never the default speaker.
//   Call mode: the headset's mic and hands-free device are the defaults for calls.
// Changing defaults uses IPolicyConfig, the interface Windows' own Sound settings use (not formally
// documented, but stable since Windows 7).

using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

namespace HeadphoneCatalyst.App;

public sealed class AudioRouter : IMMNotificationClient
{
    public static AudioRouter Shared { get; } = new();
    public enum Mode { Music, Call }

    public event Action? Changed;
    public Mode Current { get; private set; } = Mode.Music;
    public string? HeadsetName { get; private set; }
    public string CurrentMicName { get; private set; } = "";

    readonly MMDeviceEnumerator enumerator = new();
    bool headsetWasPresent;
    bool pending;

    // PKEY_Device_EnumeratorName: "BTHHFENUM" = Bluetooth hands-free (Headset), "BTHENUM" = Bluetooth stereo.
    static readonly PropertyKey EnumeratorName = new(new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), 24);
    static readonly Role[] AllRoles = { Role.Console, Role.Multimedia, Role.Communications };

    public void Start()
    {
        enumerator.RegisterEndpointNotificationCallback(this);
        Update();
    }

    public void SetMode(Mode m)
    {
        Current = m;
        Enforce();
    }

    // MARK: Logic

    void Update()
    {
        var headset = HandsFree(DataFlow.Capture).FirstOrDefault();
        var present = headset != null;
        if (present && !headsetWasPresent) Current = Mode.Music;   // default every time headphones connect
        headsetWasPresent = present;
        HeadsetName = headset?.FriendlyName;
        Enforce();
    }

    void Enforce()
    {
        try
        {
            if (Current == Mode.Call)
            {
                if (HandsFree(DataFlow.Capture).FirstOrDefault() is { } mic)
                    foreach (var r in AllRoles) SetDefault(mic.ID, r);
                if (HandsFree(DataFlow.Render).FirstOrDefault() is { } hf) SetDefault(hf.ID, Role.Communications);
            }
            else
            {
                // Mic: move off the headset (leave a USB/other mic the user chose alone).
                var fallbackMic = Active(DataFlow.Capture).FirstOrDefault(d => !IsBluetooth(d));
                foreach (var r in AllRoles)
                    if (Default(DataFlow.Capture, r) is { } cur && IsHandsFree(cur) && fallbackMic != null)
                        SetDefault(fallbackMic.ID, r);
                // Speaker: never the call-quality Headset device; use the stereo Headphones device instead.
                var stereo = Active(DataFlow.Render).FirstOrDefault(d => Enumerator(d) == "BTHENUM");
                foreach (var r in AllRoles)
                    if (Default(DataFlow.Render, r) is { } cur && IsHandsFree(cur) && stereo != null)
                        SetDefault(stereo.ID, r);
            }
            CurrentMicName = Default(DataFlow.Capture, Role.Console)?.FriendlyName ?? "";
        }
        catch { /* audio devices can disappear mid-change */ }
        Changed?.Invoke();
    }

    // MARK: Device queries

    IEnumerable<MMDevice> Active(DataFlow flow) => enumerator.EnumerateAudioEndPoints(flow, DeviceState.Active);
    IEnumerable<MMDevice> HandsFree(DataFlow flow) => Active(flow).Where(IsHandsFree);

    MMDevice? Default(DataFlow flow, Role role) =>
        enumerator.HasDefaultAudioEndpoint(flow, role) ? enumerator.GetDefaultAudioEndpoint(flow, role) : null;

    static string Enumerator(MMDevice d)
    {
        try { return d.Properties.Contains(EnumeratorName) ? d.Properties[EnumeratorName].Value as string ?? "" : ""; }
        catch { return ""; }
    }

    static bool IsHandsFree(MMDevice d) => Enumerator(d) == "BTHHFENUM";
    static bool IsBluetooth(MMDevice d) => Enumerator(d) is "BTHHFENUM" or "BTHENUM" or "BTHLEDEVICE";

    static void SetDefault(string id, Role role)
    {
        var policy = (IPolicyConfig)new PolicyConfigClient();
        try { policy.SetDefaultEndpoint(id, role); }
        finally { Marshal.ReleaseComObject(policy); }
    }

    // MARK: Device change notifications (arrive on a background thread; debounce onto the UI thread)

    void Schedule()
    {
        if (pending) return;
        pending = true;
        System.Windows.Application.Current?.Dispatcher.InvokeAsync(async () =>
        {
            await Task.Delay(400);   // devices appear in stages when a headset connects
            pending = false;
            Update();
        });
    }

    public void OnDeviceStateChanged(string deviceId, DeviceState newState) => Schedule();
    public void OnDeviceAdded(string pwstrDeviceId) => Schedule();
    public void OnDeviceRemoved(string deviceId) => Schedule();
    public void OnDefaultDeviceChanged(DataFlow flow, Role role, string defaultDeviceId) => Schedule();
    public void OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) { }
}

[ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfig
{
    // Only SetDefaultEndpoint is used; the others hold their vtable slots.
    [PreserveSig] int GetMixFormat(IntPtr a, IntPtr b);
    [PreserveSig] int GetDeviceFormat(IntPtr a, int b, IntPtr c);
    [PreserveSig] int ResetDeviceFormat(IntPtr a);
    [PreserveSig] int SetDeviceFormat(IntPtr a, IntPtr b, IntPtr c);
    [PreserveSig] int GetProcessingPeriod(IntPtr a, int b, IntPtr c, IntPtr d);
    [PreserveSig] int SetProcessingPeriod(IntPtr a, IntPtr b);
    [PreserveSig] int GetShareMode(IntPtr a, IntPtr b);
    [PreserveSig] int SetShareMode(IntPtr a, IntPtr b);
    [PreserveSig] int GetPropertyValue(IntPtr a, IntPtr b, IntPtr c);
    [PreserveSig] int SetPropertyValue(IntPtr a, IntPtr b, IntPtr c);
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string deviceId, Role role);
    [PreserveSig] int SetEndpointVisibility(IntPtr a, int b);
}

[ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
class PolicyConfigClient { }
