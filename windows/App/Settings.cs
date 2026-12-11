// Small persisted settings in %AppData%\HeadphoneCatalyst\settings.json, plus "Start with Windows".

using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace HeadphoneCatalyst.App;

public sealed class Settings
{
    public string? PreferredDevice { get; set; }
    public Dictionary<string, DateTime> LastUsed { get; set; } = new();
    public bool DevicesExpanded { get; set; }

    static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "HeadphoneCatalyst");
    static readonly string FilePath = Path.Combine(Dir, "settings.json");

    public static Settings Current { get; } = Load();

    static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings(); }
        catch { return new Settings(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Dir);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch { /* settings are a convenience; never crash over them */ }
    }

    // MARK: Start with Windows (per-user Run key; starts in the tray without opening the window)

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunName = "HeadphoneCatalyst";

    public static bool StartWithWindows
    {
        get
        {
            using var k = Registry.CurrentUser.OpenSubKey(RunKey);
            return k?.GetValue(RunName) is string;
        }
        set
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) k.SetValue(RunName, $"\"{Environment.ProcessPath}\" --background");
            else k.DeleteValue(RunName, false);
        }
    }
}
