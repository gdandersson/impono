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
using System.Windows.Data;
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
    // Choose the same two ink colors as the Mac overlay, including when
    // Windows changes the foreground while a window is already showing.
    sealed class MintInk : IValueConverter
    {
        static readonly Brush light = new SolidColorBrush(Color.FromRgb(0,105,83));
        static readonly Brush dark = new SolidColorBrush(Color.FromRgb(105,237,199));
        public object Convert(object value, Type type, object parameter, CultureInfo culture)
        {
            if (SystemParameters.HighContrast) return SystemColors.HighlightBrush;
            return value is SolidColorBrush ink && ink.Color.G > 128 ? dark : light;
        }
        public object ConvertBack(object value, Type type, object parameter, CultureInfo culture) => Binding.DoNothing;
    }

    static readonly Binding accent = new(nameof(Foreground)) {
        RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor,typeof(Window),1),
        Converter = new MintInk()
    };
    static readonly Binding selection = new(nameof(ListBoxItem.IsSelected)) {
        RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor,typeof(ListBoxItem),1)
    };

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
        Content = settings ? new Border {
            BorderThickness = new Thickness(1), BorderBrush = new SolidColorBrush(Color.FromArgb(190,123,136,148)),
            Child = page, SnapsToDevicePixels = true
        } : page;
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
        title.Children.Add(new Image { Source = Icon, Width = 32, Height = 32, Margin = new Thickness(0,0,3,0) });
        var name = Label(settings ? "Impono  ·  " + T("settings") : T("history"),19);
        name.FontWeight = FontWeights.SemiBold;
        name.SetBinding(TextBlock.ForegroundProperty,accent);
        if (settings) title.MouseLeftButtonDown += (_,e) => {
            if (e.ButtonState == MouseButtonState.Pressed) DragMove();
        };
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
        // Strip the system selection block. The card draws its own persistent
        // outline even when focus is on the search field or the window.
        var container = new Style(typeof(ListBoxItem));
        container.Setters.Add(new Setter(Control.TemplateProperty, new ControlTemplate(typeof(ListBoxItem)) {
            VisualTree = new FrameworkElementFactory(typeof(ContentPresenter))
        }));
        container.Setters.Add(new Setter(FocusVisualStyleProperty,null));
        results = new ListBox {
            ItemsPanel = new ItemsPanelTemplate(panel), BorderThickness = new Thickness(0),
            ItemContainerStyle = container, Padding = new Thickness(0),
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
        else if (key == Key.Escape) Dismiss();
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
        readonly Border surface = new() {
            Width = 246, Height = 196, Padding = new Thickness(10), CornerRadius = new CornerRadius(15),
            BorderThickness = new Thickness(1), BorderBrush = new SolidColorBrush(Color.FromArgb(42,128,128,128))
        };

        public PreviewCard()
        {
            Margin = new Thickness(4,2,4,2);
            BorderThickness = new Thickness(2);
            Padding = new Thickness(1);
            CornerRadius = new CornerRadius(18);
            VerticalAlignment = VerticalAlignment.Center;
            Child = surface;
            var style = new Style(typeof(PreviewCard));
            var active = new DataTrigger { Binding = selection, Value = true };
            active.Setters.Add(new Setter(BorderBrushProperty, accent));
            style.Triggers.Add(active);
            Style = style;
            Loaded += (_,_) => Draw();
            DataContextChanged += (_,_) => { if (IsLoaded) Draw(); };
        }

        void Draw()
        {
            if (DataContext is not Clip clip || Window.GetWindow(this) is not Shelf shelf) return;
            var panel = new DockPanel();
            surface.Child = panel;
            var top = new DockPanel();
            var check = new System.Windows.Shapes.Path {
                Width = 16, Height = 16, Margin = new Thickness(4),
                Data = Geometry.Parse("F0 M8,0 A8,8 0 1 1 8,16 A8,8 0 1 1 8,0 Z M3,8 L4.4,6.6 7,9.2 11.6,4.6 13,6 7,12 Z")
            };
            check.SetBinding(VisibilityProperty,new Binding(nameof(ListBoxItem.IsSelected)) {
                RelativeSource = selection.RelativeSource, Converter = new BooleanToVisibilityConverter()
            });
            check.SetBinding(System.Windows.Shapes.Shape.FillProperty,accent);
            DockPanel.SetDock(check,Dock.Right);
            top.Children.Add(check);
            var header = Label(T(clip.Kind));
            header.FontWeight = FontWeights.SemiBold;
            top.Children.Add(header);
            DockPanel.SetDock(top,Dock.Top);
            panel.Children.Add(top);
            var age = DateTime.UtcNow - clip.Date;
            var time = age.TotalHours >= 24 ? clip.Date.ToLocalTime().ToString("g",Locale)
                : age.TotalHours >= 1 ? $"{(int)age.TotalHours} h" : age.TotalMinutes >= 1 ? $"{(int)age.TotalMinutes} min" : $"{Math.Max(0,(int)age.TotalSeconds)} s";
            var footer = new DockPanel { Margin = new Thickness(5,5,5,0) };
            var timestamp = Label(time,12);
            DockPanel.SetDock(timestamp,Dock.Right);
            footer.Children.Add(timestamp);
            // Apple bundle IDs also identify older Apple imports on Windows.
            if (clip.ReceivedViaSync || clip.BundleID != null)
            {
                var symbol = new System.Windows.Shapes.Path {
                    Data = new GeometryGroup { Children = new GeometryCollection {
                        new EllipseGeometry(new Point(3.25,8),2.25,2.25),
                        new EllipseGeometry(new Point(12.75,3),2.25,2.25),
                        new EllipseGeometry(new Point(12.75,13),2.25,2.25),
                        new LineGeometry(new Point(5.25,6.95),new Point(10.75,4.05)),
                        new LineGeometry(new Point(5.25,9.05),new Point(10.75,11.95))
                    } },
                    StrokeThickness = 1.25, Width = 16, Height = 16, ToolTip = T("receivedViaSync")
                };
                symbol.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new Binding(nameof(Foreground)) { Source = timestamp });
                System.Windows.Automation.AutomationProperties.SetName(symbol,T("receivedViaSync"));
                footer.Children.Add(symbol);
            }
            else if (Desktop.AppIcon(clip) is { } icon)
                footer.Children.Add(new Image { Source = icon, Width = 16, Height = 16, ToolTip = clip.Source });
            var source = Label(clip.Source,12);
            source.TextWrapping = TextWrapping.NoWrap;
            source.TextTrimming = TextTrimming.CharacterEllipsis;
            source.ToolTip = clip.Source;
            footer.Children.Add(source);
            DockPanel.SetDock(footer,Dock.Bottom);
            panel.Children.Add(footer);
            var body = Label(clip.Text[..Math.Min(clip.Text.Length,1000)],16);
            body.TextTrimming = TextTrimming.CharacterEllipsis;
            body.VerticalAlignment = VerticalAlignment.Top;
            surface.Background = new SolidColorBrush(Color.FromArgb(22,128,128,128));
            if (clip.Files.Length > 0)
            {
                var list = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                bool single = clip.Files.Length == 1;
                foreach (var file in clip.Files.Take(3))
                {
                    var row = new DockPanel();
                    var name = Label(file.Name,single ? 18 : 14);
                    name.Margin = new Thickness(5,2,5,2);
                    name.FontWeight = FontWeights.Medium;
                    name.TextTrimming = TextTrimming.CharacterEllipsis;
                    name.ToolTip = file.Name;
                    if (single) name.MaxHeight = 68;
                    else name.TextWrapping = TextWrapping.NoWrap;
                    if (file.SizeLabel(Locale) is string label)
                    {
                        var size = Label(label,13);
                        size.Margin = new Thickness(5,2,5,2);
                        size.Opacity = 0.78;
                        size.FlowDirection = FlowDirection.LeftToRight;
                        size.TextWrapping = TextWrapping.NoWrap;
                        DockPanel.SetDock(size,single ? Dock.Bottom : Dock.Right);
                        row.Children.Add(size);
                    }
                    row.Children.Add(name);
                    list.Children.Add(row);
                }
                if (clip.Files.Length > 3) list.Children.Add(Label("+" + (clip.Files.Length - 3),12));
                panel.Children.Add(list);
                return;
            }
            if (clip.Kind == "color" && Impono.Clip.Classify(clip.Text) == "color")
            {
                var digits = clip.Text.Trim().Substring(1);
                if (digits.Length <= 4) digits = string.Concat(digits.Select(c => new string(c,2)));
                int opacity = digits.Length == 8 ? Convert.ToInt32(digits[6..],16) : 255;
                byte Channel(int i) => (byte)(Convert.ToInt32(digits.Substring(i,2),16)*opacity/255+255-opacity);
                var color = Color.FromRgb(Channel(0),Channel(2),Channel(4));
                surface.Background = new SolidColorBrush(color);
                var ink = color.R*299 + color.G*587 + color.B*114 > 140000 ? Brushes.Black : Brushes.White;
                System.Windows.Documents.TextElement.SetForeground(panel, ink);
                check.Fill = ink;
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
