#!/usr/bin/env python3
"""Generate SmoothInput.xcodeproj/project.pbxproj for SmoothInputApp + SmoothKeyboardExtension.

    python3 tools/generate_xcodeproj.py            # 重產（保留本機 DEVELOPMENT_TEAM）
    python3 tools/generate_xcodeproj.py --no-team  # 重產不含 Team 的版本（commit 用）
    python3 tools/generate_xcodeproj.py --check    # 只比對現有 project 檔，不寫檔
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "SmoothInput.xcodeproj"
PROJ_DIR.mkdir(parents=True, exist_ok=True)

# 鍵盤共用畫面：同時編入宿主 App（內嵌工作台）與鍵盤擴充功能
SHARED_VIEW_FILES = [
    "SmoothKeyboardExtension/Views/CandidateBarView.swift",
    "SmoothKeyboardExtension/Views/SmoothKeyboardCanvasView.swift",
    "SmoothKeyboardExtension/Views/KeyboardTheme.swift",
    "SmoothKeyboardExtension/Views/ExpandedCandidatePanelView.swift",
    "SmoothKeyboardExtension/Views/SymbolCatalog.swift",
    "SmoothKeyboardExtension/Views/SymbolPanelView.swift",
    "SmoothKeyboardExtension/Views/KeyboardContainerView.swift",
    "SmoothKeyboardExtension/Views/KeyboardSessionDriver.swift",
    "SmoothKeyboardExtension/Views/KeyboardSettingsPanelView.swift",
]
# 共用資源：同時放入宿主 App 與鍵盤擴充功能的 bundle
SHARED_RESOURCES = [
    "SmoothKeyboardExtension/Resources/emoji.json",
]
# 前兩個檔案沿用既有物件 ID，維持 project 檔差異最小
LEGACY_IDS = {
    "SmoothKeyboardExtension/Views/CandidateBarView.swift": ("A20000040000000000000001", "A10000030000000000000001", "A10000080000000000000001"),
    "SmoothKeyboardExtension/Views/SmoothKeyboardCanvasView.swift": ("A20000050000000000000001", "A10000040000000000000001", "A10000090000000000000001"),
}


def _ids(index: int, path: str):
    """回傳 (fileRef, App buildFile, Ext buildFile) 物件 ID。"""
    if path in LEGACY_IDS:
        return LEGACY_IDS[path]
    n = f"{index:04X}"
    return (f"B2{n}000000000000000001", f"B1{n}000000000000000001", f"B1{n}000000000000000002")


def _file_type(path: str) -> str:
    return "sourcecode.swift" if path.endswith(".swift") else "text.json"


ENTRIES = [(path, *_ids(i, path)) for i, path in enumerate(SHARED_VIEW_FILES + SHARED_RESOURCES)]
SOURCE_ENTRIES = [e for e in ENTRIES if e[0].endswith(".swift")]
RESOURCE_ENTRIES = [e for e in ENTRIES if not e[0].endswith(".swift")]


def _name(path: str) -> str:
    return path.rsplit("/", 1)[-1]


BUILD_FILES = "\n".join(
    f"\t\t{app} /* {_name(path)} in {'Sources' if path.endswith('.swift') else 'Resources'} (App) */ = {{isa = PBXBuildFile; fileRef = {ref} /* {_name(path)} */; }};\n"
    f"\t\t{ext} /* {_name(path)} in {'Sources' if path.endswith('.swift') else 'Resources'} (Ext) */ = {{isa = PBXBuildFile; fileRef = {ref} /* {_name(path)} */; }};"
    for path, ref, app, ext in ENTRIES
)
FILE_REFS = "\n".join(
    f"\t\t{ref} /* {_name(path)} */ = {{isa = PBXFileReference; lastKnownFileType = {_file_type(path)}; path = {path}; sourceTree = \"<group>\"; }};"
    for path, ref, _, _ in ENTRIES
)
GROUP_CHILDREN = "\n".join(f"\t\t\t\t{ref} /* {_name(path)} */," for path, ref, _, _ in ENTRIES)
APP_SOURCES = "\n".join(f"\t\t\t\t{app} /* {_name(path)} in Sources (App) */," for path, _, app, _ in SOURCE_ENTRIES)
EXT_SOURCES = "\n".join(f"\t\t\t\t{ext} /* {_name(path)} in Sources (Ext) */," for path, _, _, ext in SOURCE_ENTRIES)
APP_RESOURCES = "\n".join(f"\t\t\t\t{app} /* {_name(path)} in Resources (App) */," for path, _, app, _ in RESOURCE_ENTRIES)
EXT_RESOURCES = "\n".join(f"\t\t\t\t{ext} /* {_name(path)} in Resources (Ext) */," for path, _, _, ext in RESOURCE_ENTRIES)

PBXPROJ = """// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {

/* Begin PBXBuildFile section */
		A10000010000000000000001 /* SmoothInputApp.swift in Sources */ = {isa = PBXBuildFile; fileRef = A20000010000000000000001 /* SmoothInputApp.swift */; };
		A10000020000000000000001 /* ContentView.swift in Sources */ = {isa = PBXBuildFile; fileRef = A20000020000000000000001 /* ContentView.swift */; };
		A100000200000000000000F1 /* SetupGuideView.swift in Sources */ = {isa = PBXBuildFile; fileRef = A200000200000000000000F1 /* SetupGuideView.swift */; };
		A10000050000000000000001 /* SmoothInputCore in Frameworks (App) */ = {isa = PBXBuildFile; productRef = A80000010000000000000001 /* SmoothInputCore */; };
		A10000060000000000000001 /* SmoothKeyboardExtension.appex in Embed Foundation Extensions */ = {isa = PBXBuildFile; fileRef = A30000020000000000000001 /* SmoothKeyboardExtension.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };

		A10000070000000000000001 /* KeyboardViewController.swift in Sources (Ext) */ = {isa = PBXBuildFile; fileRef = A20000030000000000000001 /* KeyboardViewController.swift */; };
__BUILD_FILES__
		A100000A0000000000000001 /* SmoothInputCore in Frameworks (Ext) */ = {isa = PBXBuildFile; productRef = A80000020000000000000001 /* SmoothInputCore */; };
		B1000A000000000000000001 /* Assets.xcassets in Resources (App) */ = {isa = PBXBuildFile; fileRef = B2000A000000000000000001 /* Assets.xcassets */; };
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		A40000010000000000000001 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = A00000010000000000000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = A50000020000000000000001;
			remoteInfo = SmoothKeyboardExtension;
		};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
		A60000010000000000000001 /* Embed Foundation Extensions */ = {
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 13;
			files = (
				A10000060000000000000001 /* SmoothKeyboardExtension.appex in Embed Foundation Extensions */,
			);
			name = "Embed Foundation Extensions";
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
		A20000010000000000000001 /* SmoothInputApp.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SmoothInputApp/SmoothInputApp.swift; sourceTree = "<group>"; };
		A20000020000000000000001 /* ContentView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SmoothInputApp/ContentView.swift; sourceTree = "<group>"; };
		A200000200000000000000F1 /* SetupGuideView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SmoothInputApp/SetupGuideView.swift; sourceTree = "<group>"; };
		A20000030000000000000001 /* KeyboardViewController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SmoothKeyboardExtension/KeyboardViewController.swift; sourceTree = "<group>"; };
__FILE_REFS__
		A20000060000000000000001 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = SmoothInputApp/Info.plist; sourceTree = "<group>"; };
		A20000070000000000000001 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = SmoothKeyboardExtension/Info.plist; sourceTree = "<group>"; };
		A30000010000000000000001 /* SmoothInput.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = SmoothInput.app; sourceTree = BUILT_PRODUCTS_DIR; };
		A30000020000000000000001 /* SmoothKeyboardExtension.appex */ = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = SmoothKeyboardExtension.appex; sourceTree = BUILT_PRODUCTS_DIR; };
		B2000A000000000000000001 /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = SmoothInputApp/Assets.xcassets; sourceTree = "<group>"; };
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		A60000020000000000000001 /* Frameworks (App) */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000050000000000000001 /* SmoothInputCore in Frameworks (App) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		A60000030000000000000001 /* Frameworks (Ext) */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A100000A0000000000000001 /* SmoothInputCore in Frameworks (Ext) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		A70000010000000000000001 = {
			isa = PBXGroup;
			children = (
				A20000010000000000000001 /* SmoothInputApp.swift */,
				A20000020000000000000001 /* ContentView.swift */,
				A200000200000000000000F1 /* SetupGuideView.swift */,
				A20000060000000000000001 /* Info.plist */,
				B2000A000000000000000001 /* Assets.xcassets */,
				A20000030000000000000001 /* KeyboardViewController.swift */,
__GROUP_CHILDREN__
				A20000070000000000000001 /* Info.plist */,
				A70000020000000000000001 /* Products */,
			);
			sourceTree = "<group>";
		};
		A70000020000000000000001 /* Products */ = {
			isa = PBXGroup;
			children = (
				A30000010000000000000001 /* SmoothInput.app */,
				A30000020000000000000001 /* SmoothKeyboardExtension.appex */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		A50000010000000000000001 /* SmoothInput */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = A90000020000000000000001 /* Build configuration list for PBXNativeTarget "SmoothInput" */;
			buildPhases = (
				A60000040000000000000001 /* Sources (App) */,
				A60000020000000000000001 /* Frameworks (App) */,
				A60000060000000000000001 /* Resources (App) */,
				A60000010000000000000001 /* Embed Foundation Extensions */,
				A600000A0000000000000001 /* Stamp Build Info (App) */,
				A600000C0000000000000001 /* Strip Core Resources (App) */,
			);
			buildRules = (
			);
			dependencies = (
				A40000020000000000000001 /* PBXTargetDependency */,
			);
			name = SmoothInput;
			packageProductDependencies = (
				A80000010000000000000001 /* SmoothInputCore */,
			);
			productName = SmoothInput;
			productReference = A30000010000000000000001 /* SmoothInput.app */;
			productType = "com.apple.product-type.application";
		};
		A50000020000000000000001 /* SmoothKeyboardExtension */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = A90000030000000000000001 /* Build configuration list for PBXNativeTarget "SmoothKeyboardExtension" */;
			buildPhases = (
				A60000050000000000000001 /* Sources (Ext) */,
				A60000030000000000000001 /* Frameworks (Ext) */,
				A60000070000000000000001 /* Resources (Ext) */,
				A600000B0000000000000001 /* Stamp Build Info (Ext) */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = SmoothKeyboardExtension;
			packageProductDependencies = (
				A80000020000000000000001 /* SmoothInputCore */,
			);
			productName = SmoothKeyboardExtension;
			productReference = A30000020000000000000001 /* SmoothKeyboardExtension.appex */;
			productType = "com.apple.product-type.app-extension";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		A00000010000000000000001 /* Project object */ = {
			isa = PBXProject;
			attributes = {
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 1600;
				LastUpgradeCheck = 1600;
			};
			buildConfigurationList = A90000010000000000000001 /* Build configuration list for PBXProject "SmoothInput" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = "zh-Hant";
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				Base,
				"zh-Hant",
			);
			mainGroup = A70000010000000000000001;
			packageReferences = (
				A80000030000000000000001 /* XCLocalSwiftPackageReference "Packages/SmoothInputCore" */,
			);
			productRefGroup = A70000020000000000000001 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				A50000010000000000000001 /* SmoothInput */,
				A50000020000000000000001 /* SmoothKeyboardExtension */,
			);
		};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		A60000060000000000000001 /* Resources (App) */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
__APP_RESOURCES__
				B1000A000000000000000001 /* Assets.xcassets in Resources (App) */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		A60000070000000000000001 /* Resources (Ext) */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
__EXT_RESOURCES__
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXShellScriptBuildPhase section */
		A600000A0000000000000001 /* Stamp Build Info (App) */ = {
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 1;
			buildActionMask = 2147483647;
			files = (
			);
			inputFileListPaths = (
			);
			inputPaths = (
				"$(TARGET_BUILD_DIR)/$(INFOPLIST_PATH)",
			);
			name = "Stamp Build Info";
			outputFileListPaths = (
			);
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/sh;
			shellScript = "/bin/sh ${SRCROOT}/tools/stamp_build_info.sh";
		};
		A600000B0000000000000001 /* Stamp Build Info (Ext) */ = {
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 1;
			buildActionMask = 2147483647;
			files = (
			);
			inputFileListPaths = (
			);
			inputPaths = (
				"$(TARGET_BUILD_DIR)/$(INFOPLIST_PATH)",
			);
			name = "Stamp Build Info";
			outputFileListPaths = (
			);
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/sh;
			shellScript = "/bin/sh ${SRCROOT}/tools/stamp_build_info.sh";
		};
		A600000C0000000000000001 /* Strip Core Resources (App) */ = {
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 1;
			buildActionMask = 2147483647;
			files = (
			);
			inputFileListPaths = (
			);
			inputPaths = (
			);
			name = "Strip Core Resources";
			outputFileListPaths = (
			);
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/sh;
			shellScript = "/bin/sh ${SRCROOT}/tools/strip_app_core_bundle.sh";
		};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		A60000040000000000000001 /* Sources (App) */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000010000000000000001 /* SmoothInputApp.swift in Sources */,
				A10000020000000000000001 /* ContentView.swift in Sources */,
				A100000200000000000000F1 /* SetupGuideView.swift in Sources */,
__APP_SOURCES__
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		A60000050000000000000001 /* Sources (Ext) */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000070000000000000001 /* KeyboardViewController.swift in Sources (Ext) */,
__EXT_SOURCES__
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		A40000020000000000000001 /* PBXTargetDependency */ = {
			isa = PBXTargetDependency;
			target = A50000020000000000000001 /* SmoothKeyboardExtension */;
			targetProxy = A40000010000000000000001 /* PBXContainerItemProxy */;
		};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		AA0000010000000000000001 /* Debug (Project) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				ONLY_ACTIVE_ARCH = YES;
				SDKROOT = iphoneos;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
				SWIFT_VERSION = 6.0;
			};
			name = Debug;
		};
		AA0000020000000000000001 /* Release (Project) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				ENABLE_NS_ASSERTIONS = NO;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_NO_COMMON_BLOCKS = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MTL_ENABLE_DEBUG_INFO = NO;
				SDKROOT = iphoneos;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_OPTIMIZATION_LEVEL = "-O";
				SWIFT_VERSION = 6.0;
			};
			name = Release;
		};
		AA0000030000000000000001 /* Debug (App) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				ENABLE_USER_SCRIPT_SANDBOXING = NO;
				INFOPLIST_FILE = SmoothInputApp/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.dzdz;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		AA0000040000000000000001 /* Release (App) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				ENABLE_USER_SCRIPT_SANDBOXING = NO;
				INFOPLIST_FILE = SmoothInputApp/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.dzdz;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
		AA0000050000000000000001 /* Debug (Ext) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				ENABLE_USER_SCRIPT_SANDBOXING = NO;
				INFOPLIST_FILE = SmoothKeyboardExtension/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.dzdz.Keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Debug;
		};
		AA0000060000000000000001 /* Release (Ext) */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				ENABLE_USER_SCRIPT_SANDBOXING = NO;
				INFOPLIST_FILE = SmoothKeyboardExtension/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.dzdz.Keyboard;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		A90000010000000000000001 /* Build configuration list for PBXProject "SmoothInput" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				AA0000010000000000000001 /* Debug (Project) */,
				AA0000020000000000000001 /* Release (Project) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		A90000020000000000000001 /* Build configuration list for PBXNativeTarget "SmoothInput" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				AA0000030000000000000001 /* Debug (App) */,
				AA0000040000000000000001 /* Release (App) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		A90000030000000000000001 /* Build configuration list for PBXNativeTarget "SmoothKeyboardExtension" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				AA0000050000000000000001 /* Debug (Ext) */,
				AA0000060000000000000001 /* Release (Ext) */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
		A80000030000000000000001 /* XCLocalSwiftPackageReference "Packages/SmoothInputCore" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/SmoothInputCore;
		};
/* End XCLocalSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
		A80000010000000000000001 /* SmoothInputCore */ = {
			isa = XCSwiftPackageProductDependency;
			package = A80000030000000000000001 /* XCLocalSwiftPackageReference "Packages/SmoothInputCore" */;
			productName = SmoothInputCore;
		};
		A80000020000000000000001 /* SmoothInputCore */ = {
			isa = XCSwiftPackageProductDependency;
			package = A80000030000000000000001 /* XCLocalSwiftPackageReference "Packages/SmoothInputCore" */;
			productName = SmoothInputCore;
		};
/* End XCSwiftPackageProductDependency section */
	};
	rootObject = A00000010000000000000001 /* Project object */;
}
"""

for placeholder, value in {
    "__BUILD_FILES__": BUILD_FILES,
    "__FILE_REFS__": FILE_REFS,
    "__GROUP_CHILDREN__": GROUP_CHILDREN,
    "__APP_SOURCES__": APP_SOURCES,
    "__EXT_SOURCES__": EXT_SOURCES,
    "__APP_RESOURCES__": APP_RESOURCES,
    "__EXT_RESOURCES__": EXT_RESOURCES,
}.items():
    PBXPROJ = PBXPROJ.replace(placeholder, value)

# 簽署 Team 只存在本機：沿用現有 project 檔中的 DEVELOPMENT_TEAM，重產時不必再到 Xcode 重設。
# 要產生不含 Team 的版本（commit 用）時加 --no-team。
PBXPROJ_PATH = PROJ_DIR / "project.pbxproj"
team = None
if "--no-team" not in sys.argv and PBXPROJ_PATH.exists():
    found = re.search(r"DEVELOPMENT_TEAM = (\w+);", PBXPROJ_PATH.read_text(encoding="utf-8"))
    team = found.group(1) if found else None
if team:
    PBXPROJ = PBXPROJ.replace(
        "\t\t\t\tCODE_SIGN_STYLE = Automatic;\n",
        f"\t\t\t\tCODE_SIGN_STYLE = Automatic;\n\t\t\t\tDEVELOPMENT_TEAM = {team};\n",
    )

if "--check" in sys.argv:
    # 只比對、不寫檔：產生結果與現有 project 檔（忽略 DEVELOPMENT_TEAM）不同時列出差異並回傳 1
    import difflib

    def _strip_team(text: str) -> list[str]:
        return [line for line in text.splitlines() if "DEVELOPMENT_TEAM" not in line]

    current = PBXPROJ_PATH.read_text(encoding="utf-8") if PBXPROJ_PATH.exists() else ""
    diff = list(difflib.unified_diff(_strip_team(current), _strip_team(PBXPROJ), "project.pbxproj", "generated", lineterm=""))
    print("\n".join(diff) if diff else "project.pbxproj 與產生結果一致（忽略 DEVELOPMENT_TEAM）")
    sys.exit(1 if diff else 0)

PBXPROJ_PATH.write_text(PBXPROJ, encoding="utf-8")
print("Generated", PBXPROJ_PATH, "（保留本機 Team）" if team else "（不含 Team）")
