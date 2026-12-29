using System;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using static Impono.Messages;

namespace Impono;

public sealed partial class Shelf
{
    StackPanel ServerSetup(string service, CheckBox join, PasswordBox input, Control settings)
    {
        var fields = new StackPanel();
        TextBox Field(string key, string value = "")
        {
            fields.Children.Add(Label(T(key)));
            var field = new TextBox { Text = value, Margin = new Thickness(5) };
            fields.Children.Add(field);
            return field;
        }
        var host = Field("host");
        var port = Field("port", service == "SFTP" ? "22" : "21");
        var username = Field("username");
        fields.Children.Add(Label(T("password")));
        var password = new PasswordBox { Margin = new Thickness(5) };
        fields.Children.Add(password);
        var path = Field("path",".");
        fields.Children.Add(Label(T("serverInfo"),12));
        var pin = Label("");
        var status = Label("");
        var confirm = new CheckBox { Content = Label(T(service == "FTP" ? "ftpWarning" : "verifyHostKey")),
                                     IsEnabled = service == "FTP", Margin = new Thickness(5) };
        ServerProfile Profile()
        {
            if (!int.TryParse(port.Text,out int number)) throw new ArgumentException();
            var server = new ServerProfile(service,host.Text.Trim(),number,username.Text,password.Password,path.Text,pin.Text);
            if (!server.Valid) throw new ArgumentException();
            return server;
        }
        void Reset()
        {
            pin.Text = status.Text = "";
            confirm.IsChecked = false;
            confirm.IsEnabled = service == "FTP";
        }
        host.TextChanged += (_,_) => Reset();
        port.TextChanged += (_,_) => Reset();
        username.TextChanged += (_,_) => status.Text = "";
        password.PasswordChanged += (_,_) => status.Text = "";
        path.TextChanged += (_,_) => status.Text = "";
        if (service == "SFTP")
        {
            fields.Children.Add(Button(T("readHostKey"),async () => {
                settings.IsEnabled = false;
                Reset();
                try
                {
                    var profile = Profile();
                    pin.Text = await Task.Run(profile.ReadFingerprint);
                    confirm.IsEnabled = true;
                }
                catch (Exception e) { status.Text = T(e is ArgumentException ? "invalidServer" : "serverError"); }
                finally { settings.IsEnabled = true; }
            }));
            fields.Children.Add(pin);
        }
        fields.Children.Add(confirm);
        var test = Button(T("testConnection"),async () => {
            if (confirm.IsChecked != true) return;
            settings.IsEnabled = false;
            status.Text = T("testingConnection");
            try
            {
                var server = Profile();
                await Task.Run(server.TestConnection);
                status.Text = T("connectionOK");
            }
            catch (HostChangedException)
            {
                Reset();
                status.Text = T("hostChanged");
            }
            catch (Exception e) { status.Text = T(e is ArgumentException ? "invalidServer" : "connectionFailed"); }
            finally { settings.IsEnabled = true; }
        });
        fields.Children.Add(test);
        fields.Children.Add(status);
        var enable = Button(T("enableSync"),async () => {
            if (confirm.IsChecked != true || prefs.Folder != null || prefs.Server != null) return;
            settings.IsEnabled = false;
            try
            {
                var server = Profile();
                var joining = join.IsChecked == true;
                var key = joining ? Convert.FromBase64String(input.Password.Trim()) : RandomNumberGenerator.GetBytes(32);
                if (key.Length != 32) throw new FormatException();
                var protectedKey = Preferences.Protect(key);
                var protectedProfile = Preferences.Protect(JsonSerializer.SerializeToUtf8Bytes(server));
                status.Text = T("syncing");
                await Task.Run(() => server.Prepare(key,joining));
                prefs.Server = protectedProfile;
                prefs.SyncKey = protectedKey;
                prefs.Save();
                MenuItems();
                password.Clear();
                input.Clear();
                await StartSync();
                if (IsVisible && preferences) Layout(true);
            }
            catch (Exception e)
            {
                status.Text = T(e switch {
                    HostChangedException => "hostChanged",
                    CryptographicException or FormatException => "wrongKey",
                    ArgumentException => "invalidServer",
                    _ => "serverError"
                });
            }
            finally { settings.IsEnabled = true; }
        });
        test.IsEnabled = enable.IsEnabled = false;
        confirm.Checked += (_,_) => test.IsEnabled = enable.IsEnabled = true;
        confirm.Unchecked += (_,_) => {
            test.IsEnabled = enable.IsEnabled = false;
            status.Text = "";
        };
        fields.Children.Add(enable);
        return fields;
    }
}
