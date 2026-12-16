using System;
using System.Net.Http;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using XlaBoot.Provisioning;

namespace XlaBoot;

/// <summary>A newer build of the app than the one running.</summary>
public sealed record AppRelease(long VersionCode, string VersionName, Uri Url);

/// <summary>
/// Tells the user when a newer APK has been published. The app is sideloaded, so nothing else will.
///
/// It only points at the download: installing an APK from inside the app would need REQUEST_INSTALL_PACKAGES,
/// which we deliberately do not hold, and the browser plus Android's own installer already does it properly.
///
/// Each GitHub release carries <c>app-version.json</c> (the release workflow writes it):
/// <c>{ "versionCode": 262560315, "versionName": "1.0", "url": "https://.../XIVLauncher.apk" }</c>. A missing file,
/// no network or a malformed answer all mean "no update" - this must never get in the way of playing.
/// </summary>
public static class AppUpdate
{
    public const string FileName = "app-version.json";

    /// <summary>
    /// GitHub serves this path from the newest non-prerelease release. It is a plain redirect, not the REST API, so it
    /// isn't subject to the API's per-IP rate limit.
    /// </summary>
    public static readonly Uri LatestReleaseUrl =
        new("https://github.com/ZeroTheScyther/XIVLauncher-Android/releases/latest/download/" + FileName);

    /// <summary>The newest releases, pre-releases included. REST API, so rate limited per IP; unstable builds only.</summary>
    public static readonly Uri ReleaseListUrl =
        new("https://api.github.com/repos/ZeroTheScyther/XIVLauncher-Android/releases?per_page=10");

    private const string DownloadBase = "https://github.com/ZeroTheScyther/XIVLauncher-Android/releases/download/";

    /// <summary>Test builds are tagged vX.Y.Z-unstable[.N] and published as GitHub pre-releases.</summary>
    public static bool IsUnstable(string versionName) =>
        versionName.Contains("-unstable", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Stable and unstable builds are separate apps (different package ids), so each only follows its own releases.
    /// </summary>
    public static async Task<AppRelease?> CheckAsync(long runningVersionCode, string runningVersionName, HttpClient http,
        CancellationToken cancel)
    {
        if (!IsUnstable(runningVersionName))
            return await FetchAsync(LatestReleaseUrl, runningVersionCode, http, cancel).ConfigureAwait(false);

        var tag = await NewestUnstableTagAsync(http, cancel).ConfigureAwait(false);
        return tag == null
            ? null
            : await FetchAsync(new Uri(DownloadBase + Uri.EscapeDataString(tag) + "/" + FileName), runningVersionCode,
                http, cancel).ConfigureAwait(false);
    }

    private static async Task<AppRelease?> FetchAsync(Uri url, long runningVersionCode, HttpClient http,
        CancellationToken cancel)
    {
        try
        {
            using var response = await http.GetAsync(url, cancel).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
                return null;
            var json = await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false);
            return Parse(json, runningVersionCode);
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !cancel.IsCancellationRequested)
        {
            Console.WriteLine($"XlaLauncher: update check skipped ({ex.GetType().Name})");
            return null;
        }
    }

    private static async Task<string?> NewestUnstableTagAsync(HttpClient http, CancellationToken cancel)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, ReleaseListUrl);
            request.Headers.UserAgent.ParseAdd("XIVLauncher-Android");
            request.Headers.Accept.ParseAdd("application/vnd.github+json");
            using var response = await http.SendAsync(request, cancel).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
                return null;
            return PickUnstableTag(await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false));
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !cancel.IsCancellationRequested)
        {
            Console.WriteLine($"XlaLauncher: unstable update check skipped ({ex.GetType().Name})");
            return null;
        }
    }

    /// <summary>The first published unstable pre-release in a GitHub release list (the API lists newest first).</summary>
    public static string? PickUnstableTag(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            foreach (var release in doc.RootElement.EnumerateArray())
            {
                if (release.TryGetProperty("draft", out var draft) && draft.GetBoolean())
                    continue;
                if (!release.TryGetProperty("prerelease", out var pre) || !pre.GetBoolean())
                    continue;
                var tag = release.TryGetProperty("tag_name", out var t) ? t.GetString() : null;
                if (tag != null && IsUnstable(tag))
                    return tag;
            }
        }
        catch (Exception)
        {
        }
        return null;
    }

    /// <summary>The release described by <paramref name="json"/> if it is newer than the running build.</summary>
    public static AppRelease? Parse(string json, long runningVersionCode)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var code = root.GetProperty("versionCode").GetInt64();
            var name = root.TryGetProperty("versionName", out var n) ? n.GetString() ?? "" : "";
            var url = root.GetProperty("url").GetString();
            if (code <= runningVersionCode || !Uri.TryCreate(url, UriKind.Absolute, out var uri)
                || uri.Scheme != Uri.UriSchemeHttps)
                return null;
            return new AppRelease(code, name, uri);
        }
        catch (Exception)
        {
            return null;
        }
    }
}
