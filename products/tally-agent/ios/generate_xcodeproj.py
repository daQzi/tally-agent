#!/usr/bin/env python3
"""Zero-dependency Xcode project generator for DingPin iOS (`products/tally-agent/ios/DingPin.xcodeproj`)."""

from __future__ import annotations

import hashlib
from pathlib import Path

IOS_DIR = Path(__file__).resolve().parent
PROJECT_DIR = IOS_DIR / "DingPin.xcodeproj"
LOCALES = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "es", "fr", "pt-BR", "ru"]


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


SHARED_APPLE_MOTION_DIR = IOS_DIR.parents[2] / "packages" / "tally-shared-apple" / "Sources" / "TallySharedUI" / "Motion"
SHARED_MOTION_FILES = [
    "BrushedReelSurfaces.swift",
    "LaunchCamera.swift",
    "MagneticIslandMotion.swift",
]


def collect_swift_sources() -> list[tuple[str, str]]:
    """Return sorted list of `(relative_path, filename)` under `Sources/` plus canonical shared Apple Motion UI."""
    out: list[tuple[str, str]] = []
    for path in sorted((IOS_DIR / "Sources").rglob("*.swift")):
        rel = path.relative_to(IOS_DIR).as_posix()
        out.append((rel, path.name))
    for name in SHARED_MOTION_FILES:
        shared_path = SHARED_APPLE_MOTION_DIR / name
        if not shared_path.exists():
            raise RuntimeError(f"Missing canonical shared Motion source: {shared_path}")
        rel = f"../../../packages/tally-shared-apple/Sources/TallySharedUI/Motion/{name}"
        out.append((rel, name))
    return out


def generate() -> Path:
    swift_files = collect_swift_sources()
    if not swift_files:
        raise RuntimeError("No Swift sources found under products/tally-agent/ios/Sources")

    PROJECT_DIR.mkdir(parents=True, exist_ok=True)

    pbx_proj_id = uid("project:DingPin")
    main_group_id = uid("group:main")
    sources_group_id = uid("group:Sources")
    resources_group_id = uid("group:Resources")
    frameworks_group_id = uid("group:Frameworks")
    products_group_id = uid("group:Products")

    target_id = uid("target:DingPin")
    app_product_id = uid("product:Tally.app")
    sources_phase_id = uid("phase:Sources")
    frameworks_phase_id = uid("phase:Frameworks")
    resources_phase_id = uid("phase:Resources")
    embed_phase_id = uid("phase:EmbedFrameworks")

    proj_cfg_list_id = uid("cfglist:project")
    proj_cfg_debug_id = uid("cfg:project:Debug")
    proj_cfg_release_id = uid("cfg:project:Release")
    tgt_cfg_list_id = uid("cfglist:target")
    tgt_cfg_debug_id = uid("cfg:target:Debug")
    tgt_cfg_release_id = uid("cfg:target:Release")

    xcassets_ref_id = uid("fileref:Assets.xcassets")
    xcassets_build_id = uid("buildfile:Assets.xcassets")
    infoplist_ref_id = uid("fileref:Info.plist")

    xcfw_ref_id = uid("fileref:DingPinTransport.xcframework")
    xcfw_link_build_id = uid("buildfile:link:DingPinTransport.xcframework")

    sys_frameworks = [
        "AVFoundation.framework",
        "VideoToolbox.framework",
        "CoreMedia.framework",
        "AudioToolbox.framework",
        "Network.framework",
        "Speech.framework",
        "UserNotifications.framework",
        "Security.framework",
        "SystemConfiguration.framework",
    ]
    sys_fw_refs: list[tuple[str, str, str]] = [
        (uid(f"fileref:sysfw:{name}"), uid(f"buildfile:sysfw:{name}"), name)
        for name in sys_frameworks
    ]

    # Variant groups for Localizable.strings & InfoPlist.strings
    variant_groups = {}
    for table in ("Localizable.strings", "InfoPlist.strings"):
        vg_id = uid(f"vgroup:{table}")
        bf_id = uid(f"buildfile:{table}")
        children = []
        for loc in LOCALES:
            f_id = uid(f"fileref:{loc}:{table}")
            children.append((loc, f_id, f"{loc}.lproj/{table}"))
        variant_groups[table] = (vg_id, bf_id, children)

    lines: list[str] = []
    w = lines.append

    w("// !$*UTF8*$!")
    w("{")
    w("\tarchiveVersion = 1;")
    w("\tclasses = {")
    w("\t};")
    w("\tobjectVersion = 56;")
    w("\tobjects = {")
    w("")
    w("/* Begin PBXBuildFile section */")
    for rel, _ in swift_files:
        bf = uid(f"buildfile:swift:{rel}")
        fr = uid(f"fileref:swift:{rel}")
        w(f"\t\t{bf} /* {rel} in Sources */ = {{isa = PBXBuildFile; fileRef = {fr} /* {rel} */; }};")
    w(f"\t\t{xcassets_build_id} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {xcassets_ref_id} /* Assets.xcassets */; }};")
    for table, (vg_id, bf_id, _) in variant_groups.items():
        w(f"\t\t{bf_id} /* {table} in Resources */ = {{isa = PBXBuildFile; fileRef = {vg_id} /* {table} */; }};")
    w(f"\t\t{xcfw_link_build_id} /* DingPinTransport.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {xcfw_ref_id} /* DingPinTransport.xcframework */; }};")
    for fr_id, bf_id, fw_name in sys_fw_refs:
        w(f"\t\t{bf_id} /* {fw_name} in Frameworks */ = {{isa = PBXBuildFile; fileRef = {fr_id} /* {fw_name} */; }};")
    w("/* End PBXBuildFile section */")
    w("")

    w("/* Begin PBXCopyFilesBuildPhase section */")
    w(f"\t\t{embed_phase_id} /* Embed Frameworks */ = {{")
    w("\t\t\tisa = PBXCopyFilesBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tdstPath = \"\";")
    w("\t\t\tdstSubfolderSpec = 10;")
    w("\t\t\tfiles = (")
    w("\t\t\t);")
    w("\t\t\tname = \"Embed Frameworks\";")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXCopyFilesBuildPhase section */")
    w("")

    w("/* Begin PBXFileReference section */")
    w(f"\t\t{app_product_id} /* Tally.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Tally.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
    for rel, name in swift_files:
        fr = uid(f"fileref:swift:{rel}")
        w(f"\t\t{fr} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = \"{name}\"; path = \"{rel}\"; sourceTree = \"<group>\"; }};")
    w(f"\t\t{xcassets_ref_id} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = Resources/Assets.xcassets; sourceTree = \"<group>\"; }};")
    w(f"\t\t{infoplist_ref_id} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = Resources/Info.plist; sourceTree = \"<group>\"; }};")
    w(f"\t\t{xcfw_ref_id} /* DingPinTransport.xcframework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; name = DingPinTransport.xcframework; path = Frameworks/DingPinTransport.xcframework; sourceTree = \"<group>\"; }};")
    for _, (_, _, children) in variant_groups.items():
        for loc, f_id, rel in children:
            w(f"\t\t{f_id} /* {loc} */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = \"{loc}\"; path = \"Resources/{rel}\"; sourceTree = \"<group>\"; }};")
    for fr_id, _, fw_name in sys_fw_refs:
        w(f"\t\t{fr_id} /* {fw_name} */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = {fw_name}; path = System/Library/Frameworks/{fw_name}; sourceTree = SDKROOT; }};")
    w("/* End PBXFileReference section */")
    w("")

    w("/* Begin PBXFrameworksBuildPhase section */")
    w(f"\t\t{frameworks_phase_id} /* Frameworks */ = {{")
    w("\t\t\tisa = PBXFrameworksBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    w(f"\t\t\t\t{xcfw_link_build_id} /* DingPinTransport.xcframework in Frameworks */,")
    for _, bf_id, fw_name in sys_fw_refs:
        w(f"\t\t\t\t{bf_id} /* {fw_name} in Frameworks */,")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXFrameworksBuildPhase section */")
    w("")

    w("/* Begin PBXGroup section */")
    w(f"\t\t{main_group_id} = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{sources_group_id} /* Sources */,")
    w(f"\t\t\t\t{resources_group_id} /* Resources */,")
    w(f"\t\t\t\t{frameworks_group_id} /* Frameworks */,")
    w(f"\t\t\t\t{products_group_id} /* Products */,")
    w("\t\t\t);")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w(f"\t\t{sources_group_id} /* Sources */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    for rel, _ in swift_files:
        w(f"\t\t\t\t{uid(f'fileref:swift:{rel}')} /* {rel} */,")
    w("\t\t\t);")
    w("\t\t\tname = Sources;")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w(f"\t\t{resources_group_id} /* Resources */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{infoplist_ref_id} /* Info.plist */,")
    w(f"\t\t\t\t{xcassets_ref_id} /* Assets.xcassets */,")
    for table, (vg_id, _, _) in variant_groups.items():
        w(f"\t\t\t\t{vg_id} /* {table} */,")
    w("\t\t\t);")
    w("\t\t\tname = Resources;")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w(f"\t\t{frameworks_group_id} /* Frameworks */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{xcfw_ref_id} /* DingPinTransport.xcframework */,")
    for fr_id, _, fw_name in sys_fw_refs:
        w(f"\t\t\t\t{fr_id} /* {fw_name} */,")
    w("\t\t\t);")
    w("\t\t\tname = Frameworks;")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w(f"\t\t{products_group_id} /* Products */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{app_product_id} /* Tally.app */,")
    w("\t\t\t);")
    w("\t\t\tname = Products;")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w("/* End PBXGroup section */")
    w("")

    w("/* Begin PBXNativeTarget section */")
    w(f"\t\t{target_id} /* DingPin */ = {{")
    w("\t\t\tisa = PBXNativeTarget;")
    w(f"\t\t\tbuildConfigurationList = {tgt_cfg_list_id} /* Build configuration list for PBXNativeTarget \"DingPin\" */;")
    w("\t\t\tbuildPhases = (")
    w(f"\t\t\t\t{sources_phase_id} /* Sources */,")
    w(f"\t\t\t\t{frameworks_phase_id} /* Frameworks */,")
    w(f"\t\t\t\t{resources_phase_id} /* Resources */,")
    w(f"\t\t\t\t{embed_phase_id} /* Embed Frameworks */,")
    w("\t\t\t);")
    w("\t\t\tbuildRules = (")
    w("\t\t\t);")
    w("\t\t\tdependencies = (")
    w("\t\t\t);")
    w("\t\t\tname = DingPin;")
    w("\t\t\tproductName = Tally;")
    w(f"\t\t\tproductReference = {app_product_id} /* Tally.app */;")
    w("\t\t\tproductType = \"com.apple.product-type.application\";")
    w("\t\t};")
    w("/* End PBXNativeTarget section */")
    w("")

    w("/* Begin PBXProject section */")
    w(f"\t\t{pbx_proj_id} /* Project object */ = {{")
    w("\t\t\tisa = PBXProject;")
    w("\t\t\tattributes = {")
    w("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
    w("\t\t\t\tLastSwiftUpdateCheck = 1600;")
    w("\t\t\t\tLastUpgradeCheck = 1600;")
    w("\t\t\t};")
    w(f"\t\t\tbuildConfigurationList = {proj_cfg_list_id} /* Build configuration list for PBXProject \"DingPin\" */;")
    w("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
    w("\t\t\tdevelopmentRegion = en;")
    w("\t\t\thasScannedForEncodings = 0;")
    w("\t\t\tknownRegions = (")
    for loc in LOCALES:
        w(f"\t\t\t\t\"{loc}\",")
    w("\t\t\t\tBase,")
    w("\t\t\t);")
    w(f"\t\t\tmainGroup = {main_group_id};")
    w(f"\t\t\tproductRefGroup = {products_group_id} /* Products */;")
    w("\t\t\tprojectDirPath = \"\";")
    w("\t\t\tprojectRoot = \"\";")
    w("\t\t\ttargets = (")
    w(f"\t\t\t\t{target_id} /* DingPin */,")
    w("\t\t\t);")
    w("\t\t};")
    w("/* End PBXProject section */")
    w("")

    w("/* Begin PBXResourcesBuildPhase section */")
    w(f"\t\t{resources_phase_id} /* Resources */ = {{")
    w("\t\t\tisa = PBXResourcesBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    w(f"\t\t\t\t{xcassets_build_id} /* Assets.xcassets in Resources */,")
    for table, (_, bf_id, _) in variant_groups.items():
        w(f"\t\t\t\t{bf_id} /* {table} in Resources */,")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXResourcesBuildPhase section */")
    w("")

    w("/* Begin PBXSourcesBuildPhase section */")
    w(f"\t\t{sources_phase_id} /* Sources */ = {{")
    w("\t\t\tisa = PBXSourcesBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    for rel, _ in swift_files:
        w(f"\t\t\t\t{uid(f'buildfile:swift:{rel}')} /* {rel} in Sources */,")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXSourcesBuildPhase section */")
    w("")

    w("/* Begin PBXVariantGroup section */")
    for table, (vg_id, _, children) in variant_groups.items():
        w(f"\t\t{vg_id} /* {table} */ = {{")
        w("\t\t\tisa = PBXVariantGroup;")
        w("\t\t\tchildren = (")
        for loc, f_id, _ in children:
            w(f"\t\t\t\t{f_id} /* {loc} */,")
        w("\t\t\t);")
        w(f"\t\t\tname = \"{table}\";")
        w("\t\t\tsourceTree = \"<group>\";")
        w("\t\t};")
    w("/* End PBXVariantGroup section */")
    w("")

    w("/* Begin XCBuildConfiguration section */")
    for cfg_id, name, is_debug in (
        (proj_cfg_debug_id, "Debug", True),
        (proj_cfg_release_id, "Release", False),
    ):
        w(f"\t\t{cfg_id} /* {name} */ = {{")
        w("\t\t\tisa = XCBuildConfiguration;")
        w("\t\t\tbuildSettings = {")
        w("\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;")
        w("\t\t\t\tCLANG_ENABLE_MODULES = YES;")
        w("\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;")
        w("\t\t\t\tENABLE_TESTABILITY = " + ("YES;" if is_debug else "NO;"))
        w("\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;")
        w("\t\t\t\tONLY_ACTIVE_ARCH = " + ("YES;" if is_debug else "NO;"))
        w("\t\t\t\tSDKROOT = iphoneos;")
        w("\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = " + ("\"-Onone\";" if is_debug else "\"-O\";"))
        w("\t\t\t\tSWIFT_VERSION = 5.9;")
        w("\t\t\t};")
        w(f"\t\t\tname = {name};")
        w("\t\t};")

    for cfg_id, name in ((tgt_cfg_debug_id, "Debug"), (tgt_cfg_release_id, "Release")):
        w(f"\t\t{cfg_id} /* {name} */ = {{")
        w("\t\t\tisa = XCBuildConfiguration;")
        w("\t\t\tbuildSettings = {")
        w("\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;")
        w("\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;")
        w("\t\t\t\tCURRENT_PROJECT_VERSION = 20000;")
        w("\t\t\t\tFRAMEWORK_SEARCH_PATHS = (\"$(inherited)\", \"$(SRCROOT)/Frameworks\");")
        w("\t\t\t\tGENERATE_INFOPLIST_FILE = NO;")
        w("\t\t\t\tINFOPLIST_FILE = Resources/Info.plist;")
        w("\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;")
        w("\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (\"$(inherited)\", \"@executable_path/Frameworks\");")
        w("\t\t\t\tMARKETING_VERSION = \"2.0.0\";")
        w("\t\t\t\tOTHER_LDFLAGS = (\"$(inherited)\", \"-lresolv\");")
        w("\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = app.tally.ios;")
        w("\t\t\t\tPRODUCT_NAME = Tally;")
        w("\t\t\t\tSUPPORTED_PLATFORMS = \"iphoneos iphonesimulator\";")
        w("\t\t\t\tSUPPORTS_MACCATALYST = NO;")
        w("\t\t\t\tSWIFT_INCLUDE_PATHS = \"$(SRCROOT)/Sources/CDingPinTransport\";")
        w("\t\t\t\tTARGETED_DEVICE_FAMILY = \"1,2\";")
        w("\t\t\t};")
        w(f"\t\t\tname = {name};")
        w("\t\t};")
    w("/* End XCBuildConfiguration section */")
    w("")

    w("/* Begin XCConfigurationList section */")
    w(f"\t\t{proj_cfg_list_id} /* Build configuration list for PBXProject \"DingPin\" */ = {{")
    w("\t\t\tisa = XCConfigurationList;")
    w("\t\t\tbuildConfigurations = (")
    w(f"\t\t\t\t{proj_cfg_debug_id} /* Debug */,")
    w(f"\t\t\t\t{proj_cfg_release_id} /* Release */,")
    w("\t\t\t);")
    w("\t\t\tdefaultConfigurationIsVisible = 0;")
    w("\t\t\tdefaultConfigurationName = Release;")
    w("\t\t};")
    w(f"\t\t{tgt_cfg_list_id} /* Build configuration list for PBXNativeTarget \"DingPin\" */ = {{")
    w("\t\t\tisa = XCConfigurationList;")
    w("\t\t\tbuildConfigurations = (")
    w(f"\t\t\t\t{tgt_cfg_debug_id} /* Debug */,")
    w(f"\t\t\t\t{tgt_cfg_release_id} /* Release */,")
    w("\t\t\t);")
    w("\t\t\tdefaultConfigurationIsVisible = 0;")
    w("\t\t\tdefaultConfigurationName = Release;")
    w("\t\t};")
    w("/* End XCConfigurationList section */")
    w("\t};")
    w(f"\trootObject = {pbx_proj_id} /* Project object */;")
    w("}")

    pbx_path = PROJECT_DIR / "project.pbxproj"
    pbx_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    schemes_dir = PROJECT_DIR / "xcshareddata" / "xcschemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)
    scheme_path = schemes_dir / "DingPin.xcscheme"
    scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "Tally.app"
               BlueprintName = "DingPin"
               ReferencedContainer = "container:DingPin.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "Tally.app"
            BlueprintName = "DingPin"
            ReferencedContainer = "container:DingPin.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    scheme_path.write_text(scheme_xml, encoding="utf-8")
    print(f"Generated {pbx_path} and {scheme_path} ({len(swift_files)} Swift files, {len(LOCALES)} locales)")
    return pbx_path


if __name__ == "__main__":
    generate()
