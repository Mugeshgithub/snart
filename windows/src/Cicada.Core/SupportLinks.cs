// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Runtime.InteropServices;

namespace Cicada;

/// Where a user gets help, and the pages the app links to (the Mac's `Support`): one place, so the
/// tray menu, Settings, About and the sign-in all say the same.
public static class SupportLinks
{
    public const string Email = "hello@cognivexai.eu";
    public const string Site = "https://snart.cognivexai.eu/";
    public const string Privacy = "https://snart.cognivexai.eu/privacy/";
    public const string Terms = "https://snart.cognivexai.eu/terms/";

    /// This build's version ("0.2.0", from VERSION), the same for every project.
    public static string Version => typeof(SupportLinks).Assembly.GetName().Version?.ToString(3) ?? "0";
    /// What every request says it comes from: Snart's server logs and GitHub see the real version.
    public static string UserAgent => "Snart-Windows/" + Version;

    /// A mail to support with the version and Windows filled in, so the first reply can already help.
    public static string Mail(string version, string? os = null)
    {
        os ??= RuntimeInformation.OSDescription;
        return $"mailto:{Email}?subject={Uri.EscapeDataString($"Snart {version} feedback")}&body={Uri.EscapeDataString($"\n\n\nSnart {version} beta, {os}")}";
    }
}
