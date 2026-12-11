// The panel. Built in code from the connected model's Capabilities, so each headphone shows only
// the controls it has (same layout as the Mac app's App.swift).

using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using HeadphoneCatalyst.Core;

namespace HeadphoneCatalyst.App;

public partial class MainWindow : Window
{
    readonly HeadphoneService hs = HeadphoneService.Shared;
    readonly AudioRouter router = AudioRouter.Shared;
    readonly System.Windows.Threading.DispatcherTimer eqDebounce = new() { Interval = TimeSpan.FromMilliseconds(500) };
    readonly System.Windows.Threading.DispatcherTimer bassDebounce = new() { Interval = TimeSpan.FromMilliseconds(500) };
    bool editing;   // a slider is being dragged: don't rebuild under the pointer

    public MainWindow()
    {
        InitializeComponent();
        hs.Changed += Rebuild;
        router.Changed += Rebuild;
        eqDebounce.Tick += (_, _) => { eqDebounce.Stop(); editing = false; hs.ApplyCustomEq(); };
        bassDebounce.Tick += (_, _) => { bassDebounce.Stop(); editing = false; hs.SetBassBoost(true, hs.State.BassLevel); };
        Rebuild();
    }

    // MARK: Showing / hiding (closing hides to the tray)

    public void ShowPanel()
    {
        // Open near the tray (bottom-right of the work area).
        var area = SystemParameters.WorkArea;
        Show();
        UpdateLayout();
        Left = area.Right - ActualWidth - 12;
        Top = area.Bottom - ActualHeight - 12;
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        _ = hs.ReloadDevicesAsync();
    }

    public void Toggle()
    {
        if (IsVisible) Hide(); else ShowPanel();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        e.Cancel = true;
        Hide();
    }

    // MARK: Building the panel

    void Rebuild()
    {
        if (editing) return;
        Root.Children.Clear();
        Root.Children.Add(Header());
        Root.Children.Add(DevicesSection());
        if (router.HeadsetName != null) { Root.Children.Add(Divider()); Root.Children.Add(AudioModeSection()); }

        if (hs.IsLinked)
        {
            if (hs.Caps.NoiseButtons.Count > 0) { Root.Children.Add(Divider()); Root.Children.Add(NoiseSection()); }
            var c = hs.Caps;
            if (c.EqPresets.Count > 0 || c.LowLatency || c.EnergySlider || c.BassBoostLevels > 0)
            {
                Root.Children.Add(Divider());
                Root.Children.Add(SoundSection());
            }
            if (c.Note != null) Root.Children.Add(Caption("ⓘ " + c.Note, top: 10));
        }
        else if (hs.ControlsBusy)
        {
            Root.Children.Add(Divider());
            Root.Children.Add(BusySection());
        }
        else if (!hs.IsSupported || router.HeadsetName == null)
        {
            Root.Children.Add(Divider());
            Root.Children.Add(DisconnectedSection());
        }
        Root.Children.Add(Divider());
        Root.Children.Add(Footer());
    }

    UIElement Header()
    {
        var g = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = new Border
        {
            Width = 44, Height = 44, CornerRadius = new CornerRadius(10), Margin = new Thickness(0, 0, 12, 0),
            Background = hs.IsLinked ? AccentBrush(0.18) : new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)),
            Child = Glyph("\uE7F6", 20, hs.IsLinked ? AccentBrush(1) : null),
        };
        g.Children.Add(icon);

        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = hs.DeviceName, FontSize = 16, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        text.Children.Add(Caption(hs.IsLinked ? ModeSummary() : hs.ControlsBusy ? "Controls unavailable" : hs.Status));
        Grid.SetColumn(text, 1);
        g.Children.Add(text);

        var battery = BatteryText();
        if (battery != null) { Grid.SetColumn(battery, 2); g.Children.Add(battery); }
        return g;
    }

    UIElement? BatteryText()
    {
        var s = hs.State;
        string? text = null;
        if (hs.Caps.BudsBattery && (s.BatteryLeft != null || s.BatteryRight != null))
        {
            var parts = new List<string>();
            if (s.BatteryLeft is { } l) parts.Add($"L {l}%");
            if (s.BatteryRight is { } r) parts.Add($"R {r}%");
            if (s.BatteryCase is > 0) parts.Add($"Case {s.BatteryCase}%");
            text = string.Join("  ", parts);
        }
        else if (s.Battery is { } b)
        {
            text = $"{(s.Charging ? "⚡" : "")}{(s.BatteryApprox ? "~" : "")}{b}%";
        }
        if (text == null) return null;
        var t = new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) };
        if (s.BatteryApprox) t.ToolTip = "Approximate: these headphones report battery in 20% steps";
        if (s.Battery is <= 20 && !s.Charging) t.Foreground = Brushes.IndianRed;
        return t;
    }

    string ModeSummary()
    {
        var c = hs.Caps;
        if (hs.State.Noise is not { } n) return "Connected";
        if (c.AncLevels.FirstOrDefault(l => l.Id == n) is { } level) return $"Noise Cancellation · {level.Label}";
        if (n == c.AncButtonId) return "Noise Cancellation";
        return c.NoiseButtons.FirstOrDefault(b => b.Id == n)?.Label switch
        {
            "Off" => "Noise Control Off",
            "Adaptive" => "Adaptive Noise Cancellation",
            { } label => label,
            null => "Connected",
        };
    }

    UIElement DevicesSection()
    {
        var s = Settings.Current;
        var connected = hs.Devices.Count(d => d.Connected);
        var exp = new Expander
        {
            Header = $"Headphones · {(connected == 0 ? "none connected" : $"{connected} connected")}",
            IsExpanded = s.DevicesExpanded,
            Margin = new Thickness(0, 0, 0, 6),
        };
        exp.Expanded += (_, _) => { s.DevicesExpanded = true; s.Save(); };
        exp.Collapsed += (_, _) => { s.DevicesExpanded = false; s.Save(); };

        var list = new StackPanel { Margin = new Thickness(0, 6, 0, 0) };
        if (hs.Devices.Count == 0) list.Children.Add(Caption("No paired headphones. Pair them in Bluetooth settings first."));
        foreach (var d in hs.Devices)
        {
            var row = new Grid { Margin = new Thickness(0, 3, 0, 3) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var info = new StackPanel();
            info.Children.Add(new TextBlock { Text = d.Name, TextTrimming = TextTrimming.CharacterEllipsis });
            var sub = new List<string> { d.Connected ? (d.Id == hs.CurrentId ? "Connected · in use" : "Connected") : "Not connected" };
            if (d.Battery is { } b) sub.Add($"{b}%");
            if (!d.Supported) sub.Add("Music/Call only");
            info.Children.Add(Caption(string.Join(" · ", sub)));
            row.Children.Add(info);
            if (d.Connected && d.Supported && d.Id != hs.CurrentId)
            {
                var btn = new Button { Content = "Control", Padding = new Thickness(10, 2, 10, 2), VerticalAlignment = VerticalAlignment.Center,
                                       ToolTip = "Show this headphone's settings" };
                btn.Click += async (_, _) => await hs.ControlAsync(d.Id);
                Grid.SetColumn(btn, 1);
                row.Children.Add(btn);
            }
            list.Children.Add(row);
        }
        var settings = new Button { Content = "Connect or disconnect in Bluetooth settings…", Margin = new Thickness(0, 6, 0, 0),
                                    HorizontalAlignment = HorizontalAlignment.Left };
        settings.Click += (_, _) => OpenUri("ms-settings:bluetooth");
        list.Children.Add(settings);
        exp.Content = list;
        return exp;
    }

    UIElement AudioModeSection()
    {
        var p = new StackPanel();
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        row.Children.Add(Segment("♪  Music", router.Current == AudioRouter.Mode.Music, "mode", () => router.SetMode(AudioRouter.Mode.Music)));
        row.Children.Add(Segment("✆  Call", router.Current == AudioRouter.Mode.Call, "mode", () => router.SetMode(AudioRouter.Mode.Call)));
        p.Children.Add(row);
        p.Children.Add(Caption(router.Current == AudioRouter.Mode.Music
            ? $"Headphone mic off · best sound. Mic: {router.CurrentMicName}"
            : "Headphone mic on · call-quality sound while the mic is in use", top: 6));
        return p;
    }

    UIElement NoiseSection()
    {
        var c = hs.Caps;
        var current = hs.State.Noise;
        var inLevels = c.AncLevels.Any(l => l.Id == current);
        var p = new StackPanel();
        p.Children.Add(SectionTitle("Noise Control"));

        var grid = new UniformGrid { Rows = 1, Margin = new Thickness(0, 4, 0, 0) };
        foreach (var b in c.NoiseButtons)
        {
            var isAnc = b.Id == c.AncButtonId;
            var selected = isAnc ? current == b.Id || inLevels : current == b.Id;
            var content = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            content.Children.Add(Glyph(IconFor(b.Icon), 18, null));
            content.Children.Add(new TextBlock { Text = b.Label, FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 0) });
            var t = new ToggleButton { Content = content, IsChecked = selected, Margin = new Thickness(2), Padding = new Thickness(4, 8, 4, 8) };
            var id = b.Id;
            t.Click += (_, _) => { if (isAnc) hs.SelectAnc(); else hs.SetNoise(id); };
            grid.Children.Add(t);
        }
        p.Children.Add(grid);

        if (inLevels || (current == c.AncButtonId && c.AncLevels.Count > 0))
        {
            var levels = new UniformGrid { Rows = 1, Margin = new Thickness(0, 6, 0, 0) };
            foreach (var l in c.AncLevels)
            {
                var id = l.Id;
                levels.Children.Add(Segment(l.Label, current == l.Id, "anc", () => hs.SetNoise(id)));
            }
            p.Children.Add(levels);
        }
        return p;
    }

    UIElement SoundSection()
    {
        var c = hs.Caps; var s = hs.State;
        var p = new StackPanel();
        p.Children.Add(SectionTitle("Sound"));

        if (c.EqPresets.Count > 0)
        {
            var combo = new ComboBox { MinWidth = 170, DisplayMemberPath = "Label", ItemsSource = c.EqPresets };
            combo.SelectedItem = c.EqPresets.FirstOrDefault(o => o.Id == s.EqPreset) ?? c.EqPresets[0];
            combo.SelectionChanged += (_, _) => { if (combo.SelectedItem is Option o && o.Id != hs.State.EqPreset) hs.SetEq(o.Id); };
            p.Children.Add(Row("Equalizer", combo));
        }

        if (c.CustomPresetId is { } custom && s.EqPreset == custom && s.CustomBands.Count > 0)
        {
            var bands = new StackPanel { Margin = new Thickness(12, 2, 0, 4) };
            for (var i = 0; i < s.CustomBands.Count; i++)
            {
                var index = i;
                var label = i < c.CustomBands.Count ? c.CustomBands[i] : $"Band {i + 1}";
                bands.Children.Add(SliderRow(label, s.CustomBands[i], c.CustomMin, c.CustomMax, v =>
                {
                    editing = true;
                    hs.SetCustomBand(index, v);
                    eqDebounce.Stop(); eqDebounce.Start();
                }));
            }
            p.Children.Add(bands);
        }

        if (c.EnergySlider)
        {
            var seg = new StackPanel { Orientation = Orientation.Horizontal };
            foreach (var m in new[] { SliderMode.Bass, SliderMode.Treble })
                seg.Children.Add(Segment(m.ToString(), (s.Slider ?? SliderMode.Bass) == m, "slider", () => hs.SetSlider(m)));
            var row = Row("Energy Slider", seg);
            ((FrameworkElement)row).ToolTip = "Chooses what the slider on the left ear cup adjusts. Slide it to boost bass or treble.";
            p.Children.Add(row);
        }

        if (c.BassBoostLevels > 0)
        {
            var box = new CheckBox { IsChecked = s.BassOn };
            box.Click += (_, _) => hs.SetBassBoost(box.IsChecked == true, hs.State.BassLevel);
            p.Children.Add(Row("Bass Enhance", box));
            if (s.BassOn)
                p.Children.Add(SliderRow("Level", s.BassLevel, 1, c.BassBoostLevels, v =>
                {
                    editing = true;
                    hs.State.BassLevel = v;
                    bassDebounce.Stop(); bassDebounce.Start();
                }, left: 12));
        }

        if (c.LowLatency)
        {
            var box = new CheckBox { IsChecked = s.LowLatency == true };
            box.Click += (_, _) => hs.SetLowLatency(box.IsChecked == true);
            p.Children.Add(Row("Low Latency", box));
        }
        return p;
    }

    UIElement BusySection()
    {
        var p = new StackPanel();
        p.Children.Add(new TextBlock { Text = hs.Status, TextWrapping = TextWrapping.Wrap });
        p.Children.Add(Caption("These headphones accept settings from one device at a time. Sound and Music/Call mode still work.", top: 6));
        var retry = new Button { Content = "Try Again", HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 8, 0, 0) };
        retry.Click += async (_, _) => await hs.TryAgainAsync();
        p.Children.Add(retry);
        return p;
    }

    UIElement DisconnectedSection()
    {
        var p = new StackPanel();
        p.Children.Add(new TextBlock
        {
            TextWrapping = TextWrapping.Wrap,
            Text = hs.IsSupported || hs.Status == "Headphones not connected"
                ? "Connect your headphones in Bluetooth settings, then they'll show up here automatically."
                : "Music / Call mode works with these headphones, but their other settings aren't supported yet.",
        });
        var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        var retry = new Button { Content = "Try Again", Margin = new Thickness(0, 0, 8, 0) };
        retry.Click += async (_, _) => await hs.TryAgainAsync();
        var bt = new Button { Content = "Bluetooth Settings…" };
        bt.Click += (_, _) => OpenUri("ms-settings:bluetooth");
        row.Children.Add(retry); row.Children.Add(bt);
        p.Children.Add(row);
        return p;
    }

    UIElement Footer()
    {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var start = new CheckBox { Content = "Start with Windows", IsChecked = Settings.StartWithWindows, VerticalAlignment = VerticalAlignment.Center };
        start.Click += (_, _) => { Settings.StartWithWindows = start.IsChecked == true; start.IsChecked = Settings.StartWithWindows; };
        g.Children.Add(start);

        var right = new StackPanel { Orientation = Orientation.Horizontal };
        if (hs.State.Firmware is { } fw)
            right.Children.Add(new TextBlock { Text = "v" + fw, Opacity = 0.5, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
        var refresh = new Button { Content = Glyph("\uE72C", 12, null), ToolTip = "Refresh", Padding = new Thickness(6), Margin = new Thickness(0, 0, 4, 0) };
        refresh.Click += async (_, _) => await hs.RefreshAsync();
        var quit = new Button { Content = Glyph("\uE7E8", 12, null), ToolTip = "Quit", Padding = new Thickness(6) };
        quit.Click += (_, _) => ((App)Application.Current).Quit();
        right.Children.Add(refresh); right.Children.Add(quit);
        Grid.SetColumn(right, 1);
        g.Children.Add(right);
        return g;
    }

    // MARK: Small building blocks

    static TextBlock SectionTitle(string text) =>
        new() { Text = text, FontWeight = FontWeights.SemiBold, Opacity = 0.7, Margin = new Thickness(0, 0, 0, 4) };

    static TextBlock Caption(string text, double top = 0) =>
        new() { Text = text, FontSize = 12, Opacity = 0.65, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, top, 0, 0) };

    static UIElement Divider() =>
        new Border { Height = 1, Margin = new Thickness(0, 10, 0, 10), Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)) };

    static UIElement Row(string title, UIElement trailing)
    {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.Children.Add(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(trailing, 1);
        g.Children.Add(trailing);
        return g;
    }

    static UIElement SliderRow(string label, int value, int min, int max, Action<int> changed, double left = 0)
    {
        var g = new Grid { Margin = new Thickness(left, 1, 0, 1) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
        g.Children.Add(new TextBlock { Text = label, FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        var valueText = new TextBlock { FontSize = 12, Opacity = 0.65, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        string Format(int v) => min < 0 && v > 0 ? $"+{v}" : v.ToString();
        valueText.Text = Format(value);
        var slider = new Slider { Minimum = min, Maximum = max, Value = value, TickFrequency = 1, IsSnapToTickEnabled = true, VerticalAlignment = VerticalAlignment.Center };
        slider.ValueChanged += (_, e) =>
        {
            var v = (int)Math.Round(e.NewValue);
            valueText.Text = Format(v);
            changed(v);
        };
        Grid.SetColumn(slider, 1); Grid.SetColumn(valueText, 2);
        g.Children.Add(slider); g.Children.Add(valueText);
        return g;
    }

    static RadioButton Segment(string label, bool selected, string group, Action click)
    {
        var r = new RadioButton { Content = label, IsChecked = selected, GroupName = group, Margin = new Thickness(0, 0, 14, 0) };
        r.Click += (_, _) => click();
        return r;
    }

    static TextBlock Glyph(string glyph, double size, Brush? brush)
    {
        var t = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = size,
                                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        if (brush != null) t.Foreground = brush;
        return t;
    }

    static string IconFor(string icon) => icon switch
    {
        "speaker" => "\uE767",    // Volume
        "ear" => "\uE7F5",        // Speakers / ambient
        "adaptive" => "\uE945",   // Lightning bolt
        _ => "\uE7F6",            // Headphone
    };

    static SolidColorBrush AccentBrush(double opacity)
    {
        var c = SystemParameters.WindowGlassColor;
        return new SolidColorBrush(Color.FromArgb((byte)(255 * opacity), c.R, c.G, c.B));
    }

    static void OpenUri(string uri)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri) { UseShellExecute = true }); }
        catch { }
    }
}
