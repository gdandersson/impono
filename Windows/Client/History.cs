using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using static Impono.Messages;
using Forms = System.Windows.Forms;

namespace Impono;

public sealed partial class Shelf
{
    TextBox query = new();
    TextBlock empty = new();
    ListBox results = new();
    readonly Dictionary<string,string> groups = new() {
        [""]="all", ["text"]="text", ["image"]="images", ["code"]="code",
        ["link"]="links", ["color"]="colors", ["file"]="files"
    };
    readonly Dictionary<string,Button> chips = [];
    string filter = "";
    int selected;
    List<Clip> visible = [];
    Action<Shortcut>? recording;
    static readonly Brush accent = new SolidColorBrush(Color.FromRgb(0,142,121));

    static StackPanel Row() => new() { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
    static TextBlock Label(string value, double size = 14) => new() { Text = value, FontSize = size, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(5), TextWrapping = TextWrapping.Wrap };
    static Button Button(string title, Action run)
    {
        var b = new Button { Content = title, Margin = new Thickness(3), Padding = new Thickness(12,6,12,6), Focusable = false };
        b.Click += (_,_) => run();
        return b;
    }

    void Layout(bool settings)
    {
        preferences = settings;
        recording = null;
        FlowDirection = Locale.TextInfo.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
        var area = Forms.Screen.FromPoint(Forms.Cursor.Position).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        Width = Math.Min(settings ? 640 : double.MaxValue,area.Width / dpi.DpiScaleX);
        Height = Math.Min(settings ? 720 : 346,area.Height / dpi.DpiScaleY);
        Left = area.Left / dpi.DpiScaleX + (area.Width / dpi.DpiScaleX - Width)/2;
        Top = area.Top / dpi.DpiScaleY + (area.Height / dpi.DpiScaleY - Height)/(settings ? 2 : 1);
        var page = new DockPanel { Margin = new Thickness(14) };
        Content = page;
        var tools = Row();
        tools.HorizontalAlignment = HorizontalAlignment.Right;
        if (!settings)
        {
            tools.Children.Add(Button(prefs.Enabled ? "Ⅱ" : "▶", Pause));
            tools.Children.Add(Button("⚙", () => Layout(true)));
        }
        else tools.Children.Add(Button(T("history"), () => Layout(false)));
        tools.Children.Add(Button("✕",Dismiss));
        var title = new DockPanel();
        DockPanel.SetDock(tools,Dock.Right);
        title.Children.Add(tools);
        var name = Label("▣  " + (settings ? "Impono  ·  " + T("settings") : T("history")),19);
        name.FontWeight = FontWeights.SemiBold;
        name.Foreground = accent;
        title.Children.Add(name);
        DockPanel.SetDock(title,Dock.Top);
        page.Children.Add(title);
        if (settings) { page.Children.Add(Settings()); return; }

        query = new TextBox { MinWidth = 210, Margin = new Thickness(12,2,6,2), ToolTip = T("searchField") };
        System.Windows.Automation.AutomationProperties.SetName(query,T("searchField"));
        query.TextChanged += (_,_) => { selected = 0; if (IsVisible && !preferences) ShowResults(); };
        var editor = new Grid();
        editor.Children.Add(query);
        var hint = Label(T("searchField"));
        hint.IsHitTestVisible = false;
        hint.Opacity = 0.6;
        hint.Margin = new Thickness(22,0,0,0);
        editor.Children.Add(hint);
        query.TextChanged += (_,_) => hint.Visibility = query.Text.Length == 0 ? Visibility.Visible : Visibility.Hidden;
        title.Children.Add(editor);
        var tags = Row();
        chips.Clear();
        foreach (var (kind,key) in groups)
        {
            var button = Button(T(key), () => {
                filter = kind;
                query.Clear();
                selected = 0;
                ShowResults();
                Focus();
            });
            chips[kind] = button;
            tags.Children.Add(button);
        }
        var scroller = new ScrollViewer { Content = tags, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled };
        DockPanel.SetDock(scroller,Dock.Top);
        page.Children.Add(scroller);
        var panel = new FrameworkElementFactory(typeof(VirtualizingStackPanel));
        panel.SetValue(VirtualizingStackPanel.OrientationProperty,Orientation.Horizontal);
        results = new ListBox {
            ItemsPanel = new ItemsPanelTemplate(panel), BorderThickness = new Thickness(0),
            ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(PreviewCard)) },
            Background = Brushes.Transparent, Margin = new Thickness(0,6,0,0)
        };
        ScrollViewer.SetVerticalScrollBarVisibility(results,ScrollBarVisibility.Disabled);
        ScrollViewer.SetHorizontalScrollBarVisibility(results,ScrollBarVisibility.Auto);
        results.SelectionChanged += (_,_) => selected = Math.Max(0,results.SelectedIndex);
        results.MouseDoubleClick += (_,e) => { if (ItemsControl.ContainerFromElement(results,e.OriginalSource as DependencyObject) != null) Paste(false); };
        results.PreviewMouseWheel += (_,e) => { Move(e.Delta < 0 ? 1 : -1); e.Handled = true; };
        var content = new Grid();
        content.Children.Add(results);
        empty = Label("",18);
        empty.HorizontalAlignment = HorizontalAlignment.Center;
        empty.IsHitTestVisible = false;
        content.Children.Add(empty);
        page.Children.Add(content);
        ShowResults();
    }

    void ShowResults()
    {
        var parts = query.Text.Trim().Split((char[]?)null,2,StringSplitOptions.RemoveEmptyEntries);
        string word = parts.FirstOrDefault() ?? "", term = query.Text.Trim(), category = filter;
        foreach (var (kind,key) in groups)
        {
            if (word.Length == 0) break;
            if (new[] { T(key), T(kind), kind, key, kind + "s" }.Contains(word,StringComparer.OrdinalIgnoreCase)
                || (kind == "color" && word.ToLowerInvariant() is "colour" or "colours"))
            { category = kind; term = parts.ElementAtOrDefault(1) ?? ""; break; }
        }
        foreach (var (kind,chip) in chips) chip.FontWeight = kind == category ? FontWeights.Bold : FontWeights.Normal;
        var index = selected;
        visible = clips.Where(c => (category == "" || c.Kind == category) &&
            (c.Text.Contains(term,StringComparison.CurrentCultureIgnoreCase) || c.Source.Contains(term,StringComparison.CurrentCultureIgnoreCase))).ToList();
        results.ItemsSource = visible;
        empty.Text = visible.Count == 0 ? T(clips.Count == 0 ? "empty" : "noResults") : "";
        selected = Math.Clamp(index,0,Math.Max(0,visible.Count-1));
        Move(0);
    }

    void Move(int delta)
    {
        if (visible.Count == 0) return;
        selected = Math.Clamp(selected+delta,0,visible.Count-1);
        results.SelectedIndex = selected;
        results.ScrollIntoView(visible[selected]);
    }

    void Keys(object sender, KeyEventArgs e)
    {
        activity = DateTime.UtcNow;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var gesture = new Shortcut(key, Keyboard.Modifiers);
        if (recording != null && key is not (Key.LeftCtrl or Key.RightCtrl or Key.LeftShift or Key.RightShift or Key.LeftAlt or Key.RightAlt))
        {
            var set = recording;
            recording = null;
            if (key == Key.Escape) Layout(true); else set(gesture);
        }
        else if (key == Key.Escape) { if (query.IsKeyboardFocused) Focus(); else Dismiss(); }
        else if (preferences) return;
        else if (gesture == prefs.Paste || gesture == prefs.Plain) Paste(gesture == prefs.Plain);
        else if (gesture == new Shortcut(Key.F,ModifierKeys.Control)) query.Focus();
        else if (query.IsKeyboardFocused) return;
        else if (key is Key.Left or Key.Right) Move((key == Key.Right) != Locale.TextInfo.IsRightToLeft ? 1 : -1);
        else if (key == Key.Delete && visible.Count > 0) _ = Delete([visible[selected].Id]);
        else
        {
            if ((Keyboard.Modifiers & (ModifierKeys.Alt | ModifierKeys.Control | ModifierKeys.Windows)) == 0) query.Focus();
            return;
        }
        e.Handled = true;
    }

    public sealed class PreviewCard : Border
    {
        static readonly HttpClient client = new(new HttpClientHandler { UseCookies = false })
            { Timeout = TimeSpan.FromSeconds(6), MaxResponseContentBufferSize = 512*1024 };
        public PreviewCard()
        {
            Width = 244; Height = 190; Padding = new Thickness(10); CornerRadius = new CornerRadius(14);
            Loaded += (_,_) => Draw();
            DataContextChanged += (_,_) => { if (IsLoaded) Draw(); };
        }

        void Draw()
        {
            if (DataContext is not Clip clip || Window.GetWindow(this) is not Shelf shelf) return;
            var panel = new DockPanel();
            Child = panel;
            var header = Label(T(clip.Kind));
            header.FontWeight = FontWeights.SemiBold;
            DockPanel.SetDock(header,Dock.Top);
            panel.Children.Add(header);
            var age = DateTime.UtcNow - clip.Date;
            var time = age.TotalHours >= 24 ? clip.Date.ToLocalTime().ToString("g",Locale)
                : age.TotalHours >= 1 ? $"{(int)age.TotalHours} h" : age.TotalMinutes >= 1 ? $"{(int)age.TotalMinutes} min" : $"{Math.Max(0,(int)age.TotalSeconds)} s";
            var footer = Label(clip.Source + "  ·  " + time,12);
            footer.MaxHeight = 32;
            DockPanel.SetDock(footer,Dock.Bottom);
            panel.Children.Add(footer);
            var body = Label(clip.Text[..Math.Min(clip.Text.Length,1000)],16);
            body.TextTrimming = TextTrimming.CharacterEllipsis;
            body.VerticalAlignment = VerticalAlignment.Top;
            Background = new SolidColorBrush(Color.FromArgb(22,128,128,128));
            if (clip.Kind == "color" && Impono.Clip.Classify(clip.Text) == "color")
            {
                var digits = clip.Text.Trim().Substring(1);
                if (digits.Length <= 4) digits = string.Concat(digits.Select(c => new string(c,2)));
                int opacity = digits.Length == 8 ? Convert.ToInt32(digits[6..],16) : 255;
                byte Channel(int i) => (byte)(Convert.ToInt32(digits.Substring(i,2),16)*opacity/255+255-opacity);
                var color = Color.FromRgb(Channel(0),Channel(2),Channel(4));
                Background = new SolidColorBrush(color);
                System.Windows.Documents.TextElement.SetForeground(panel, color.R*299 + color.G*587 + color.B*114 > 140000 ? Brushes.Black : Brushes.White);
                body.FontSize = 25;
            }
            if (clip.Kind == "code") body.FontFamily = new FontFamily("Consolas");
            if (clip.Kind == "image")
            {
                try { panel.Children.Add(new Image { Source = Desktop.Image(shelf.local.Load(clip.Id),360), Stretch = Stretch.Uniform }); return; }
                catch (Exception) { body.Text = T("unavailable"); }
            }
            if (clip.Kind == "link" && Impono.Clip.Classify(clip.Text) == "link")
            {
                async void Preview()
                {
                    try
                    {
                        var html = await client.GetStringAsync(clip.Text.Trim());
                        var title = Regex.Match(html,@"(?is)<title[^>]*>(.*?)</title>",RegexOptions.None,TimeSpan.FromMilliseconds(100));
                        if (title.Success) body.Text = WebUtility.HtmlDecode(title.Groups[1].Value.Trim()) + "\n" + clip.Text;
                    }
                    catch (Exception) { body.ToolTip = T("unavailable"); }
                }
                if (shelf.prefs.Previews) Preview();
                else { var button = Button(T("preview"),Preview); DockPanel.SetDock(button,Dock.Bottom); panel.Children.Add(button); }
            }
            panel.Children.Add(body);
        }
    }
}
