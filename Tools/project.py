"""Regenerate the standalone Xcode project after adding sources."""
from pathlib import Path
import plistlib as pl, hashlib, json, os
os.chdir(Path(__file__).resolve().parent.parent)

def dump(path, content):
    Path(path).write_bytes(pl.dumps(content))

base = "org.example.voicemill"
team = ""
targets = ["App","Keyboard","Speech"]
def name(t):
    return "VoiceMill" + ("" if t=="App" else t)
def product(t):
    return name(t) + (".app" if t=="App" else ".appex")

for t in targets:
    info = dict(CFBundleDisplayName="Voice Mill" + (" Speech" if t=="Speech" else ""),
        CFBundleShortVersionString="$(MARKETING_VERSION)",CFBundleVersion="$(CURRENT_PROJECT_VERSION)",
        CFBundleExecutable="$(EXECUTABLE_NAME)",CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",
        CFBundleInfoDictionaryVersion="6.0",CFBundleName="$(PRODUCT_NAME)",CFBundleDevelopmentRegion="en",
        CFBundlePackageType="APPL" if t=="App" else "XPC!")
    info["VoiceMillBaseID"] = "$(VOICEMILL_BASE_ID)"
    info["VoiceMillAppGroup"] = "group.$(VOICEMILL_BASE_ID)"
    info["VoiceMillModelBaseURL"] = "$(VOICEMILL_MODEL_BASE_URL)"
    entitlements = {"com.apple.security.application-groups": ["group.$(VOICEMILL_BASE_ID)"]}
    if t!="Speech":
        info.update(NSMicrophoneUsageDescription="Voice Mill records when you tap the microphone and transcribes on this iPhone.")
        info["VoiceMillAccessGroup"] = "$(AppIdentifierPrefix)$(VOICEMILL_BASE_ID).shared"
        info["VoiceMillReportRecipient"] = "$(VOICEMILL_REPORT_RECIPIENT)"
        info["VoiceMillTimeZone"] = "$(VOICEMILL_TIME_ZONE)"
        entitlements["keychain-access-groups"] = ["$(AppIdentifierPrefix)$(VOICEMILL_BASE_ID).shared"]
        if t == "Keyboard":
            entitlements["inter-app-audio"] = True
    dump(t+"/Shared.entitlements",entitlements)
    if t=="App":
        info.update(UILaunchScreen={},ITSAppUsesNonExemptEncryption=False,
            UIApplicationSceneManifest=dict(UIApplicationSupportsMultipleScenes=False),
            UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait","UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"])
    else:
        keyboard = t=="Keyboard"
        attributes = dict(IsASCIICapable=True,PrimaryLanguage="en-US",PrefersRightToLeft=False,RequestsOpenAccess=True) if keyboard else dict(AudioComponents=[dict(description="On-device dictation",manufacturer="VMil",name="Voice Mill: Speech",sandboxSafe=True,subtype="vmst",tags=["Effects"],type="aufx",version=65536)])
        info.update(NSExtension=dict(NSExtensionAttributes=attributes,
            NSExtensionPointIdentifier="com.apple."+("keyboard-service" if keyboard else "AudioUnit-UI"),
            NSExtensionPrincipalClass="$(PRODUCT_MODULE_NAME)."+("KeyboardViewController" if keyboard else "TranscriptionAUViewController")))
    dump(t+"/Info.plist",info)
dump("App/PrivacyInfo.xcprivacy",dict(NSPrivacyTracking=False,NSPrivacyCollectedDataTypes=[],NSPrivacyAccessedAPITypes=[]))
export = dict(method="release-testing", destination="export", signingStyle="automatic",
              manageAppVersionAndBuildNumber=False)
if team:
    export["teamID"] = team
dump("Tools/Export.plist", export)
objects={}
def uid(key):
    return hashlib.sha1(key.encode()).hexdigest()[:24].upper()
def add(key,isa,**values):
    objects[uid(key)] = dict(isa="PBX"+isa if not isa.startswith("XC") else isa,**values)
    return uid(key)
def config(t,settings):
    items=[]
    for c in ["Debug","Release"]:
        s=settings.copy()
        if t=="project":
            s.update(SWIFT_OPTIMIZATION_LEVEL="-Onone" if c=="Debug" else "-O",
                SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG" if c=="Debug" else "",
                DEBUG_INFORMATION_FORMAT="dwarf" if c=="Debug" else "dwarf-with-dsym")
        items.append(add(t+c,"XCBuildConfiguration",name=c,buildSettings=s))
    return add(t+"config","XCConfigurationList",buildConfigurations=items,defaultConfigurationIsVisible=0,defaultConfigurationName="Release")
refs={}
products=[]
for t in targets:
    products.append(add(t+"product","FileReference",path=product(t),explicitFileType="wrapper.application" if t=="App" else "wrapper.app-extension",sourceTree="BUILT_PRODUCTS_DIR",includeInIndex=0))
for t in targets:
    sources=[str(p) for d in [t,"Shared"]+(["Vendor/Parakeet","Vendor/Nemotron"] if t in ("App", "Speech") else ["Vendor/Swipe"]) for p in sorted(Path(d).glob("*.swift")) if not (t=="Speech" and d=="Shared" and p.name not in ("Contract.swift","ModelStore.swift")) and not (t=="Keyboard" and d=="Shared" and p.name=="FormatTrial.swift")]
    resources={"App":{"App/Assets.xcassets":"folder.assetcatalog","App/Notices.txt":"text","App/PrivacyInfo.xcprivacy":"text.xml","Shared/ModelCatalog.json":"text.json"},"Keyboard":{"Keyboard/MicrophoneCapture.html":"text.html","Keyboard/English":"folder","Shared/ModelCatalog.json":"text.json"},"Speech":{"Shared/ModelCatalog.json":"text.json"}}[t]
    if t=="Speech" and os.getenv("MILL_BUNDLE_MODELS")=="1":
        resources.update({".build/models/parakeet":"folder",".build/models/nemotron":"folder"})
    frameworks={}
    if t=="App":
        resources.update({".build/formatter/model.int8.onnx":"file",".build/formatter/bpe.vocab":"file"})
        frameworks={".build/formatter/"+s+".xcframework":"wrapper.xcframework" for s in ("sherpa-onnx","onnxruntime")}
    if t=="App":
        resources[".build/formatter/FormatNotices.txt"]="text"
        sources.extend(["Keyboard/EnglishContext.swift", "Speech/Channel.swift",
                        "Speech/Nemotron.swift", "Speech/QuietWindows.swift"])
    if t=="Keyboard" and os.getenv("MILL_AUDIO_FIXTURE")=="1":
        resources[".build/audio-test.wav"]="audio.wav"
        if os.getenv("MILL_APPLE_TRACE")=="1":
            resources[".build/apple-trace.txt"]="text"
    phases=[]
    for kind,files in [("Sources",dict.fromkeys(sources,"sourcecode.swift")),("Resources",resources),("Frameworks",frameworks)]:
        items=[]
        for path,ft in files.items():
            refs[path]=add(path,"FileReference",path=path,lastKnownFileType=ft,sourceTree="<group>")
            items.append(add(t+path,"BuildFile",fileRef=refs[path]))
        phases.append(add(t+kind,kind+"BuildPhase",files=items,buildActionMask=2147483647,runOnlyForDeploymentPostprocessing=0))
    deps=[]
    settings=dict(PRODUCT_NAME=name(t),PRODUCT_BUNDLE_IDENTIFIER="$(VOICEMILL_BASE_ID)"+("" if t=="App" else "."+t.lower()),INFOPLIST_FILE=t+"/Info.plist",LD_RUNPATH_SEARCH_PATHS="$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks")
    settings["PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]"]="$(VOICEMILL_PROFILE_"+t.upper()+")"
    settings["CODE_SIGN_ENTITLEMENTS"]=t+"/Shared.entitlements"
    if t=="App":
        settings["OTHER_LDFLAGS"]="$(inherited) -lc++ -lz -framework Accelerate -framework CoreML"
    elif t=="Keyboard":
        settings["OTHER_LDFLAGS"]="$(inherited) -framework Accelerate"
    if t=="App":
        settings.update(ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
                        OTHER_SWIFT_FLAGS="$(inherited) -D FORMAT_CONTEXT_ONLY")
        embeds=[]
        for e in targets[1:]:
            proxy=add(e+"proxy","ContainerItemProxy",containerPortal=uid("project"),proxyType=1,remoteGlobalIDString=uid(e),remoteInfo=name(e))
            deps.append(add(e+"dep","TargetDependency",target=uid(e),targetProxy=proxy))
            embeds.append(add(e+"embed","BuildFile",fileRef=uid(e+"product"),settings=dict(ATTRIBUTES=["RemoveHeadersOnCopy"])))
        phases.append(add("embed","CopyFilesBuildPhase",files=embeds,dstPath="",dstSubfolderSpec=13,name="Embed App Extensions",buildActionMask=2147483647,runOnlyForDeploymentPostprocessing=0))
    else:
        settings.update(APPLICATION_EXTENSION_API_ONLY="YES",SKIP_INSTALL="YES")
    add(t,"NativeTarget",buildConfigurationList=config(t,settings),name=name(t),productName=name(t),productReference=uid(t+"product"),productType="com.apple.product-type."+("application" if t=="App" else "app-extension"),buildPhases=phases,buildRules=[],dependencies=deps)
group=add("products","Group",children=products,name="Products",sourceTree="<group>")
tree=add("tree","Group",children=list(refs.values())+[group],sourceTree="<group>")
settings=dict(SDKROOT="iphoneos",IPHONEOS_DEPLOYMENT_TARGET="26.0",TARGETED_DEVICE_FAMILY="1",CLANG_ENABLE_MODULES="YES",SWIFT_VERSION="5.0",SWIFT_STRICT_CONCURRENCY="minimal",OTHER_SWIFT_FLAGS="$(inherited) -enable-bare-slash-regex -Xcc -DACCELERATE_NEW_LAPACK",CODE_SIGN_STYLE="Automatic",DEVELOPMENT_TEAM=team,MARKETING_VERSION="1.0",CURRENT_PROJECT_VERSION="50",ENABLE_USER_SCRIPT_SANDBOXING="YES",VOICEMILL_BASE_ID=base,VOICEMILL_MODEL_BASE_URL="",VOICEMILL_TIME_ZONE="GMT",VOICEMILL_REPORT_RECIPIENT="",VOICEMILL_PROFILE_APP="",VOICEMILL_PROFILE_KEYBOARD="",VOICEMILL_PROFILE_SPEECH="")
project=add("project","Project",buildConfigurationList=config("project",settings),compatibilityVersion="Xcode 14.0",developmentRegion="en",knownRegions=["en","Base"],mainGroup=tree,productRefGroup=group,projectDirPath="",projectRoot="",targets=list(map(uid,targets)))
p=Path("VoiceMill.xcodeproj")
p.mkdir(exist_ok=True)
dump(p/"project.pbxproj",dict(archiveVersion=1,classes={},objectVersion=56,objects=objects,rootObject=project))
pbx = p/"project.pbxproj"
pbx.write_text(pbx.read_text().replace("<integer>", "<string>").replace("</integer>", "</string>"))
