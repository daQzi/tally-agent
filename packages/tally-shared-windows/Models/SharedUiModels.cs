namespace DingPin.Windows.Models;

public enum AppLanguage
{
    System,
    ZhHans,
    En,
    ZhHant,
    Ja,
    Ko,
    De,
    Es,
    Fr,
    PtBR,
    Ru
}

public enum AppAppearanceMode
{
    System,
    Light,
    Dark
}

public enum ThemePalettePreset
{
    CloudAzure,
    GraphiteIvory,
    WarmPaper,
    EmeraldSlate
}

public sealed class AiProviderConfig
{
    public const string DefaultBaseUrl = "https://api.openai.com/v1";

    public string ChannelName { get; set; } = "OpenAI-Compatible";
    public string BaseUrl { get; set; } = DefaultBaseUrl;
    public string ModelName { get; set; } = "gpt-4o-mini";
}
