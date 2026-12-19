using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using System.Web;
using DTools.UI;

namespace DTools.FlexDrop;

/// "Sign in with Google" for FlexDrop (uploads up to 500 MB instead of 200 MB).
///
/// D-Tools opens https://d-tools.deweysworld.app/signin?state=…; after Google sign-in the page hands a
/// Firebase refresh token back through dtools://auth?state=…#rt=…. The refresh token is stored encrypted
/// with Windows DPAPI (only this Windows account can read it); short-lived ID tokens are minted on demand.
public static class Account
{
    const string ApiKey = "AIzaSyCkkS7Ma4VpRe9O0rQsu_XmRyF2nkKlBkc";   // FlexDrop's public Firebase web key
    static readonly byte[] Entropy = Encoding.UTF8.GetBytes("DeweysWorld.DTools.FlexDropAccount");
    static string TokenFile => Path.Combine(AppInfo.DataDir, "account.bin");
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };

    static string? _pendingState;
    static string? _idToken;
    static DateTime _idTokenExpiry = DateTime.MinValue;

    public static event Action? Changed;
    public static bool Waiting => _pendingState != null;
    public static string? Problem { get; private set; }
    public static string? Email => SignedIn ? Settings.Current.AccountEmail : null;
    public static string? Name => SignedIn ? Settings.Current.AccountName : null;
    public static bool SignedIn => Settings.Current.AccountEmail != null && File.Exists(TokenFile);

    public static void Init() => FlexDropApi.AuthToken = CurrentIdToken;

    static void Notify() => App.Current?.Dispatcher.BeginInvoke(() => Changed?.Invoke());

    public static void SignIn()
    {
        const string chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
        var state = new string(Enumerable.Range(0, 32).Select(_ => chars[RandomNumberGenerator.GetInt32(chars.Length)]).ToArray());
        _pendingState = state;
        Problem = null;
        Notify();
        try { Process.Start(new ProcessStartInfo($"{AppInfo.Site}/signin?state={state}&p=win") { UseShellExecute = true }); }
        catch (Exception ex) { Problem = "Couldn’t open your browser: " + ex.Message; _pendingState = null; }
        // Stop showing "waiting" if the user gives up.
        _ = Task.Delay(TimeSpan.FromMinutes(5)).ContinueWith(_ => { if (_pendingState == state) { _pendingState = null; Notify(); } });
        Notify();
    }

    public static void CancelSignIn() { _pendingState = null; Notify(); }

    public static void SignOut(bool quiet = false)
    {
        try { File.Delete(TokenFile); } catch { }
        _idToken = null;
        _idTokenExpiry = DateTime.MinValue;
        var s = Settings.Current;
        s.AccountEmail = s.AccountName = s.AccountUid = null;
        s.Touch();
        Notify();
        if (!quiet) App.Current?.Dispatcher.BeginInvoke(() => Toast.Show("Signed out of FlexDrop", ToastKind.Info));
    }

    /// Handles dtools://auth?state=…#rt=…&amp;email=…&amp;name=…
    public static void Handle(string link)
    {
        if (!Uri.TryCreate(link, UriKind.Absolute, out var uri) || uri.Scheme != "dtools" || uri.Host != "auth") return;
        var q = HttpUtility.ParseQueryString(uri.Query);
        var state = q["state"];
        if (state == null || state != _pendingState)
        {
            Problem = "That sign-in link wasn’t started from this PC. Try again.";
            Notify();
            Flyout.Toggle(forceShow: true, tab: "settings");
            return;
        }
        _pendingState = null;
        // The Mac app gets these in the fragment; on Windows the page puts them in the query, because some
        // browsers drop the fragment when handing a custom-scheme link to an app. Accept both.
        var f = HttpUtility.ParseQueryString(uri.Fragment.TrimStart('#'));
        string? V(string k) => !string.IsNullOrEmpty(f[k]) ? f[k] : string.IsNullOrEmpty(q[k]) ? null : q[k];
        var rt = V("rt");
        if (rt == null) { Problem = "Sign-in didn’t finish. Try again."; Notify(); return; }
        SaveRefreshToken(rt);
        var s = Settings.Current;
        s.AccountEmail = V("email") ?? "Google account";
        s.AccountName = V("name");
        s.Touch();
        _idToken = null;
        Notify();
        _ = Task.Run(async () =>
        {
            var ok = await CurrentIdToken() != null;
            App.Current?.Dispatcher.BeginInvoke(() =>
            {
                if (ok) Toast.Show("Signed in · FlexDrop files up to 500 MB", ToastKind.Success);
                else { SignOut(quiet: true); Problem = "Signed in, but FlexDrop didn’t accept the token. Try again."; Notify(); }
                Flyout.Toggle(forceShow: true, tab: "settings");
            });
        });
    }

    /// A fresh Firebase ID token (cached until 5 minutes before expiry), or null when signed out.
    public static async Task<string?> CurrentIdToken()
    {
        if (_idToken != null && DateTime.UtcNow < _idTokenExpiry) return _idToken;
        var rt = LoadRefreshToken();
        if (rt == null) return null;
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, $"https://securetoken.googleapis.com/v1/token?key={ApiKey}")
            {
                Content = new FormUrlEncodedContent(new Dictionary<string, string> { ["grant_type"] = "refresh_token", ["refresh_token"] = rt }),
            };
            req.Headers.Referrer = new Uri("https://drop.deweysworld.app/");
            using var resp = await Http.SendAsync(req);
            var j = JsonNode.Parse(await resp.Content.ReadAsStringAsync()) as JsonObject;
            if ((int)resp.StatusCode == 400)
            {
                var err = j?["error"]?["message"]?.GetValue<string>();
                if (err is "TOKEN_EXPIRED" or "USER_DISABLED" or "USER_NOT_FOUND" or "INVALID_REFRESH_TOKEN")
                {
                    SignOut(quiet: true);
                    Problem = "Your FlexDrop sign-in expired. Sign in again.";
                    Notify();
                    return null;
                }
            }
            var token = j?["id_token"]?.GetValue<string>();
            if (token == null) return null;
            var expires = double.TryParse(j?["expires_in"]?.GetValue<string>(), out var e) ? e : 3600;
            if (j?["refresh_token"]?.GetValue<string>() is { } newRt && newRt != rt) SaveRefreshToken(newRt);
            if (j?["user_id"]?.GetValue<string>() is { } uid && uid != Settings.Current.AccountUid)
            {
                Settings.Current.AccountUid = uid;
                Settings.Current.Save();
            }
            _idToken = token;
            _idTokenExpiry = DateTime.UtcNow.AddSeconds(expires - 300);
            return token;
        }
        catch (Exception ex)
        {
            Log.Write("Account", ex.Message);
            return null;
        }
    }

    // MARK: DPAPI storage

    static string? LoadRefreshToken()
    {
        try
        {
            if (!File.Exists(TokenFile)) return null;
            return Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(TokenFile), Entropy, DataProtectionScope.CurrentUser));
        }
        catch { return null; }
    }

    static void SaveRefreshToken(string t)
    {
        var data = ProtectedData.Protect(Encoding.UTF8.GetBytes(t), Entropy, DataProtectionScope.CurrentUser);
        var tmp = TokenFile + ".tmp";
        File.WriteAllBytes(tmp, data);
        File.Move(tmp, TokenFile, true);
    }
}
