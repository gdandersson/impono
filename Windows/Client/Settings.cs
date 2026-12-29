using Microsoft.Win32;
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using static Impono.Messages;

namespace Impono;

public sealed partial class Shelf
{
    string settingsTab = "general";

    TabControl Settings()
    {
        var tabs = new TabControl {
            Margin = new Thickness(0,12,0,0), BorderThickness = new Thickness(0),
            Background = Brushes.Transparent
        };
        StackPanel Tab(string key)
        {
            var panel = new StackPanel { Margin = new Thickness(10,14,10,12) };
            var item = new TabItem {
                Header = T(key), Tag = key, Padding = new Thickness(11,7,11,7),
                Content = new ScrollViewer {
                    Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
                }
            };
            tabs.Items.Add(item);
            if (settingsTab == key) tabs.SelectedItem = item;
            return panel;
        }
        var stack = Tab("general");
        void ToggleSetting(string key, bool current, Action<bool> update)
        {
            var check = new CheckBox { Content = T(key), IsChecked = current, Margin = new Thickness(5) };
            check.Click += (_,_) => update(check.IsChecked == true);
            stack.Children.Add(check);
        }
        void Picker(string key, string[] items, int current, Action<int> changed)
        {
            var row = Row();
            row.Children.Add(Label(T(key)));
            var combo = new ComboBox { ItemsSource = items, SelectedIndex = current, Margin = new Thickness(8), MinWidth = 160 };
            combo.SelectionChanged += (_,_) => changed(combo.SelectedIndex);
            row.Children.Add(combo);
            stack.Children.Add(row);
        }
        var languages = Languages.Prepend("").ToArray();
        Picker("language", languages.Select(id => id == "" ? T("systemLanguage") : CultureInfo.GetCultureInfo(id).NativeName).ToArray(),
            Array.IndexOf(languages,prefs.Language), index => {
                prefs.Language = languages[index];
                prefs.Save();
                Set(prefs.Language);
                MenuItems();
                Layout(true);
            });
        ToggleSetting("capture",prefs.Enabled,_ => Pause());
        stack.Children.Add(Label(T("storage")+" "+T("secrets")));
        int[] days = [1,3,7,14,30,60,90,180,365];
        Picker("retention",days.Select(n => n.ToString(Locale)+" d").ToArray(),Array.IndexOf(days,prefs.Days),
            async index => { prefs.Days = days[index]; prefs.Save(); await Refresh(SyncDirection.None); await RequestUpload(); });
        ToggleSetting("login",prefs.Login, value => {
            try {
                using var run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
                if (value) run.SetValue("Impono","\"" + Environment.ProcessPath + "\"");
                else run.DeleteValue("Impono",false);
                prefs.Login = value;
                prefs.Save();
            } catch (Exception) { Notify(T("unavailable")); Layout(true); }
        });
        ToggleSetting("automatic", prefs.Previews, value => { prefs.Previews = value; prefs.Save(); });
        stack.Children.Add(Label(T("previewInfo"),12));
        stack = Tab("shortcuts");
        void Record(string key, Shortcut current, Action<Shortcut> setter)
        {
            var line = Row();
            line.Children.Add(Label(T(key)));
            var button = Button(current.ToString(), () => {});
            button.Click += (_,_) => {
                button.Content = T("recordShortcut");
                recording = value => {
                    if (value != current)
                    {
                        if (!value.Valid(key == "show") || value == prefs.Paste || value == prefs.History || value == prefs.Plain
                            || (key == "show" && !Register(value))) Notify(T("conflict"));
                        else { setter(value); prefs.Save(); }
                    }
                    Layout(true);
                };
            };
            line.Children.Add(button);
            stack.Children.Add(line);
        }
        Record("show",prefs.History,v => prefs.History = v);
        Record("paste",prefs.Paste,v => prefs.Paste = v);
        Record("plainPaste",prefs.Plain,v => prefs.Plain = v);
        stack.Children.Add(Button(T("reset"),() => {
            if (prefs.History != Shortcut.History && !Register(Shortcut.History)) { Notify(T("busy")); return; }
            prefs.History = Shortcut.History; prefs.Paste = Shortcut.Paste; prefs.Plain = Shortcut.Plain;
            prefs.Save();
            Layout(true);
        }));
        Action? secretReset = null;
        stack = Tab("sync");
        void NumberSetting(string key, int minimum, Func<int> read, Action<int> save, string? suffix = null)
        {
            var row = new DockPanel();
            var label = Label(T(key));
            var field = new TextBox { Width = 88, Margin = new Thickness(5), TextAlignment = TextAlignment.Right,
                Text = read().ToString(Locale) };
            AutomationProperties.SetLabeledBy(field,label);
            field.TextChanged += (_,_) => {
                if (!int.TryParse(field.Text,NumberStyles.None,Locale,out var value) || value < minimum || value == read()) return;
                save(value);
                prefs.Save();
            };
            field.LostKeyboardFocus += (_,_) => field.Text = read().ToString(Locale);
            if (suffix != null)
            {
                var units = Label(suffix);
                DockPanel.SetDock(units,Dock.Right);
                row.Children.Add(units);
            }
            DockPanel.SetDock(field,Dock.Right);
            row.Children.Add(field);
            row.Children.Add(label);
            stack.Children.Add(row);
        }
        NumberSetting("downloadInterval",1,() => prefs.DownloadIntervalSeconds,value => prefs.DownloadIntervalSeconds = value);
        Picker("uploads",[T("instant"),T("batchUploads")],prefs.BatchUploads ? 1 : 0,index => {
            prefs.BatchUploads = index == 1;
            prefs.Save();
        });
        NumberSetting("syncLimit",0,() => prefs.SyncLimitMB,value => prefs.SyncLimitMB = value,"MB");
        stack.Children.Add(Label(T("syncLimitInfo"),12));
        stack.Children.Add(Label(T("syncInfo")));
        if ((prefs.Folder != null || prefs.Server != null) && prefs.SyncKey != null)
        {
            try
            {
                var server = prefs.ReadServer();
                stack.Children.Add(Label(server == null ? prefs.Folder! : $"{server.Service} · {server.Host}:{server.Port} · {server.Path}"));
            }
            catch (Exception) { stack.Children.Add(Label(T("serverError"))); }
            stack.Children.Add(Label(syncState));
            stack.Children.Add(Button(T("syncNow"),async () => { await SyncNow(); if (IsVisible) Layout(true); }));
            stack.Children.Add(Label(T("joinInfo")));
            var secret = new TextBlock { Visibility = Visibility.Collapsed, Margin = new Thickness(5), TextWrapping = TextWrapping.Wrap };
            secretReset = () => { secret.Text = ""; secret.Visibility = Visibility.Collapsed; };
            stack.Children.Add(Button(T("showKey"),() => {
                secret.Text = Convert.ToBase64String(Preferences.Unprotect(prefs.SyncKey!));
                secret.Visibility = Visibility.Visible;
            }));
            stack.Children.Add(secret);
            stack.Children.Add(Button(T("copyKey"),() => {
                var clip = new DataObject();
                clip.SetText(Convert.ToBase64String(Preferences.Unprotect(prefs.SyncKey!)));
                clip.SetData("ExcludeClipboardContentFromMonitorProcessing",new MemoryStream([1]));
                Clipboard.SetDataObject(clip,true);
                ignoreSequence = Desktop.GetClipboardSequenceNumber();
                Notify(T("keyCopied"));
            }));
            stack.Children.Add(Button(T("disconnect"),() => {
                if (syncing) { Notify(T("syncing")); return; }
                prefs.Folder = null; prefs.Server = null; prefs.SyncKey = null; syncState = "";
                prefs.Save(); MenuItems(); Layout(true);
            }));
        }
        else
        {
            var join = new CheckBox { Content = T("join"), Margin = new Thickness(5) };
            stack.Children.Add(join);
            var keyFields = new StackPanel { Visibility = Visibility.Collapsed };
            var keyLabel = Label(T("enterKey"));
            keyLabel.FontWeight = FontWeights.SemiBold;
            var input = new PasswordBox {
                Margin = new Thickness(5,0,5,10), IsEnabled = false, FlowDirection = FlowDirection.LeftToRight
            };
            AutomationProperties.SetLabeledBy(input,keyLabel);
            keyFields.Children.Add(keyLabel);
            keyFields.Children.Add(input);
            join.Click += (_,_) => {
                input.IsEnabled = join.IsChecked == true;
                keyFields.Visibility = input.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
                if (input.IsEnabled) input.Focus(); else input.Clear();
            };
            stack.Children.Add(keyFields);
            var folderSetup = new StackPanel();
            folderSetup.Children.Add(Label(T("folderInfo")));
            folderSetup.Children.Add(Label("iCloud Drive · Google Drive · OneDrive · " + T("other")));
            folderSetup.Children.Add(Button(T("choose"),async () => {
                choosing = true;
                try
                {
                    var dialog = new OpenFolderDialog { Title = T("parent") };
                    if (dialog.ShowDialog(this) != true || !IsVisible) return;
                    var folder = Path.Combine(dialog.FolderName,"Impono History");
                    var joining = join.IsChecked == true;
                    var key = joining ? Convert.FromBase64String(input.Password.Trim()) : RandomNumberGenerator.GetBytes(32);
                    _ = new Archive(folder,key,!joining);
                    prefs.Folder = folder;
                    prefs.SyncKey = Preferences.Protect(key);
                    prefs.Save();
                    MenuItems();
                    await StartSync();
                    if (IsVisible) Layout(true);
                }
                catch (Exception e) { Notify(T(e is CryptographicException or FormatException ? "wrongKey" : "folderError")); }
                finally { choosing = false; }
            }));
            var setup = new ContentControl { Content = folderSetup };
            string[] services = [T("other"),"SFTP","FTP"];
            Picker("service",services,0,index => {
                setup.Content = index == 0 ? folderSetup : ServerSetup(services[index],join,input,tabs);
            });
            stack.Children.Add(setup);
        }
        stack = Tab("privacy");
        ToggleSetting("lockHistory", prefs.Locked, async value => {
            if (await Verify()) { prefs.Locked = value; prefs.Save(); MenuItems(); }
            if (IsVisible) Layout(true);
        });
        stack.Children.Add(Button(T("clear"),async () => {
            if (MessageBox.Show(this,T("clearWarning"),T("clearQuestion"),MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                await Delete(clips.Select(c => c.Id));
        }));
        stack = Tab("about");
        stack.HorizontalAlignment = HorizontalAlignment.Center;
        stack.Children.Add(new Image { Source = Icon, Width = 48, Height = 48, Margin = new Thickness(0,14,0,8) });
        var assembly = Assembly.GetExecutingAssembly();
        var version = assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion;
        var build = Version.Parse(assembly.GetCustomAttribute<AssemblyFileVersionAttribute>()!.Version).Revision;
        var parts = T("versionBuild").Split("%@");
        var versionLabel = Label($"Impono  {parts[0]}{version}{parts[1]}{build}{parts[2]}",16);
        versionLabel.FontWeight = FontWeights.SemiBold;
        versionLabel.TextAlignment = TextAlignment.Center;
        stack.Children.Add(versionLabel);
        const string url = "https://github.com/gdandersson/impono";
        stack.Children.Add(Label(T("aboutCredit").Replace("%@","")));
        stack.Children.Add(Button(url,() => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })));
        stack.Children.Add(Button(T("quit"),Quit));
        tabs.SelectionChanged += (_,e) => {
            if (e.Source != tabs || tabs.SelectedItem is not TabItem item) return;
            settingsTab = (string)item.Tag;
            if (recording != null) { recording = null; Layout(true); }
            secretReset?.Invoke();
        };
        return tabs;
    }
}
