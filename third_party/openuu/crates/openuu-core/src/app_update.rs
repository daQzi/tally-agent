use std::collections::HashMap;
use std::time::Duration;

use base64::{engine::general_purpose::STANDARD, Engine};
use reqwest::{Client, Url};
use semver::Version;
use serde::{Deserialize, Serialize};

use crate::updater::{releases_list_api, releases_page, UpdateChannel};

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Platform {
    Macos,
    Windows,
    Android,
    Ios,
    IosSimulator,
}

#[derive(Deserialize)]
pub(crate) struct Request {
    platform: Platform,
    arch: String,
    channel: UpdateChannel,
    version: String,
    #[serde(default)]
    build: u64,
    #[serde(default)]
    system_version: String,
    #[serde(default)]
    android_signer: String,
    #[serde(default)]
    debug: bool,
    #[serde(default)]
    manual: bool,
}

#[derive(Debug, Serialize)]
pub(crate) struct Release {
    version: String,
    tag_name: String,
    title: String,
    notes: String,
    html_url: String,
    download_url: String,
    asset_name: String,
    asset_size: u64,
    sha256: String,
    prerelease: bool,
    sparkle_feed_url: Option<String>,
    minimum_version: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct Check {
    release: Option<Release>,
    error: Option<String>,
}

#[derive(Deserialize)]
struct PublishedRelease {
    tag_name: String,
    name: Option<String>,
    body: Option<String>,
    draft: bool,
    prerelease: bool,
    assets: Vec<Asset>,
    #[serde(default)]
    minimum_supported_versions: HashMap<String, HashMap<String, String>>,
    ios_install_url: Option<String>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    browser_download_url: String,
    digest: Option<String>,
    size: u64,
    android: Option<AndroidApk>,
}

#[derive(Deserialize)]
struct AndroidInstall {
    name: String,
    #[serde(flatten)]
    apk: AndroidApk,
}

#[derive(Deserialize)]
struct AndroidApk {
    signer_sha256: String,
    version_code: u64,
}

pub(crate) async fn check(request: &Request) -> Check {
    let timeout = Duration::from_secs(if request.manual { 15 } else { 5 });
    match tokio::time::timeout(timeout, check_releases(request)).await {
        Ok(Ok(release)) => Check {
            release,
            error: None,
        },
        Ok(Err(error)) => Check {
            release: None,
            error: Some(error),
        },
        Err(_) => Check {
            release: None,
            error: Some("timeout".into()),
        },
    }
}

async fn check_releases(request: &Request) -> Result<Option<Release>, String> {
    let current = version(&request.version).ok_or("invalid installed version")?;
    let client = Client::builder()
        .user_agent("Tally/updates")
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            if attempt.url().scheme() == "https" && attempt.previous().len() < 5 {
                attempt.follow()
            } else {
                attempt.stop()
            }
        }))
        .build()
        .map_err(|e| e.to_string())?;
    let releases: Vec<PublishedRelease> = client
        .get(releases_list_api())
        .header("Cache-Control", "no-cache")
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;
    for (release, candidate, asset) in ranked_candidates(&releases, request, &current) {
        let mut minimum = required_minimum(request, release, &current, &candidate)?;
        let sha256 = digest(asset.digest.as_deref());
        let mut download_url = asset.browser_download_url.clone();
        let mut sparkle_feed_url = None;
        match request.platform {
            Platform::Macos => {
                let Some(feed) = release_asset(release, "appcast.xml") else {
                    continue;
                };
                let xml = get_asset(&client, feed)
                    .await?
                    .text()
                    .await
                    .map_err(|e| e.to_string())?;
                let Some(enclosure) = sparkle_enclosure(&xml, release, &candidate, request)? else {
                    continue;
                };
                download_url = enclosure.browser_download_url.clone();
                sparkle_feed_url = Some(feed.browser_download_url.clone());
            }
            Platform::Android => {
                if sha256.is_none() {
                    continue;
                }
                // GitHub lists the metadata file separately from the APK.
                let metadata;
                let apk = if let Some(apk) = asset.android.as_ref() {
                    apk
                } else {
                    let Some(marker) = release_asset(release, "android-install.json") else {
                        continue;
                    };
                    metadata = get_asset(&client, marker).await?
                        .json::<AndroidInstall>().await.map_err(|e| e.to_string())?;
                    if metadata.name != asset.name {
                        continue;
                    }
                    &metadata.apk
                };
                if apk.version_code <= request.build || apk.signer_sha256.len() != 64
                    || !apk.signer_sha256.eq_ignore_ascii_case(&request.android_signer)
                {
                    continue;
                }
            }
            Platform::Windows => {
                if sha256.is_none() {
                    continue;
                }
            }
            Platform::Ios => {
                let Some(url) = release
                    .ios_install_url
                    .clone()
                    .filter(|url| ios_install_link(url))
                else {
                    continue;
                };
                download_url = url;
            }
            Platform::IosSimulator => {
                minimum = None;
            }
        }

        return Ok(Some(Release {
            version: candidate.to_string(),
            tag_name: release.tag_name.clone(),
            title: release
                .name
                .clone()
                .unwrap_or_else(|| format!("Tally {}", release.tag_name)),
            notes: release.body.clone().unwrap_or_default(),
            html_url: if releases_page().contains("github.com/") {
                format!("{}tag/{}", releases_page(), release.tag_name)
            } else {
                format!("{}#{}", releases_page(), release.tag_name)
            },
            download_url,
            asset_name: asset.name.clone(),
            asset_size: asset.size,
            sha256: sha256.unwrap_or_default().into(),
            prerelease: release.prerelease || !candidate.pre.is_empty(),
            sparkle_feed_url,
            minimum_version: minimum,
        }));
    }
    Ok(None)
}

fn version(raw: &str) -> Option<Version> {
    let mut version = Version::parse(raw.trim().trim_start_matches(['v', 'V'])).ok()?;
    version.build = semver::BuildMetadata::EMPTY;
    Some(version)
}

fn ranked_candidates<'a>(
    releases: &'a [PublishedRelease],
    request: &Request,
    current: &Version,
) -> Vec<(&'a PublishedRelease, Version, &'a Asset)> {
    let mut candidates: Vec<_> = releases
        .iter()
        .filter_map(|release| {
            let candidate = version(&release.tag_name)?;
            if release.draft
                || candidate <= *current
                || (request.channel == UpdateChannel::Stable
                    && (release.prerelease || !candidate.pre.is_empty()))
            {
                return None;
            }
            Some((release, candidate, select_asset(release, request)?))
        })
        .collect();
    candidates.sort_by(|lhs, rhs| rhs.1.cmp(&lhs.1));
    candidates
}

fn required_minimum(
    request: &Request,
    manifest: &PublishedRelease,
    current: &Version,
    candidate: &Version,
) -> Result<Option<String>, String> {
    let platform = match request.platform {
        Platform::Macos => "macos",
        Platform::Windows => "windows",
        Platform::Android => "android",
        Platform::Ios => "ios",
        Platform::IosSimulator => return Ok(None),
    };
    let Some(raw) = manifest
        .minimum_supported_versions
        .get(request.channel.as_str())
        .and_then(|platforms| platforms.get(platform))
    else {
        return Ok(None);
    };
    let minimum = version(raw).ok_or("invalid minimum supported version")?;
    if minimum > *candidate || (request.channel == UpdateChannel::Stable && !minimum.pre.is_empty())
    {
        return Err("minimum supported version cannot be installed from this release".into());
    }
    Ok((*current < minimum).then(|| minimum.to_string()))
}

async fn get_asset(client: &Client, asset: &Asset) -> Result<reqwest::Response, String> {
    client
        .get(&asset.browser_download_url)
        .header("Cache-Control", "no-cache")
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(|e| e.to_string())
}

fn digest(raw: Option<&str>) -> Option<&str> {
    let sha256 = raw?.strip_prefix("sha256:")?;
    (sha256.len() == 64 && sha256.bytes().all(|b| b.is_ascii_hexdigit())).then_some(sha256)
}

fn official_asset(release: &PublishedRelease, asset: &Asset) -> bool {
    let valid_name = asset
        .name
        .bytes()
        .all(|c| c.is_ascii_alphanumeric() || b".-_".contains(&c));
    if !valid_name {
        return false;
    }
    let page = releases_page();
    let direct_url = format!("{page}{}/{}", release.tag_name, asset.name);
    let github_url = format!("{page}download/{}/{}", release.tag_name, asset.name);
    asset.browser_download_url == direct_url || asset.browser_download_url == github_url
}

fn release_asset<'a>(release: &'a PublishedRelease, name: &str) -> Option<&'a Asset> {
    release
        .assets
        .iter()
        .find(|asset| asset.name == name && official_asset(release, asset))
}

fn select_asset<'a>(release: &'a PublishedRelease, request: &Request) -> Option<&'a Asset> {
    release
        .assets
        .iter()
        .filter(|asset| official_asset(release, asset))
        .find(|asset| {
            let name = asset.name.to_ascii_lowercase();
            if name.starts_with("tally-meeting-") {
                return false;
            }
            let Some(package) = name
                .strip_prefix("tally-agent-")
                .or_else(|| name.strip_prefix("tally-"))
                .or_else(|| name.strip_prefix("dingpin-"))
            else {
                return false;
            };
            match request.platform {
                Platform::Macos => mac_package(&name, &request.arch),
                Platform::Windows => {
                    request.arch == "x64"
                        && name.contains("x64")
                        && (name.contains("windows") || package.starts_with("setup-"))
                        && (name.ends_with(".exe") || name.ends_with(".msi"))
                }
                Platform::Android => {
                    request.arch == "arm64"
                        && name.contains("android-arm64")
                        && name.ends_with(".apk")
                        && name.contains("-debug") == request.debug
                }
                Platform::Ios => package == "ios-install.json",
                Platform::IosSimulator => {
                    name.contains("ios-simulator") && name.ends_with(".app.zip")
                }
            }
        })
}

fn mac_package(name: &str, arch: &str) -> bool {
    name.contains("macos")
        && (name.ends_with(".zip") || name.ends_with(".dmg"))
        && (name.contains("universal")
            || match arch {
                "arm64" => name.contains("arm64"),
                "x64" => name.contains("x64") || name.contains("x86_64"),
                _ => false,
            })
}

fn ios_install_link(raw: &str) -> bool {
    Url::parse(raw).is_ok_and(|url| {
        url.scheme() == "https"
            && url.username().is_empty()
            && url.password().is_none()
            && match url.host_str() {
                Some("apps.apple.com") => url.path().contains("/app/"),
                Some("testflight.apple.com") => {
                    url.path().starts_with("/join/") && url.path().len() > 6
                }
                _ => false,
            }
    })
}

#[derive(Deserialize)]
struct Rss {
    channel: RssChannel,
}

#[derive(Deserialize)]
struct RssChannel {
    #[serde(rename = "item", default)]
    items: Vec<SparkleItem>,
}

#[derive(Deserialize)]
struct SparkleItem {
    #[serde(rename = "shortVersionString")]
    version: String,
    #[serde(rename = "version")]
    build: u64,
    #[serde(rename = "minimumSystemVersion")]
    minimum_os: Option<String>,
    #[serde(rename = "maximumSystemVersion")]
    maximum_os: Option<String>,
    enclosure: SparkleEnclosure,
}

#[derive(Deserialize)]
struct SparkleEnclosure {
    #[serde(rename = "@url")]
    url: String,
    #[serde(rename = "@edSignature")]
    signature: Option<String>,
}

fn sparkle_enclosure<'a>(
    xml: &str,
    release: &'a PublishedRelease,
    candidate: &Version,
    request: &Request,
) -> Result<Option<&'a Asset>, String> {
    let feed: Rss = quick_xml::de::from_str(xml).map_err(|e| e.to_string())?;
    let Some(item) = feed.channel.items.into_iter().find(|item| {
        version(&item.version).as_ref() == Some(candidate)
            && item.build > request.build
            && item.minimum_os.as_deref().is_none_or(|minimum| {
                crate::updater::compare_semver(&request.system_version, minimum)
                    .is_some_and(|order| order.is_ge())
            })
            && item.maximum_os.as_deref().is_none_or(|maximum| {
                crate::updater::compare_semver(&request.system_version, maximum)
                    .is_some_and(|order| order.is_le())
            })
            && item
                .enclosure
                .signature
                .as_ref()
                .is_some_and(|sig| STANDARD.decode(sig).is_ok_and(|bytes| bytes.len() == 64))
    }) else {
        return Ok(None);
    };
    Ok(release.assets.iter().find(|asset| {
        asset.browser_download_url == item.enclosure.url
            && official_asset(release, asset)
            && mac_package(&asset.name.to_ascii_lowercase(), &request.arch)
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(platform: Platform) -> Request {
        Request {
            platform,
            arch: if platform == Platform::Windows {
                "x64"
            } else {
                "arm64"
            }
            .into(),
            version: "0.9.7".into(),
            channel: UpdateChannel::Stable,
            build: 10207,
            system_version: "15.2.0".into(),
            android_signer: String::new(),
            debug: false,
            manual: false,
        }
    }

    fn release(tag: &str, assets: &[&str]) -> PublishedRelease {
        PublishedRelease {
            tag_name: tag.into(),
            name: None,
            minimum_supported_versions: HashMap::new(),
            ios_install_url: None,
            body: None,
            draft: false,
            prerelease: tag.contains('-'),
            assets: assets
                .iter()
                .map(|name| Asset {
                    name: (*name).into(),
                    browser_download_url: format!("{}{tag}/{name}", releases_page()),
                    size: 100,
                    digest: None,
                    android: None,
                })
                .collect(),
        }
    }

    #[test]
    fn ranks_only_candidates_for_this_platform_arch_and_channel() {
        let releases = [
            release(
                "v0.9.8",
                &[
                    "DingPin-v0.9.8-macOS-universal.zip",
                    "DingPin-v0.9.8-Android-arm64.apk",
                ],
            ),
            release(
                "v0.10.0-beta.2",
                &[
                    "DingPin-v0.10.0-beta.2-Windows-Setup-x64.exe",
                    "DingPin-v0.10.0-beta.2-Android-arm64-debug.apk",
                ],
            ),
            release(
                "v0.10.0",
                &[
                    "DingPin-v0.10.0-Windows-Setup-x64.exe",
                    "DingPin-v0.10.0-iOS-Simulator.app.zip",
                    "DingPin-v0.10.0-macOS-x64.zip",
                ],
            ),
        ];
        let current = version("0.9.7").unwrap();
        let best_tag = |platform| {
            ranked_candidates(&releases, &request(platform), &current)
                .first()
                .map(|(release, _, _)| release.tag_name.as_str())
        };
        assert_eq!(best_tag(Platform::Macos), Some("v0.9.8"));
        assert_eq!(best_tag(Platform::Android), Some("v0.9.8"));
        assert_eq!(best_tag(Platform::Windows), Some("v0.10.0"));
        assert_eq!(best_tag(Platform::Ios), None);
        assert_eq!(best_tag(Platform::IosSimulator), Some("v0.10.0"));
        let mut android = request(Platform::Android);
        android.channel = UpdateChannel::Beta;
        assert_eq!(ranked_candidates(&releases, &android, &current).len(), 1);
        android.debug = true;
        assert_eq!(
            ranked_candidates(&releases, &android, &current)[0]
                .0
                .tag_name,
            "v0.10.0-beta.2"
        );
    }

    #[test]
    fn selects_tally_packages_and_accepts_legacy_installs() {
        for (platform, suffix) in [
            (Platform::Macos, "v1.1.1-macOS-universal.zip"),
            (Platform::Windows, "v1.1.1-Windows-Setup-x64.exe"),
            (Platform::Android, "v1.1.1-Android-arm64.apk"),
            (Platform::Ios, "iOS-Install.json"),
            (Platform::IosSimulator, "v1.1.1-iOS-Simulator.app.zip"),
        ] {
            let tally = format!("Tally-Agent-{suffix}");
            let meeting = format!("Tally-Meeting-{suffix}");
            let legacy = format!("DingPin-{suffix}");
            let entry = release("v1.1.1", &[&meeting, &tally, &legacy]);
            let req = request(platform);
            assert_eq!(select_asset(&entry, &req).unwrap().name, tally);
            let legacy_only = release("v1.1.1", &[&legacy]);
            assert_eq!(select_asset(&legacy_only, &req).unwrap().name, legacy);
        }
    }

    #[test]
    fn rejects_external_and_traversing_downloads() {
        let mut entry = release("v1.1.0", &["Tally-v1.1.0-Android-arm64.apk"]);
        let android = request(Platform::Android);
        assert!(select_asset(&entry, &android).is_some());
        entry.assets[0].browser_download_url =
            format!("{}download/v1.1.0/Tally-v1.1.0-Android-arm64.apk", releases_page());
        assert!(select_asset(&entry, &android).is_some());
        entry.assets[0].browser_download_url = "https://example.org/update.apk".into();
        assert!(select_asset(&entry, &android).is_none());
        let invalid = release("v1.1.0", &["Tally-../other/Android-arm64.apk"]);
        assert!(select_asset(&invalid, &android).is_none());
    }

    #[test]
    fn requires_an_update_only_below_this_platforms_channel_floor() {
        let manifest: PublishedRelease = serde_json::from_str(
            r#"{
            "tag_name": "v0.10.0", "assets": [], "prerelease": false, "draft": false,
            "minimum_supported_versions": {
                "stable": { "macos": "0.9.9" },
                "beta": { "windows": "0.10.0-beta.2" }
            }
        }"#,
        )
        .unwrap();
        let current = version("0.9.8").unwrap();
        let candidate = version("0.10.0").unwrap();
        let mac = request(Platform::Macos);
        assert_eq!(
            required_minimum(&mac, &manifest, &current, &candidate)
                .unwrap()
                .as_deref(),
            Some("0.9.9")
        );
        assert_eq!(
            required_minimum(&mac, &manifest, &version("0.9.9").unwrap(), &candidate).unwrap(),
            None
        );
        let mut windows = request(Platform::Windows);
        assert_eq!(
            required_minimum(&windows, &manifest, &current, &candidate).unwrap(),
            None
        );
        windows.channel = UpdateChannel::Beta;
        assert!(required_minimum(&windows, &manifest, &current, &candidate)
            .unwrap()
            .is_some());
        assert_eq!(
            required_minimum(&mac, &release("v0.10.0", &[]), &current, &candidate).unwrap(),
            None
        );
        assert!(required_minimum(&mac, &manifest, &current, &version("0.9.8").unwrap()).is_err());
    }

    #[test]
    fn mac_install_requires_signed_appcast_matching_version_build_and_system() {
        let release = release("v0.9.8", &["DingPin-v0.9.8-macOS-universal.zip"]);
        let asset_url = &release.assets[0].browser_download_url;
        let signature = STANDARD.encode([42; 64]);
        let xml = format!(
            r#"<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
            <channel><item>
            <sparkle:version>10208</sparkle:version>
            <sparkle:shortVersionString>0.9.8</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>15.2</sparkle:minimumSystemVersion>
            <enclosure url="{asset_url}" sparkle:edSignature="{signature}"/>
            </item></channel></rss>"#
        );
        let mut mac = request(Platform::Macos);
        let candidate = version("0.9.8").unwrap();
        assert!(sparkle_enclosure(&xml, &release, &candidate, &mac)
            .unwrap()
            .is_some());
        let unsigned = xml.replace(&signature, "");
        assert!(sparkle_enclosure(&unsigned, &release, &candidate, &mac)
            .unwrap()
            .is_none());
        mac.system_version = "15.1.0".into();
        assert!(sparkle_enclosure(&xml, &release, &candidate, &mac)
            .unwrap()
            .is_none());
        mac.system_version = "15.2.0".into();
        mac.build = 10208;
        assert!(sparkle_enclosure(&xml, &release, &candidate, &mac)
            .unwrap()
            .is_none());
    }

    #[test]
    fn real_ios_install_link_is_distinct_from_release_assets() {
        assert!(ios_install_link(
            "https://testflight.apple.com/join/test123"
        ));
        assert!(ios_install_link(
            "https://apps.apple.com/cn/app/tally/id123456"
        ));
        assert!(!ios_install_link("https://testflight.apple.com/"));
        assert!(!ios_install_link("https://github.com/example/release.ipa"));
        assert!(!ios_install_link(
            "https://apps.apple.com.example.org/cn/app/tally/id123456"
        ));
    }
}
