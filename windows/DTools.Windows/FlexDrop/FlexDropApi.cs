using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;

namespace DTools.FlexDrop;

public sealed class FlexDropException(string message) : Exception(message);
public sealed class NeedsVerificationException() : Exception("FlexDrop asked for a quick human check.");

public sealed record FlexDropOptions(string Ttl, bool Burn, string Password, bool OnePin);

public enum DownloadState { Waiting, Downloaded, Gone, Unknown }

public abstract record PinMeta
{
    public sealed record NotFound : PinMeta;
    public sealed record NeedsPassword : PinMeta;
    public sealed record Single(string FileName) : PinMeta;
    public sealed record Batch(List<(string Id, string FileName)> Items) : PinMeta;
}

/// Talks to drop.deweysworld.app — same contract as FlexDropKit on the Mac.
///  • /cloud-upload       multipart, ≤25 MB per file, ≤10 files; ttl, burnAfterRead, password, batchMode
///  • /chunked-*          resumable path for single big files (guests 200 MB, signed in 500 MB)
///  • /shortcuts-upload   fallback when the server wants a human check (no options)
///  • /cloud-meta/{pin}, /{pin}, /download/{id}   receiving
public static class FlexDropApi
{
    public const string Base = "https://drop.deweysworld.app";
    public const long SingleLimit = 25L * 1024 * 1024;
    public const long ChunkedLimit = 200L * 1024 * 1024;
    public const long SignedInLimit = 500L * 1024 * 1024;
    public const int MaxFilesPerUpload = 10;
    const int ChunkSize = 6 * 1024 * 1024;

    /// Supplies a Firebase ID token when signed in with Google (sent on /chunked-init).
    public static Func<Task<string?>>? AuthToken;

    static readonly HttpClient Http = new(new SocketsHttpHandler
    {
        AutomaticDecompression = DecompressionMethods.All,
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    })
    { Timeout = TimeSpan.FromMinutes(30) };

    static FlexDropApi()
    {
        Http.DefaultRequestHeaders.UserAgent.ParseAdd($"D-Tools-Windows/{AppInfo.Version}");
    }

    static string DeviceId => Settings.Current.DeviceId;

    // MARK: helpers

    static string Mime(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".jpg" or ".jpeg" => "image/jpeg", ".png" => "image/png", ".gif" => "image/gif", ".webp" => "image/webp",
        ".heic" => "image/heic", ".bmp" => "image/bmp", ".tif" or ".tiff" => "image/tiff", ".svg" => "image/svg+xml",
        ".pdf" => "application/pdf", ".zip" => "application/zip", ".txt" => "text/plain", ".csv" => "text/csv",
        ".mp4" => "video/mp4", ".mov" => "video/quicktime", ".mkv" => "video/x-matroska", ".webm" => "video/webm",
        ".mp3" => "audio/mpeg", ".m4a" => "audio/mp4", ".wav" => "audio/wav",
        ".doc" => "application/msword", ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".xls" => "application/vnd.ms-excel", ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ".ppt" => "application/vnd.ms-powerpoint", ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream",
    };

    /// Writes a multipart body to a temp file so big uploads don't sit in memory.
    static (string path, string boundary) MultipartFile(IEnumerable<KeyValuePair<string, string>> fields, IEnumerable<string> files)
    {
        var boundary = "DTools-" + Guid.NewGuid().ToString("N");
        var body = Path.Combine(Path.GetTempPath(), "flexdrop-" + Guid.NewGuid().ToString("N"));
        using var o = File.Create(body);
        void W(string s) { var b = Encoding.UTF8.GetBytes(s); o.Write(b, 0, b.Length); }
        foreach (var (k, v) in fields)
            W($"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n");
        foreach (var f in files)
        {
            var name = Path.GetFileName(f).Replace("\"", "'");
            W($"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{name}\"\r\nContent-Type: {Mime(f)}\r\n\r\n");
            using (var i = File.OpenRead(f)) i.CopyTo(o, 1 << 20);
            W("\r\n");
        }
        W($"--{boundary}--\r\n");
        return (body, boundary);
    }

    static async Task<JsonObject> Check(HttpResponseMessage resp)
    {
        var text = await resp.Content.ReadAsStringAsync();
        var status = (int)resp.StatusCode;
        if (status == 403 && text.Contains("Verification")) throw new NeedsVerificationException();
        JsonObject? json = null;
        try { json = JsonNode.Parse(text) as JsonObject; } catch { }
        if (status < 200 || status >= 300)
        {
            var e = json?["error"]?.GetValue<string>();
            throw new FlexDropException(e ?? (string.IsNullOrWhiteSpace(text) ? $"FlexDrop error {status}" : text.Trim()));
        }
        return json ?? throw new FlexDropException("FlexDrop sent an unexpected reply.");
    }

    static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    static async Task<JsonObject> PostMultipart(string path, IEnumerable<KeyValuePair<string, string>> fields,
        IEnumerable<string> files, IProgress<long>? progress, CancellationToken ct)
    {
        var (body, boundary) = MultipartFile(fields, files);
        try
        {
            await using var fs = new ProgressStream(File.OpenRead(body), progress);
            using var content = new StreamContent(fs, 81920);
            content.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/form-data; boundary={boundary}");
            content.Headers.ContentLength = new FileInfo(body).Length;
            using var resp = await Http.PostAsync($"{Base}/{path}", content, ct);
            return await Check(resp);
        }
        finally { try { File.Delete(body); } catch { } }
    }

    static SentItem Item(string pin, string? link, string name, FlexDropOptions o) => new()
    {
        Pin = pin, Link = link ?? $"{Base}/{pin}", FileName = name, Date = DateTime.Now,
        Ttl = o.Ttl, Burn = o.Burn, HasPassword = o.Password.Length > 0,
    };

    // MARK: Upload

    /// Small files in one request. Returns one item per PIN.
    public static async Task<List<SentItem>> CloudUpload(IReadOnlyList<string> files, FlexDropOptions o,
        IProgress<long>? progress = null, CancellationToken ct = default)
    {
        var fields = new Dictionary<string, string>
        {
            ["ttl"] = o.Ttl, ["burnAfterRead"] = o.Burn ? "1" : "", ["batchMode"] = o.OnePin && files.Count > 1 ? "1" : "",
            ["password"] = o.Password, ["customPin"] = "", ["deviceId"] = DeviceId, ["turnstileToken"] = "",
        };
        var json = await PostMultipart("cloud-upload", fields, files, progress, ct);
        if (json["isBatch"]?.GetValue<bool>() == true && Str(json["id"]) is { } bid)
            return [Item(bid, Str(json["link"]), $"{files.Count} files", o)];
        if (json["items"] is JsonArray items && items.Count > 0)
            return items.OfType<JsonObject>().Where(i => Str(i["id"]) != null)
                .Select(i => Item(Str(i["id"])!, Str(i["link"]), Str(i["filename"]) ?? "File", o)).ToList();
        var id = Str(json["id"]) ?? throw new FlexDropException("FlexDrop sent an unexpected reply.");
        return [Item(id, Str(json["link"]), Path.GetFileName(files[0]), o)];
    }

    public static async Task<SentItem> UploadText(string text, FlexDropOptions o, CancellationToken ct = default)
    {
        var fields = new Dictionary<string, string>
        {
            ["text"] = text, ["ttl"] = o.Ttl, ["burnAfterRead"] = o.Burn ? "1" : "", ["password"] = o.Password,
            ["customPin"] = "", ["deviceId"] = DeviceId, ["turnstileToken"] = "",
        };
        var json = await PostMultipart("cloud-upload", fields, [], null, ct);
        var id = Str(json["id"]) ?? throw new FlexDropException("FlexDrop sent an unexpected reply.");
        return Item(id, Str(json["link"]), "Text snippet", o);
    }

    /// Fallback with no options (the server wanted a CAPTCHA for /cloud-upload).
    public static async Task<SentItem> ShortcutsUpload(string file, IProgress<long>? progress = null, CancellationToken ct = default)
    {
        var json = await PostMultipart("shortcuts-upload", [], [file], progress, ct);
        var id = Str(json["id"]) ?? throw new FlexDropException("FlexDrop sent an unexpected reply.");
        return Item(id, Str(json["link"]), Path.GetFileName(file), new FlexDropOptions("7d", false, "", false));
    }

    /// One big file via R2 multipart.
    public static async Task<SentItem> ChunkedUpload(string file, FlexDropOptions o, IProgress<long>? progress = null,
        CancellationToken ct = default)
    {
        var size = new FileInfo(file).Length;
        var mime = Mime(file);
        var name = Path.GetFileName(file);
        var bearer = AuthToken != null ? await AuthToken() : null;

        async Task<JsonObject> Post(string path, object payload)
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, $"{Base}/{path}")
            {
                Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json"),
            };
            if (bearer != null) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", bearer);
            using var resp = await Http.SendAsync(req, ct);
            return await Check(resp);
        }

        var init = await Post("chunked-init", new Dictionary<string, object>
        {
            ["filename"] = name, ["type"] = mime, ["size"] = size, ["ttl"] = o.Ttl, ["turnstileToken"] = "", ["deviceId"] = DeviceId,
        });
        var key = Str(init["key"]); var uploadId = Str(init["uploadId"]);
        if (key == null || uploadId == null) throw new FlexDropException("FlexDrop couldn’t start the upload.");

        var parts = new List<Dictionary<string, object>>();
        var buf = new byte[ChunkSize];
        await using (var fs = File.OpenRead(file))
        {
            int partNumber = 1;
            while (true)
            {
                int n = 0;
                while (n < buf.Length)
                {
                    int r = await fs.ReadAsync(buf.AsMemory(n, buf.Length - n), ct);
                    if (r == 0) break;
                    n += r;
                }
                if (n == 0) break;
                var url = $"{Base}/chunked-part?key={Uri.EscapeDataString(key)}&uploadId={Uri.EscapeDataString(uploadId)}&partNumber={partNumber}";
                JsonObject j = null!;
                for (int attempt = 1; ; attempt++)
                {
                    try
                    {
                        await using var ms = new ProgressStream(new MemoryStream(buf, 0, n, false), progress);
                        using var content = new StreamContent(ms);
                        content.Headers.ContentLength = n;
                        using var resp = await Http.PostAsync(url, content, ct);
                        j = await Check(resp);
                        break;
                    }
                    catch (Exception) when (attempt < 3 && !ct.IsCancellationRequested)
                    {
                        await Task.Delay(1500 * attempt, ct);
                    }
                }
                var pn = j["partNumber"] is JsonValue pv && pv.TryGetValue<int>(out var p) ? p : partNumber;
                parts.Add(new() { ["partNumber"] = pn, ["etag"] = Str(j["etag"]) ?? "" });
                partNumber++;
            }
        }

        var done = await Post("chunked-complete", new Dictionary<string, object>
        {
            ["key"] = key, ["uploadId"] = uploadId, ["parts"] = parts, ["filename"] = name, ["type"] = mime,
            ["burnAfterRead"] = o.Burn, ["ttl"] = o.Ttl, ["customPin"] = "", ["password"] = o.Password, ["deviceId"] = DeviceId,
        });
        var id = Str(done["id"]) ?? throw new FlexDropException("FlexDrop sent an unexpected reply.");
        return Item(id, Str(done["link"]), name, o);
    }

    public static async Task Delete(string pin)
    {
        try
        {
            // Built by hand: .NET's MultipartFormDataContent leaves name= unquoted, which the Worker ignores.
            var boundary = "DTools-" + Guid.NewGuid().ToString("N");
            var body = $"--{boundary}\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n{pin}\r\n--{boundary}--\r\n";
            using var content = new StringContent(body, Encoding.UTF8);
            content.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/form-data; boundary={boundary}");
            using var _ = await Http.PostAsync($"{Base}/cloud-delete", content);
        }
        catch { }
    }

    // MARK: Receive

    /// Has someone downloaded this PIN yet? (/cloud-meta isn't rate-limited.)
    public static async Task<(DownloadState state, DateTime? at)> DownloadStatus(string pin)
    {
        try
        {
            using var resp = await Http.GetAsync($"{Base}/cloud-meta/{Uri.EscapeDataString(pin)}");
            if (resp.StatusCode == HttpStatusCode.NotFound) return (DownloadState.Gone, null);
            var j = JsonNode.Parse(await resp.Content.ReadAsStringAsync()) as JsonObject;
            if (j == null) return (DownloadState.Unknown, null);
            if (j["found"] is JsonValue f && f.TryGetValue<bool>(out var found) && !found) return (DownloadState.Gone, null);
            if (j["passwordProtected"] is JsonValue pp && pp.TryGetValue<bool>(out var p) && p) return (DownloadState.Unknown, null);
            if (j["downloadedAt"] is JsonValue d && d.TryGetValue<double>(out var ms))
                return (DownloadState.Downloaded, DateTimeOffset.FromUnixTimeMilliseconds((long)ms).LocalDateTime);
            return (DownloadState.Waiting, null);
        }
        catch { return (DownloadState.Unknown, null); }
    }

    public static async Task<PinMeta> Meta(string pin, string? password)
    {
        var url = $"{Base}/cloud-meta/{Uri.EscapeDataString(pin)}";
        if (!string.IsNullOrEmpty(password)) url += "?pw=" + Uri.EscapeDataString(password);
        using var resp = await Http.GetAsync(url);
        if (resp.StatusCode == HttpStatusCode.NotFound) return new PinMeta.NotFound();
        JsonObject? j = null;
        try { j = JsonNode.Parse(await resp.Content.ReadAsStringAsync()) as JsonObject; } catch { }
        if (j == null || !(j["found"] is JsonValue f && f.TryGetValue<bool>(out var found) && found)) return new PinMeta.NotFound();
        if (j["passwordProtected"] is JsonValue pp && pp.TryGetValue<bool>(out var p) && p) return new PinMeta.NeedsPassword();
        if (j["isBatch"] is JsonValue b && b.TryGetValue<bool>(out var isBatch) && isBatch)
        {
            var items = (j["items"] as JsonArray ?? []).OfType<JsonObject>()
                .Where(i => Str(i["id"]) != null)
                .Select(i => (Str(i["id"])!, Str(i["filename"]) ?? "file")).ToList();
            return new PinMeta.Batch(items);
        }
        return new PinMeta.Single(Str(j["filename"]) ?? "download");
    }

    /// Downloads `path` (a PIN or download/{id}) into `dir`, never overwriting.
    public static async Task<string> Download(string path, string? password, string saveAs, string dir,
        IProgress<(long done, long? total)>? progress = null, CancellationToken ct = default)
    {
        var url = $"{Base}/{path}?device={DeviceId}";
        if (!string.IsNullOrEmpty(password)) url += "&pw=" + Uri.EscapeDataString(password);
        using var resp = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct);
        if (resp.StatusCode != HttpStatusCode.OK) throw new FlexDropException($"Download failed ({(int)resp.StatusCode}).");
        var safe = string.Join("-", saveAs.Split(Path.GetInvalidFileNameChars(), StringSplitOptions.RemoveEmptyEntries)).Trim();
        if (safe.Length == 0) safe = "download";
        var dest = FileUtil.Unique(Path.Combine(dir, safe));
        var tmp = dest + ".part";
        var total = resp.Content.Headers.ContentLength;
        try
        {
            await using (var src = await resp.Content.ReadAsStreamAsync(ct))
            await using (var o = File.Create(tmp))
            {
                var buf = new byte[1 << 16];
                long done = 0;
                int n;
                while ((n = await src.ReadAsync(buf, ct)) > 0)
                {
                    await o.WriteAsync(buf.AsMemory(0, n), ct);
                    done += n;
                    progress?.Report((done, total));
                }
            }
            File.Move(tmp, dest);
        }
        catch { try { File.Delete(tmp); } catch { } throw; }
        return dest;
    }
}

/// Reports bytes as the HTTP stack reads them.
sealed class ProgressStream(Stream inner, IProgress<long>? progress) : Stream
{
    public override bool CanRead => true;
    public override bool CanSeek => inner.CanSeek;
    public override bool CanWrite => false;
    public override long Length => inner.Length;
    public override long Position { get => inner.Position; set => inner.Position = value; }
    public override void Flush() { }
    public override int Read(byte[] buffer, int offset, int count)
    {
        int n = inner.Read(buffer, offset, count);
        if (n > 0) progress?.Report(n);
        return n;
    }
    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
    {
        int n = await inner.ReadAsync(buffer, ct);
        if (n > 0) progress?.Report(n);
        return n;
    }
    public override long Seek(long offset, SeekOrigin origin) => inner.Seek(offset, origin);
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    protected override void Dispose(bool disposing) { if (disposing) inner.Dispose(); base.Dispose(disposing); }
}
