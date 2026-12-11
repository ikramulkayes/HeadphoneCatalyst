// Tray app: a notification-area icon that opens the panel. Started with "--background" (Start with
// Windows) it stays in the tray; opened from the Start menu or the .exe it shows the panel.

using System.Windows;

namespace HeadphoneCatalyst.App;

public partial class App : Application
{
    System.Windows.Forms.NotifyIcon? tray;
    MainWindow? window;
    Mutex? single;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // One instance only; a second launch just exits (the first is already in the tray).
        single = new Mutex(true, "HeadphoneCatalyst.SingleInstance", out var first);
        if (!first) { Shutdown(); return; }

        window = new MainWindow();

        var iconStream = GetResourceStream(new Uri("pack://application:,,,/app.ico"))?.Stream;
        tray = new System.Windows.Forms.NotifyIcon
        {
            Icon = iconStream != null ? new System.Drawing.Icon(iconStream) : System.Drawing.SystemIcons.Application,
            Text = "Headphone Catalyst",
            Visible = true,
        };
        tray.MouseClick += (_, args) =>
        {
            if (args.Button == System.Windows.Forms.MouseButtons.Left) window.Toggle();
        };
        var menu = new System.Windows.Forms.ContextMenuStrip();
        menu.Items.Add("Open", null, (_, _) => window.ShowPanel());
        menu.Items.Add("Quit", null, (_, _) => Quit());
        tray.ContextMenuStrip = menu;

        HeadphoneService.Shared.Changed += UpdateTrayText;
        HeadphoneService.Shared.Start();
        AudioRouter.Shared.Start();

        if (!e.Args.Contains("--background")) window.ShowPanel();
    }

    void UpdateTrayText()
    {
        if (tray == null) return;
        var s = HeadphoneService.Shared;
        var text = s.State.Battery is { } b ? $"{s.DeviceName} · {b}%" : s.DeviceName;
        tray.Text = text.Length > 63 ? text[..63] : text;   // tray tooltips are limited to 63 characters
    }

    public void Quit()
    {
        if (tray != null) { tray.Visible = false; tray.Dispose(); }
        Shutdown();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        single?.Dispose();
        base.OnExit(e);
    }
}
