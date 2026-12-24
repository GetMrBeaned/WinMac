#!/bin/bash
# Native private launcher. Keep generated Swift and binaries outside the source tree.
set -euo pipefail
cd "$(dirname "$0")/../.."
app="${1:-$HOME/Applications/WinMac Lab.app}"
mkdir -p target/launcher
cat > target/launcher/Lab.swift <<'SWIFT'
import SwiftUI
import GameController
import AppKit

let home = FileManager.default.homeDirectoryForCurrentUser
let root = URL(fileURLWithPath: Bundle.main.object(forInfoDictionaryKey:"Checkout") as? String ?? home.appendingPathComponent("WinMac").path)
let logs = root.appendingPathComponent("bench-logs/launcher")
let fm = FileManager.default
let mint = lagoon
let panel = Color(red:0.142,green:0.113,blue:0.206)

enum RayMode:String,Codable,CaseIterable {
    case compute, hybrid, hardware="1"
    var label:String {
        switch self {
        case .compute:return "Compute"
        case .hybrid:return "Hybrid"
        case .hardware:return "Metal RT"
        }
    }
    var hint:String {
        switch self {
        case .compute:return "Uses regular GPU calculations for rays. Try it if reflections or lighting look wrong with Metal RT. It was slower in the local balcony test."
        case .hybrid:return "Combines both methods. Try it if distant lighting looks wrong with Metal RT. Keeping two copies of scene data takes extra memory."
        case .hardware:return "Uses dedicated ray-tracing hardware. It was fastest in the local balcony test. Check reflections and indoor lighting in your own scenes before choosing it for regular play."
        }
    }
}
struct GameField:Identifiable {
    let id:String, label:String, options:[String], hint:String
    var flag:String { "WINMAC_XML_"+id }
    init(_ key:String,_ title:String,_ values:[String],_ help:String) {
        id=key; label=title; options=values; hint=help
    }
    static let levels=["Low","Medium","High"]
    var tier:Bool {options == Self.levels}
    var section:String {
        ["globalIlluminationQuality","volumetricsQuality"].contains(id) ? "graphics" : "advancedGraphics"
    }
    static let fields:[GameField]=[
        .init("globalIlluminationQuality","Global illumination",levels,"Light bounces off walls and floors into shaded areas. Look inside rooms or under awnings to judge the difference."),
        .init("volumetricsQuality","Volumetrics",levels,"Changes how much detail you see in mist and haze. The console uses a custom setting."),
        .init("volumetricsLightingQuality","Volumetric lighting",levels,"Changes how light beams look in fog. Try a higher setting if shafts of sunlight look patchy."),
        .init("grassLod","Grass detail",["0.800000","1.000000"],"Series S uses 0.8. Setting 1.0 increases the requested grass draw distance. It cost 1–2% in two scenes with little grass."),
        .init("manualMipBias","Texture sharpness (mip bias)",["-1.500000","0.000000"],"Series S uses −1.5. Zero may reduce distant shimmer at the cost of sharpness."),
        .init("decorationResolutionShift","Small object textures",["1","0"],"Choose 1 for Series S detail or 0 for sharper decorations. The latter may use more memory."),
        .init("vehicleHDCount","HD vehicle count",["0","2"],"Series S uses 0. Try 2 for more high-detail vehicle textures."),
        .init("shadowAlphaTintedShadows","Tinted alpha shadows",["false","true"],"Series X enables tinting for shadows cast through partially transparent surfaces."),
        .init("treeTessellationEnabled","Tree tessellation",["false","true"],"Adds shape to tree surfaces where supported. This setting only affects trees."),
        .init("shadowLongShadows","Long shadows",["false","true"],"Look for longer shadows at sunrise and sunset. Both console presets leave this off."),
        .init("shadowParticleShadows","Particle shadows",["false","true"],"Lets small effects such as particles cast shadows. Both console presets enable this."),
        .init("rtLODLightShadows","RT distant light shadows",["false","true"],"Off in both Xbox files. Enabling this may have no effect on Series S. It does not switch the ray tracing backend.")
    ]
    static var visibleFields:[GameField] { fields }
    static let consoleKeys=["grassLod","manualMipBias","decorationResolutionShift","vehicleHDCount","shadowAlphaTintedShadows"]
    static func display(_ v:String?) -> String {
        guard let v else { return "Inherit" }
        if v=="true" { return "On" }
        if v=="false" { return "Off" }
        return Double(v).map { String(format:"%g",$0) } ?? v
    }
}
enum GameXML {
    // Lab strips inherited WINMAC_* overrides when starting Wine.
    static let shared = SavesFolder.used(by: [:], root: root)
    static let data = shared ? SavesFolder.current() :
        root.appendingPathComponent("target/wineprefix-play/drive_c/users/crossover/AppData/Local/winmac/data")
    static let folder = data.appendingPathComponent("7952987A/storage/settings")
    static let source=folder.appendingPathComponent("settings.xml")
    struct Failure:LocalizedError {
        var errorDescription:String? { "Cannot apply game XML settings. Reset the overrides in World or check settings.xml." }
    }
    static func read(_ text:String) throws -> [String:String] {
        let doc=try XMLDocument(xmlString:text,options: [.nodeLoadExternalEntitiesNever])
        guard let root=doc.rootElement(), root.name=="rage__fwSystemSettingsCollection",
              root.elements(forName:"advancedGraphics").count==1,
              let section=root.elements(forName:"advancedGraphics").first,
              section.elements(forName:"versionMajor").first?.attribute(forName:"value")?.stringValue=="6" else { throw Failure() }
        var values=[String:String]()
        for field in GameField.fields {
            if field.tier {
                let groups=root.elements(forName:field.section)
                guard groups.count==1,let group=groups.first,
                      group.elements(forName:"versionMajor").first?.attribute(forName:"value")?.stringValue=="6" else {continue}
                let tags=group.elements(forName:field.id)
                if tags.isEmpty { values[field.id]="" }
                else if tags.count==1,let level=tags.first?.stringValue,field.options.contains(level) {values[field.id]=level}
                continue
            }
            let matches=section.elements(forName:field.id)
            if matches.count==1,let v=matches[0].attribute(forName:"value")?.stringValue { values[field.id]=v }
        }
        return values
    }
    static func edit(_ text:String,_ changes:[String:String]) throws -> String {
        let old=try read(text)
        var result=text
        for key in changes.keys.sorted() {
            guard let value=changes[key] else {throw Failure()}
            guard let field=GameField.fields.first(where:{$0.id==key}), field.options.contains(value),
                  let current=old[key] else {throw Failure()}
            if field.tier {
                let end="  </"+field.section+">"
                let xml="<"+key+">"+value+"</"+key+">"
                if current.isEmpty {
                    guard result.components(separatedBy:end).count==2 else {throw Failure()}
                    result=result.replacingOccurrences(of:end,with:"    "+xml+(text.contains("\r\n") ? "\r\n" : "\n")+end)
                } else {
                    let existing="<"+key+">"+current+"</"+key+">"
                    guard result.components(separatedBy:existing).count==2 else {throw Failure()}
                    result=result.replacingOccurrences(of:existing,with:xml)
                }
                continue
            }
            let tag="<"+key+" value=\""+current+"\""
            guard result.components(separatedBy:tag).count==2 else {throw Failure()}
            result=result.replacingOccurrences(of:tag,with:"<"+key+" value=\""+value+"\"")
        }
        guard try read(result)==old.merging(changes,uniquingKeysWith:{ _,new in new }) else {throw Failure()}
        return result
    }
    static func stage(_ changes:[String:String],in dir:URL=folder,hdr:Bool=false,highTextures:Bool=false) throws -> URL? {
        if changes.isEmpty && !hdr && !highTextures {return nil}
        let file=dir.appendingPathComponent("settings.xml")
        guard let text=try? String(contentsOf:file,encoding:.utf8),
              var result=try? edit(text,changes) else { throw Failure() }
        if hdr {
            let off = #"<hdr value="false""#
            let on = #"<hdr value="true""#
            result=result.replacingOccurrences(of:off,with:on)
            guard result.components(separatedBy:on).count==2 else {throw Failure()}
        }
        let url=dir.appendingPathComponent("lab-"+UUID().uuidString.replacingOccurrences(of:"-",with:"")+".xml")
        try Data(result.utf8).write(to:url,options:.withoutOverwriting)
        return url
    }
}
struct GameOptions:View {
    @Binding var p:Profile
    let tiers:Bool
    private static let defaults=(try? GameXML.read(String(contentsOf:GameXML.source,encoding:.utf8))) ?? [:]
    var body:some View {
        DisclosureGroup(tiers ? "Bounced light and fog · Experimental" : "Grass, vehicles and shadow effects") {
            VStack(alignment:.leading,spacing:12) {
                Text(tiers ? "Leave these unchanged to use the game’s lighting. Series S normally uses Medium for bounced light and Low for light beams in fog." : "Inherit uses the saved value shown in each menu. Changes use a temporary copy at launch. Some requests may have no visible effect.").foregroundStyle(.secondary)
                if !tiers && GameField.consoleKeys.allSatisfy({Self.defaults[$0] != nil}) {
                    HStack {
                        Button("Use Series S values") { p.setConsoleFields(seriesX:false) }
                        Button("Use Series X values") { p.setConsoleFields(seriesX:true) }
                    }
                    Text("These shortcuts set only grass detail, mip bias, decoration resolution, HD vehicle count and tinted shadows. WinMac stays on Series S.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                ForEach(GameField.visibleFields.filter{$0.tier==tiers}) { f in
                    if let old=Self.defaults[f.id] {
                        Divider()
                        Picker(f.label,selection:Binding(get:{p.gameXML?[f.id] ?? ""},set:{ v in
                            var values=p.gameXML ?? [:]
                            values[f.id]=v.isEmpty ? nil : v
                            p.gameXML=values.isEmpty ? nil : values
                        })) {
                            Text(old.isEmpty ? "Console default" : "Inherit · "+GameField.display(old)).tag("")
                            ForEach(f.options,id:\.self) { v in Text(GameField.display(v)).tag(v) }
                        }
                        Text(f.hint).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
                if Self.defaults.isEmpty {Text("No compatible settings.xml found in the active saves folder.").foregroundStyle(.orange)}
                Button(tiers ? "Reset lighting quality" : "Reset grass, vehicles and shadow effects") {
                    var values=p.gameXML ?? [:]
                    for f in GameField.fields where f.tier==tiers {values[f.id]=nil}
                    p.gameXML=values.isEmpty ? nil : values
                }.disabled(!GameField.fields.contains { $0.tier==tiers && p.activeXML[$0.id] != nil })
            }.font(.callout).padding(.top,12)
        }
    }
}

struct Trial:Identifiable {
    let id:String, title:String, hint:String, value:String
    let needs:[String]
    var flag:String { "WINMAC_"+id }
    var pad:Bool { id.hasPrefix("DUALSENSE_") }
    init(_ id:String,_ title:String,_ hint:String,_ value:String="1",needs:[String]=[]) {
        self.id=id; self.title=title; self.hint=hint; self.value=value; self.needs=needs
    }
    static let all:[Trial]=[
        Trial("METAL_BLIT_SCRATCH","Faster texture copies","Skips clearing temporary memory before GPU copies. Disable if textures show stray blocks."),
        Trial("TRIM_DEFER","Defer cache cleanup","Lets a busy texture cache finish its work before checking its size. Memory use can rise briefly."),
        Trial("METALFX_TEMPORAL_CLAMP","Reduce dark-scene colour fringes","Try this for green or magenta specks near lights at night. Adds extra work for the GPU. We haven’t confirmed a benefit with FSR 4 Lite."),
        Trial("GLASS_LIMIT","Reduce glass glare","Softens bright highlights on one type of static glass. Vehicle windows are unaffected.","0.25"),
        Trial("SPATIAL_QUEUE","Adaptive spatial audio","Buffers spatial audio to reduce crackling. Adds latency."),
        Trial("DUALSENSE_NOTCH","R2 vehicle resistance","Adds a trigger stop while driving."),
        Trial("DUALSENSE_BRAKE","L2 brake resistance","Adds a stop under heavy braking. Requires R2 resistance.",needs:["DUALSENSE_NOTCH"]),
        Trial("DUALSENSE_EFFECTS","Game lights and triggers","Applies lighting and trigger effects from the game. Requires R2 resistance.",needs:["DUALSENSE_NOTCH"]),
        Trial("DUALSENSE_EARLY_BRAKE","Prepare L2 early","Prepares L2 when you release the throttle. Requires both resistance settings and game effects.",needs:["DUALSENSE_NOTCH","DUALSENSE_BRAKE","DUALSENSE_EFFECTS"]),
        Trial("DUALSENSE_MAP","Touchpad map gestures","Use the touchpad to move around the map."),
        Trial("DUALSENSE_AUDIO","USB haptics","Sends vibration to both grips on one wired DualSense. Requires a four-channel USB connection.")
    ]
    func available(_ p:Profile)->Bool {
        (id != "METALFX_TEMPORAL_CLAMP" || p.temporalScaler) && (!pad || p.nativePad==true) && needs.allSatisfy { p.trials?.contains($0)==true }
    }
}
enum TrialSection:String {
    case pad = "DualSense experiments", colour = "Night lighting and glare · Experimental", memory = "Texture memory experiments", audio = "Audio experiments"
    var items:[Trial] {
        Trial.all.filter { trial in
            switch trial.id {
            case "GLASS_LIMIT","METALFX_TEMPORAL_CLAMP": return self == .colour
            case "SPATIAL_QUEUE": return self == .audio
            default: return self == (trial.pad ? .pad : .memory)
            }
        }
    }
}
struct TrialGroup:View {
    @Binding var p:Profile
    let section:TrialSection
    var body:some View {
        DisclosureGroup(section.rawValue) {
            VStack(alignment:.leading,spacing:9) {
                if section == .pad && p.nativePad != true { Text("Enable Native DualSense to use these options.").foregroundStyle(.secondary) }
                ForEach(section.items) { trial in
                    Toggle(trial.title,isOn:Binding(get:{trial.available(p) && p.trials?.contains(trial.id)==true},set:{ enabled in
                        var ids=p.trials ?? []
                        if enabled { ids.insert(trial.id) } else { ids.remove(trial.id) }
                        p.trials=ids
                    })).toggleStyle(.switch).controlSize(.small).disabled(!trial.available(p))
                    Text(trial.id=="METALFX_TEMPORAL_CLAMP" && !p.temporalScaler ? "Choose MetalFX temporal or FSR 4 Lite in Display to use this fix." : trial.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Button("Reset this group") { p.trials?.subtract(section.items.map{$0.id}) }
            }.padding(.top,10)
        }
    }
}
struct SceneSetting: Identifiable {
    let id, label, hint:String
    let choices:[String]
    init(_ id:String,_ label:String,_ hint:String,_ choices:[String]=["1"]) {
        self.id=id; self.label=label; self.hint=hint; self.choices=choices
    }
    static let all:[SceneSetting]=[
        .init("bvh_quality","Ray-tracing geometry (BVH)","This controls how much of the scene rays can hit for lighting and reflections. High included more geometry and used about 42–66 MiB more for ray tracing. With grass at 1.0, it cost 2.6% in two scenes. Dense grass is untested. Return to Low if a scene fails to load.",["1","2"]),
        .init("shadow_grass_shadows","Grass shadows","Requests shadows on grass. Cost varies with ground cover."),
        .init("tree_quality","Tree detail","Controls how detailed trees look before you get close to them."),
        .init("imposter_quality","Distant object detail","Raises the quality of simplified objects in the distance."),
        .init("local_shadow_quality","Local shadows","Controls the detail of shadows from lamps and nearby lights. One test stalled during startup. The retry reached gameplay."),
        .init("shadow_alpha_shadow_quality","Alpha shadows","Controls how clearly the gaps in leaves and fences show up in their shadows."),
        .init("tessellation","Tessellation","Adds smaller shapes to supported surfaces so curved or uneven edges can look smoother.",["2"])
    ]
    static func label(_ v:String) -> String { v=="2" ? "High" : "Medium" }
    static func decode(_ text:String) -> [String:String]? {
        var result:[String:String]=[:]
        for pair in text.split(separator:",",omittingEmptySubsequences:false) {
            let parts=pair.split(separator:"=",omittingEmptySubsequences:false).map(String.init)
            guard parts.count==2, result[parts[0]]==nil,
                  all.contains(where:{$0.id==parts[0] && $0.choices.contains(parts[1])}) else {return nil}
            result[parts[0]]=parts[1]
        }
        return result
    }
}
struct SceneOptions:View {
    @Binding var p:Profile
    var body:some View {
        DisclosureGroup("Trees, shadows and ray tracing · Experimental") {
            VStack(alignment:.leading,spacing:10) {
                Text("Series S uses Low for these settings. Each change applies on the next launch. Test one at a time, as combined costs can exceed 3%.").foregroundStyle(.secondary)
                ForEach(SceneSetting.all) { field in
                    Divider()
                    Picker(field.label,selection:Binding(get:{p.sceneLevels?[field.id] ?? ""},set:{ level in
                        var values=p.sceneLevels ?? [:]
                        values[field.id]=level.isEmpty ? nil : level
                        p.sceneLevels=values.isEmpty ? nil : values
                    })) {
                        Text("Low · Series S").tag("")
                        ForEach(field.choices,id:\.self) { level in Text(SceneSetting.label(level)).tag(level) }
                    }
                    Text(field.hint).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Button("Reset ray tracing and scenery") { p.sceneLevels=nil }.disabled(p.sceneLevels==nil)
            }.font(.callout).padding(.top,10)
        }
    }
}
struct Profile: Codable, Identifiable {
    static let enhancedScenery = ["tree_quality": "1", "imposter_quality": "1", "shadow_grass_shadows": "1", "shadow_alpha_shadow_quality": "1", "bvh_quality": "2"]
    var sceneryCopy:Profile {
        var copy=self
        copy.sceneLevels=(sceneLevels ?? [:]).merging(Self.enhancedScenery) { _,new in new }
        return copy
    }
    var sceneLevels:[String:String]?
    var trials:Set<String>?
    var gameXML:[String:String]?
    mutating func setConsoleFields(seriesX:Bool) {
        var values=gameXML ?? [:]
        for field in GameField.fields where GameField.consoleKeys.contains(field.id) {
            values[field.id]=field.options[seriesX ? 1 : 0]
        }
        gameXML=values
    }
    var id = UUID()
    var name: String
    var resolution = "Native"
    var dynamicCPU, splitLights, nativeFP16, weatherFix, rainFix, autoExposure, hitchLog:Bool?
    var metal4, inlineFX, fsrMetal4FG, translateRT, virtualUI, streamStore:Bool?
    var budgetMode, exactBase:String?
    var fsrQueueOverride, fsrInlineCommands:Bool?
    var useMetal4:Bool { useFSR ? fsrInlineCommands == true : metal4 == true }
    var sameQueue:Bool { !useFSR && !hdrActive && useMetal4 && inlineFX == true && scaler != "bilinear" }
    var activeXML:[String:String] {
        (gameXML ?? [:]).filter { !["motionBlur","motionBlurScale"].contains($0.key) }
    }
    var output:String { resolution == "Native" ? "1920x1080" : resolution }
    static let qhdDefault = "1120x630"
    static let qhdSizes = ["1216x684","1152x648",qhdDefault,"1088x612","1056x594","1024x576"]
    var exactChoices:[String] {
        if qhd { return Self.qhdSizes }
        let width=Int(output.split(separator:"x").first ?? "") ?? 1920
        let unit=wideOutput ? 16 : 32
        return stride(from:((width/2+unit-1)/unit)*unit,through:width,by:unit).map { w in
            let h=wideOutput ? w/8*5 : w/16*9
            return "\(w)x\(h)"
        }
    }
    var exact:String? {
        if let size=exactBase, exactChoices.contains(size) { return size }
        return qhd ? Self.qhdDefault : nil
    }
    var canAdapt:Bool { resolution=="Native" && temporalScaler && scaleMode=="balanced" && exact==nil }
    var budget:String {
        if budgetMode=="adaptive" && canAdapt { return "adaptive" }
        return ["observe","adaptive"].contains(budgetMode ?? "") ? "observe" : "off"
    }
    var wideOutput:Bool { resolution == "1728x1080" }
    var metalTemporal:Bool { temporalScaler && !useFSR }
    var rays:RayMode?
    var rayMode:RayMode { rays ?? .compute }
    var parallelGeometry:Bool { rayMode != .compute && (overlapRT ?? (rayMode == .hardware)) }
    var renderMode:String?
    var scaler = "temporal"
    var temporalScaler:Bool { scaler == "temporal" || scaler == "fsr4" }
    var qhd:Bool { resolution == "2560x1440" }
    var supportsFSR:Bool { resolution == "Native" || qhd }
    var useFSR:Bool { scaler == "fsr4" && supportsFSR }
    var scalerLabel:String { useFSR ? "FSR 4 Lite" : (temporalScaler ? "MetalFX temporal" : scaler.capitalized) }
    var generation = false, fps = true, intro = true
    var crowd = 1.0, traffic = 1.0, detail = 1.0
    var fill = false, strength = 1.5, floor = 0.35
    var bounds = true, cache = true, prewarm = true, timings = false
    var sampled: Bool?
    var nativeHDR, highTextures, armWine:Bool?
    var hdrActive:Bool { nativeHDR == true && supportsFSR && windowFilter != "metalfx" }
    var xdr, cutGuard, adaptiveSharp, evenFrames, sceneryFix, projectFrames:Bool?
    var panelLights, pulseFill, fineWires, temporalDetail: Bool?
    var sharpen, tiledAF, fineTextures: Bool?
    var highMemory, overlapRT, optimiseRadiance: Bool?
    static let radianceProgram = "b58eb3ca6ee46427"
    var parallelMips, reuseDescriptors: Bool?
    var psPrompts, fastPad, nativePad: Bool?
    var fastWireCheck: Bool?
    var wireGaps: Bool?
    var steadyFill: Bool?
    var guardFill: Bool?
    var localFill: Bool?
    var fit: Bool?
    var fixedWindow: Bool?
    var clean: Bool?
    var presentation: String?
    // Missing values inherit the current preset. An explicit choice always wins.
    var windowFilter: String { presentation ?? "linear" }

    mutating func resetPictureOptions() {
        fit = nil
        fixedWindow = nil
        presentation = nil
        fill = false
        steadyFill = nil
        guardFill = nil
        localFill = nil
        panelLights = nil
        pulseFill = nil
        fastWireCheck = nil
        fineWires = nil
        nativeHDR=nil; highTextures=nil; xdr=nil; cutGuard=nil; evenFrames=nil; sceneryFix=nil; projectFrames=nil; adaptiveSharp=nil
        temporalDetail = nil
        sharpen = nil
        tiledAF = nil; fineTextures = nil
        wireGaps = nil
        clean = nil
    }

    static let modes=["quality","balanced"] + ((50...66).filter { $0 != 58 }).map { "\($0)%" }
    var scaleMode:String { renderMode.flatMap { Self.modes.contains($0) ? $0 : nil } ?? "quality" }
    func base(for output:String) -> String {
        let dims:(Int,Int,Int,Int)
        switch output {
        case "1728x1080": dims=(1728,1080,1152,720)
        case "1280x720": dims=(1280,720,853,480)
        case "1664x936": dims=(1664,936,1109,624)
        default: dims=(1920,1080,1280,720)
        }
        let (w,h,qw,qh)=dims
        let percent=scaleMode=="balanced" ? 58 : Int(scaleMode.dropLast()) ?? 0
        func side(_ v:Int)->Int { ((v*percent+800)/1600)*16 }
        if percent>0 && side(w)<=qw && side(h)<=qh { return "\(side(w)) × \(side(h))" }
        return "\(qw) × \(qh)"
    }
    var baseSize:String {
        if budget=="adaptive" { return "Adaptive · 58–50%" }
        return exact?.replacingOccurrences(of:"x",with:" × ") ?? base(for:resolution)
    }
    var flags: [String:String] {
        var f = ["RAYS":rayMode.rawValue, "WINMAC_CONSOLE":"series-s", "WINMAC_GPU":"metal",
                 "BRIDGE_DIR":"launcher-metal", "WINEMSYNC":"1", "WINMAC_METAL_SHADOW_REFRESH":"shown",
                 "WINMAC_FIDELITYFX_METALFX":temporalScaler ? "temporal" : scaler]
        if useFSR {
            f["WINMAC_FSR4"]="1"
            f["WINMAC_FSR4_MODE"]="lite"
            if qhd { f["WINMAC_UPSCALER"]="metalfx" }
            f.removeValue(forKey:"BRIDGE_DIR") // repro-native selects the current FSR bridge and checks its age.
        }
        if armWine == true {
            f["WINMAC_WINE_ARM64"]="1"
            f.removeValue(forKey:"BRIDGE_DIR")
        }
        func bit(_ v:Bool) -> String { v ? "1" : "0" }
        func amount(_ v:Double) -> String { String((v * 100).rounded()/100) }
        f["WINMAC_UPSCALER_MODE"] = scaleMode
        f["WINMAC_LOG"] = "warn,winmac_gpu::metal=info"
        f["WINMAC_METALFX_FG"] = bit(generation && temporalScaler)
        if highTextures == true { f["WINMAC_HIGH_TEXTURES"]="1" }
        if hdrActive { f["WINMAC_HDR"]="1" }
        else if xdr == true { f["WINMAC_XDR"]="1" }
        if sceneryFix == true { f["WINMAC_WAIT_FOR_CULL"]="1" }
        if f["WINMAC_METALFX_FG"] == "1" {
            if hdrActive || projectFrames == false { f["WINMAC_METALFX_FG_PROJECT"]="0" }
            if evenFrames == true && !sameQueue {
                f["WINMAC_FG_EVEN"]="1"
                f["WINMAC_METALFX_FG_SPACING"]="0"
            }
        }
        if cutGuard == true && !sameQueue && f["WINMAC_METALFX_FG"] == "1" { f["WINMAC_FG_CUT_GUARD"]="1" }
        f["WINMAC_METAL_FPS_OVERLAY"] = bit(fps)
        f["WINMAC_CROWD_DENSITY"] = amount(crowd)
        f["WINMAC_TRAFFIC_DENSITY"] = amount(traffic)
        f["WINMAC_DRAW_SCALE"] = amount(detail)
        f["WINMAC_METAL_BOUNDS"] = bit(bounds)
        f["WINMAC_METAL_BUFFER_CACHE"] = bit(cache)
        if parallelMips == true { f["WINMAC_MIP_BANDS"] = "1" }
        f["WINMAC_ASYNC_PREWARM"] = bit(prewarm)
        if rayMode != .compute {
            f["WINMAC_METAL_RT_OVERLAP"] = parallelGeometry ? "1" : "0"
            f["WINMAC_RAY_EMPTY_PROGRAMS"] = optimiseRadiance == true ? Self.radianceProgram : ""
        }
        if highMemory == true { f["WINMAC_METAL_BUDGET_GB"] = "14" }
        if fixedWindow ?? false { f["WINMAC_WINDOW_SIZE"] = (wideOutput || qhd) ? resolution : "1920x1080" }
        if wideOutput { f["WINMAC_ULTRAWIDE"]="1" }
        if dynamicCPU == true { f["WINMAC_SUBRENDER_LPT"]="dynamic" }
        if splitLights == true { f["WINMAC_LIGHTING_SPLIT"]="1" }
        if nativeFP16 == true { f["WINMAC_METAL_F16_RNE"]="1" }
        if weatherFix == true { f["WINMAC_WEATHER_FIX"]="1" }
        if rainFix == true { f["WINMAC_RAIN_FIX"]="1" }
        if metalTemporal && autoExposure == false { f["WINMAC_METALFX_AUTO_EXPOSURE"]="0" }
        if hitchLog == true { f["WINMAC_HITCH_MS"]="60" }
        f["WINMAC_METAL_ASPECT"] = (fit ?? true) ? "fit" : "stretch"
        f["WINMAC_METAL_PRESENT_FILTER"] = windowFilter
        if clean == true && scaler != "bilinear" { f["WINMAC_METALFX_CLEAN"] = "1" }
        if temporalDetail == true && temporalScaler { f["WINMAC_TEMPORAL_DETAIL"] = "1" }
        if adaptiveSharp == true && temporalDetail == true && sharpen == true && temporalScaler { f["WINMAC_TEMPORAL_DETAIL"]="2" }
        if sharpen == true && scaler != "bilinear" { f["WINMAC_METALFX_SHARPNESS"] = "0.55" }
        if fineTextures == true {
            f["WINMAC_FINE_TEXTURES"]="1"
        }
        if tiledAF == true { f["WINMAC_METAL_TILE_AF"] = "4" }
        if nativePad == true {
            f["WINMAC_DUALSENSE"] = "1"
            f["WINMAC_DUALSENSE_FEEDBACK"] = "1"
            f["WINMAC_DUALSENSE_AUDIO"] = "0"
            f["WINMAC_PAD_RUMBLE"] = "0"
        }
        for trial in Trial.all where trials?.contains(trial.id)==true && trial.available(self) {
            f[trial.flag]=trial.value
        }
        if fastPad == true { f["WINMAC_FAST_PAD"] = "1" }
        if psPrompts == true { f["WINMAC_PAD_SYMBOLS"] = "1" }
        f["WINMAC_WIRE_OVERLAY"] = bit(repairWires)
        if !intro { f["WINMAC_KEYS"] = "" }
        if timings {
            f["WINMAC_METAL_GPU_TIMES"] = "1"
            if sampled == true { f["WINMAC_METAL_GPU_SAMPLE"] = "8" }
        }
        if resolution != "Native" || exact != nil || (virtualUI == true && !wideOutput) { f["WINMAC_OUTPUT"] = output }
        if let exact { f["WINMAC_RENDER_SIZE"]=exact }
        if virtualUI == true && !wideOutput && !qhd { f["WINMAC_VIRTUAL_4K_UI"]="1" }
        if streamStore == true { f["WINMAC_DSTORAGE_STORE"]="1" }
        if useMetal4 {
            if useFSR { f["WINMAC_FSR4_MTL4_INLINE"]="1" }
            f["WINMAC_METAL4_CMD"]="1"
            f["WINMAC_MTL4_FX"] = bit(sameQueue)
            if sameQueue { f["WINMAC_METALFX_FG_PROJECT"]="0" }
        }
        if translateRT == true && rayMode == .hardware {
            f["WINMAC_SHADER_REPLACE"]="0"
            f["WINMAC_RAY_QUERIES"]="1"
        }
        let requested=SceneSetting.all.compactMap { field -> String? in
            guard let level=sceneLevels?[field.id], field.choices.contains(level) else {return nil}
            return field.id+"="+level
        }
        if !requested.isEmpty { f["WINMAC_TITLE_SET"]=requested.joined(separator:",") }
        if budget != "off" { f["WINMAC_FRAME_BUDGET"]=budget }
        for field in GameField.fields {
            if let v=gameXML?[field.id] { f[field.flag]=v }
        }
        return f
    }
}
extension Profile {
    var activeTests:[String] {
        let f=flags
        var items=[String]()
        if useMetal4 { items.append(f["WINMAC_MTL4_FX"]=="1" ? "Metal 4 + MetalFX 4" : "Metal 4") }
        if f["WINMAC_RAY_QUERIES"]=="1" { items.append("Translated rays") }
        if streamStore == true { items.append("Streaming cache") }
        if virtualUI == true && !wideOutput && !qhd { items.append("Virtual 4K HUD") }
        if exact != nil { items.append("Exact render size") }
        if budget != "off" { items.append(budget=="adaptive" ? "Adaptive resolution" : "Frame report") }
        if dynamicCPU == true { items.append("Dynamic CPU scheduling") }
        if splitLights == true { items.append("Parallel lighting") }
        if nativeFP16 == true { items.append("Native FP16 conversion") }
        if weatherFix == true { items.append("Dynamic weather") }
        if rainFix == true { items.append("Free-roam rain") }
        if metalTemporal && autoExposure == false { items.append("Fixed exposure") }
        if hitchLog == true { items.append("Stutter logging") }
        if wideOutput { items.append("16∶10 output") }
        if parallelMips == true { items.append("Parallel texture loading") }
        if f["WINMAC_METALFX_SHARPNESS"] != nil && f["WINMAC_TEMPORAL_DETAIL"] != "2" { items.append("MetalFX sharpening") }
        if armWine == true { items.append("ARM64 Wine") }
        if fineTextures == true { items.append("Finer textures") }
        if tiledAF == true { items.append("4× texture filtering") }
        if nativePad == true { items.append("Native DualSense") }
        if psPrompts == true { items.append("PlayStation prompts") }
        if !repairWires { items.append("Power line repair off") }
        if f["WINMAC_METALFX_CLEAN"] != nil { items.append("Reduce stippling") }
        if let detail=f["WINMAC_TEMPORAL_DETAIL"] { items.append(detail=="2" ? "Adaptive sharpening" : "Temporal detail") }
        if highTextures == true { items.append("High textures") }
        if hdrActive { items.append("Native HDR") }
        if f["WINMAC_XDR"] != nil { items.append("XDR highlights") }
        if rayMode == .hybrid && parallelGeometry { items.append("Parallel RT geometry") }
        if sceneryFix == true { items.append("Scenery flicker fix") }
        if f["WINMAC_FG_CUT_GUARD"] != nil { items.append("Camera cut protection") }
        if !activeXML.isEmpty { items.append("World overrides (\(activeXML.count))") }
        return items
    }
}
struct Config: Codable {
    var profiles = [Profile(name:"Compute")]
    var index = 0
    var exe = home.appendingPathComponent("Games/Grand Theft Auto VI/game/game_scarlett_master.exe").path
}
func command(_ flags:[String:String], _ exe:String, _ script:URL) -> Process {
    let task = Process()
    task.currentDirectoryURL = root
    task.executableURL = script
    task.arguments = [exe]
    var env = ProcessInfo.processInfo.environment.filter { key,_ in
        !key.hasPrefix("WINMAC_") && !key.hasPrefix("WINE") && !["RAYS","RAYS_PLUS","BRIDGE_DIR","CARGO_TARGET_DIR"].contains(key)
    }
    env["PATH"] = "/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    // Preserve the existing Lab pack outside the checkout. Hybrid requires it.
    let pack = home.appendingPathComponent("WinMac-RT-Lab/shaders-c12b068")
    if fm.fileExists(atPath: pack.appendingPathComponent("rt").path) {
        env["WINMAC_SHADERS_DIR"] = pack.path
    }
    // The upstream script now enables both by default. Honour Lab's off switches.
    env["WINMAC_METAL4_CMD"]="0"
    env["WINMAC_MTL4_FX"]="0"
    if flags["WINMAC_WINE_ARM64"]=="1" {
        let lib=root.appendingPathComponent("target/native-msc/MetalShaderConverter.pkg/Payload/usr/local/lib/libmetalirconverter.dylib")
        if fm.isReadableFile(atPath:lib.path) { env["WINMAC_MSC_LIB"]=lib.path }
    }
    env.merge(flags) { _,new in new }
    // Apply the selected grass LOD after Series S has populated the runtime settings.
    if let lod=flags["WINMAC_XML_grassLod"], ["0.800000","1.000000"].contains(lod) {
        env["WINMAC_TITLE_SET"]=[flags["WINMAC_TITLE_SET"], "grass_lod="+lod].compactMap{$0}.joined(separator:",")
    }
    for (xml,field) in [("globalIlluminationQuality","global_illumination_quality"),("volumetricsLightingQuality","volumetrics_lighting_quality")] {
        if let level=flags["WINMAC_XML_"+xml], let index=GameField.levels.firstIndex(of:level) {
            env["WINMAC_TITLE_SET"]=[env["WINMAC_TITLE_SET"],field+"="+String(index)].compactMap{$0}.joined(separator:",")
        }
    }
    if env["WINMAC_TITLE_SET"] != nil { env["WINMAC_LOG",default:"warn"] += ",winmac_hle::title_fields=info" }
    if flags["WINMAC_FRAME_BUDGET"] != nil {
        env["WINMAC_LOG",default:"warn"] += ",winmac_gpu::frame_budget=info"
    }
    // Keep the normal warm-up for fixed sizes. The adaptive test timed
    // out with background scaler preparation and completed without it.
    if flags["WINMAC_FRAME_BUDGET"]=="adaptive" && flags["WINMAC_FSR4"] != "1" {
        env["WINMAC_METALFX_PREWARM"]="0"
    }
    if flags["WINMAC_DSTORAGE_STORE"]=="1" {
        env["WINMAC_LOG",default:"warn"] += ",winmac_hle::modules::dsstore=info"
    }
    // Preserve existing profiles while letting the game draw the icons.
    env["WINMAC_PROMPTS"] = env.removeValue(forKey:"WINMAC_PAD_SYMBOLS") == "1" ? "playstation" : "xbox"
    task.environment = env
    return task
}
let script = root.appendingPathComponent("tools/macos/repro-native.sh")
func issue(_ exe:String) -> String? {
    guard exe.lowercased().hasSuffix(".exe"), fm.isReadableFile(atPath:exe) else { return "Choose the game executable in Setup." }
    guard fm.isExecutableFile(atPath:script.path) else { return "Cannot find repro-native.sh in the fork." }
    for path in ["target/launcher-metal/x86_64-windows/winmac_metal.dll","target/launcher-metal/x86_64-unix/winmac_metal.so","target/wine-cx/bin/wine"] {
        if !fm.isReadableFile(atPath:root.appendingPathComponent(path).path) { return "Missing " + path }
    }
    return nil
}
@MainActor final class Model: ObservableObject {
    @Published var config:Config {
        didSet { if let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data,forKey:"profiles.v1") } }
    }
    @Published var running = ""
    @Published var status = ""
    @Published var files:[URL] = []
    @Published var referenceID:UUID?
    var padHeld=false
    @Published var hasPad=false
    @Published var page = Page.home
    @Published var editing = false
    @Published var removing = false
    @Published var copy = false
    var source:Profile?
    func beginCopy(_ p:Profile,suffix:String=" copy") {
        source=p
        let base=String(p.name.prefix(48))+suffix
        name=base
        var i=2
        while config.profiles.contains(where:{$0.name.caseInsensitiveCompare(name) == .orderedSame}) {
            name=base+" "+String(i)
            i+=1
        }
        copy=true
        editing=true
    }
    @Published var name = ""
    var burst:URL?
    @Published var capturing = false
    @Published var captureNote = ""
    func captureLighting() {
        guard let dir = burst, task != nil, !capturing else { return }
        do {
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let request=dir.appendingPathComponent("request")
            let start=Date()
            try Data().write(to:request,options:.atomic)
            capturing = true
            captureNote="Return to the game now"
            Task { @MainActor in
                var count=0
                for tick in 1...40 {
                    try? await Task.sleep(for:.milliseconds(500))
                    guard burst==dir, task != nil else { return }
                    if fm.fileExists(atPath:request.path) {
                        if tick>=8 { captureNote="Waiting for the game" }
                        continue
                    }
                    count=(1...12).filter { n in
                        let url=dir.appendingPathComponent(String(format:"%02d-real.ppm",n))
                        guard let info=try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
                              let modified=info.contentModificationDate,modified>=start else { return false }
                        return (info.fileSize ?? 0)>0 && Date().timeIntervalSince(modified)>0.3
                    }.count
                    if count>0 { captureNote="Captured \(count) of 12 frames" }
                    if count==12 { break }
                }
                if count<12 { captureNote="Capture incomplete · \(count)/12" }
                capturing=false
            }
        } catch { captureNote=error.localizedDescription }
    }
    var task:Process?
    init() {
        if let data = UserDefaults.standard.data(forKey:"profiles.v1"),
           let saved = try? JSONDecoder().decode(Config.self,from:data), saved.profiles.indices.contains(saved.index) {
            var migrated = saved
            for i in migrated.profiles.indices {
                migrated.profiles[i].gameXML?["bvhQuality"] = nil
                for field in GameField.fields where field.tier && migrated.profiles[i].gameXML?[field.id] == "Ultra" {
                    migrated.profiles[i].gameXML?[field.id] = nil
                }
                if migrated.profiles[i].gameXML?.isEmpty == true { migrated.profiles[i].gameXML = nil }
            }
            config = migrated
        } else { config = Config() }
        refresh()
    }
    var current:Profile { config.profiles[config.index] }
    func refresh() {
        files = ((try? fm.contentsOfDirectory(at:logs,includingPropertiesForKeys:nil)) ?? [])
            .filter{$0.pathExtension == "log"}.sorted{$0.lastPathComponent > $1.lastPathComponent}
    }
    func launch(prepareRecent: Bool = false) {
        guard task == nil, issue(config.exe) == nil else { return }
        let p = current
        if p.hdrActive && !prepareRecent && (NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) <= 1 {
            status="Native HDR requires an HDR display."
            return
        }
        capturing=false
        captureNote=""
        var flags = p.flags
        if prepareRecent { flags["WINMAC_PREWARM"] = "recent" }
        let proc = command(flags,config.exe,script)
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let label = p.name.components(separatedBy:CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator:"-")
        let url = logs.appendingPathComponent(date.string(from:Date())+"  "+String(label.prefix(36))+(prepareRecent ? " preparation.txt" : ".log"))
        do {
            try fm.createDirectory(at:logs,withIntermediateDirectories:true)
            let header = "Profile  " + p.name + "\n" + config.exe + "\n" + flags.keys.sorted().map{"\($0)=\(flags[$0]!)"}.joined(separator:"\n") + "\n\n"
            try Data(header.utf8).write(to:url,options:.withoutOverwriting)
            let file = try FileHandle(forWritingTo:url)
            defer { try? file.close() }
            try file.seekToEnd()
            proc.standardOutput = file
            proc.standardError = file
            proc.standardInput = FileHandle.nullDevice
            let copy = prepareRecent ? nil : try GameXML.stage(p.activeXML,hdr:p.hdrActive,highTextures:p.highTextures == true)
            if let copy { proc.environment?["WINMAC_SETTINGS_SESSION"]=String(copy.deletingPathExtension().lastPathComponent.dropFirst(4)) }
            proc.terminationHandler = { proc in
                if let copy { try? fm.removeItem(at:copy) }
                DispatchQueue.main.async {
                    self.task = nil
                    self.running = ""
                    if prepareRecent {
                        self.status = proc.terminationStatus == 0 ? "Preparation finished" : "Preparation failed • See logs in Finder"
                    } else {
                        self.status = proc.terminationStatus == 0 ? "Session ended" : "Exit \(proc.terminationStatus) • See Runs"
                    }
                    self.refresh()
                }
            }
            let dir = url.deletingPathExtension().appendingPathExtension("lighting")
            proc.environment?["WINMAC_LIGHT_BURST"] = dir.path
            burst = prepareRecent ? nil : dir
            do { try proc.run() } catch {
                if let copy { try? fm.removeItem(at:copy) }
                throw error
            }
            task = proc
            running = prepareRecent ? "Preparing Metal pipelines" : p.name
            status = ""
            refresh()
        } catch { status = error.localizedDescription }
    }
}

enum Page:String, CaseIterable {
    case home = "Overview", game = "Graphics", performance = "Performance", world = "World", controls = "Controls", logs = "Runs", setup = "Setup"
    var icon:String {
        switch self {
        case .home: return "square.grid.2x2"
        case .game: return "display"
        case .controls: return "gamecontroller"
        case .performance: return "speedometer"
        case .world: return "globe.americas"
        case .logs: return "clock.arrow.circlepath"
        case .setup: return "gearshape"
        }
    }
}
struct Card<Content:View>:View {
    var title:String
    @ViewBuilder var content: () -> Content
    init(_ title:String,@ViewBuilder _ content:@escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(title.uppercased()).font(.system(size:11,weight:.heavy)).tracking(1.6).foregroundStyle(peach)
            content()
        }.frame(maxWidth:.infinity,alignment:.leading).padding(18)
            .background(panel,in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).stroke(.white.opacity(0.07)))
    }
}
struct RayResults: View {
    struct Score:Decodable,Identifiable {
        let mode:RayMode
        let still:Double
        let sweep:Double
        var id:String { mode.rawValue }
    }
    struct Report:Decodable {
        let description:String
        let scores:[Score]
    }
    // Read the last locally verified benchmark once per launch.
    static let report:Report? = {
        let url=root.appendingPathComponent("bench-logs/lab-ray-test.json")
        guard let data=try? Data(contentsOf:url) else { return nil }
        return try? JSONDecoder().decode(Report.self,from:data)
    }()
    var body:some View {
        if let report=Self.report {
            Divider()
            Grid(alignment:.leading,horizontalSpacing:28,verticalSpacing:6) {
                GridRow {
                    Text("Rendered FPS")
                    Text("Balcony")
                    Text("Camera sweep")
                }.font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(report.scores) { r in
                    GridRow {
                        Text(r.mode.label)
                        Text(String(format:"%.1f",r.still)).foregroundStyle(r.still == report.scores.map(\.still).max() ? mint : Color.primary)
                        Text(String(format:"%.1f",r.sweep)).foregroundStyle(r.sweep == report.scores.map(\.sweep).max() ? mint : Color.primary)
                    }
                }
            }.monospacedDigit()
            Text(report.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        Text("Hybrid and Metal RT are experimental. Changes apply on the next launch.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}
enum OldOption:String {
    case loading="Parallel texture loading"
    case window="Custom window scaling"
    case cache="Metal buffer cache disabled"
    case spacing="Manual 120 Hz frame spacing"
    case warmup="Shader prewarming disabled"
}
extension Profile {
    var inherited:[OldOption] {
        var old=[OldOption]()
        if parallelMips == true { old.append(.loading) }
        if windowFilter != "linear" { old.append(.window) }
        if !cache { old.append(.cache) }
        if !prewarm { old.append(.warmup) }
        if evenFrames == true && !(qhd && generation && !sameQueue) { old.append(.spacing) }
        return old
    }
    mutating func clear(_ option:OldOption) {
        switch option {
        case .loading: parallelMips=nil
        case .window: presentation=nil
        case .cache: cache=true
        case .warmup: prewarm=true
        case .spacing: evenFrames=nil
        }
    }
    var sharpMode:Int {
        get {
            guard sharpen==true && scaler != "bilinear" else { return 0 }
            return temporalScaler && adaptiveSharp==true && temporalDetail==true ? 2 : 1
        }
        set {
            sharpen=newValue != 0
            adaptiveSharp=newValue==2 && temporalScaler
            if adaptiveSharp==true { temporalDetail=true }
        }
    }
    var repairWires:Bool { fineWires ?? wireGaps ?? true }
    mutating func setWires(_ enabled:Bool) {
        fineWires=enabled
        fastWireCheck=nil
        wireGaps=nil
    }
}
struct Options:View {
    @Binding var p: Profile
    let page:Page
    let copyScenery:(Profile)->Void
    func slider(_ title:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,_ step:Double = 0.05) -> some View {
        HStack(spacing:14) {
            Text(title).frame(width:145,alignment:.leading)
            Slider(value:value,in:range,step:step).accessibilityLabel(title)
            Text("\(Int((value.wrappedValue*100).rounded()))%").monospacedDigit().foregroundStyle(mint)
                .frame(width:52,alignment:.trailing)
        }
    }
    func toggle(_ title:String,_ value:Binding<Bool>) -> some View {
        HStack { Text(title); Spacer(); Toggle(title,isOn:value).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
    func note(_ value:String) -> some View {
        Text(value).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    func choice(_ key:WritableKeyPath<Profile,Bool?>, fallback:Bool=false) -> Binding<Bool> {
        Binding(get:{p[keyPath:key] ?? fallback},set:{p[keyPath:key]=$0})
    }
    enum GraphicsTab:String,CaseIterable {
        case display="Display", motion="Motion", textures="Textures", colour="HDR & colour"
    }
    @LabState private var tab:GraphicsTab = .display
    var display:some View {
        Card("Display and upscaling") {
            Picker("Game output",selection:Binding(get:{p.resolution},set:{ value in
                p.resolution=value
                if p.qhd { p.scaler="fsr4" }
                p.exactBase=nil
                if !p.supportsFSR && p.scaler == "fsr4" { p.scaler = "temporal" }
            })) {
                Text("2560 × 1440 · FSR 4 Lite · Experimental").tag("2560x1440")
                Text("1920 × 1080").tag("Native")
                Text("1728 × 1080 · 16∶10").tag("1728x1080")
                Text("1664 × 936").tag("1664x936")
                Text("1280 × 720").tag("1280x720")
            }.pickerStyle(.menu)
            Picker("Upscaler",selection:$p.scaler) {
                Text("MetalFX temporal").tag("temporal")
                Text("FSR 4 Lite · Experimental").tag("fsr4").disabled(!p.supportsFSR)
                Text("MetalFX spatial").tag("spatial")
                Text("Bilinear").tag("bilinear")
            }.disabled(p.qhd).onChange(of:p.scaler) { _,v in if !p.temporalScaler { p.generation=false } }
            note(p.qhd ? "1440p uses FSR 4 Lite. Choose 1080p to try other upscalers." : (p.temporalScaler ? "Uses earlier frames to steady fine edges in motion. Spatial and bilinear use only the current frame and turn off frame generation." : "Enlarges each frame on its own. Try MetalFX temporal for steadier edges and frame generation."))
            if p.useFSR { note("FSR 4 compiles on first use. If unavailable, WinMac falls back to MetalFX temporal.") }
            Divider()
            note("Output sets the final picture size. Render size controls how much detail the game draws before upscaling. Lower it for more FPS without shrinking the menus.")
            if p.qhd {
                Picker("FSR 4 render size",selection:Binding(get:{p.exact ?? Profile.qhdDefault},set:{p.exactBase=$0})) {
                    ForEach(Profile.qhdSizes,id:\.self) { size in
                        Text(size.replacingOccurrences(of:"x",with:" × ")+(size==Profile.qhdDefault ? " · Default" : "")).tag(size)
                    }
                }
                note("The default is 1120 × 630. Try 1152 × 648 for more detail or 1216 × 684 for the sharpest picture. The highest setting cost about 3% in two scenes.")
            } else {
                if p.wideOutput {
                    note("16∶10 uses the MacBook display shape. Keep aspect fit on for fullscreen. Select 1080p to enable FSR 4 Lite.")
                }
                Picker("Render scale",selection:Binding(get:{p.scaleMode},set:{p.renderMode=$0})) {
                    Text("Quality · original").tag("quality")
                    Text("Balanced · 58%").tag("balanced")
                    Divider()
                    ForEach((50...66).filter { $0 != 58 },id:\.self) { n in Text("Custom · \(n)%").tag("\(n)%") }
                }
                .disabled(p.exact != nil)
                note("An exact size overrides the percentage. Select Use render scale to unlock it again.")
                Picker("Exact render size",selection:Binding(get:{p.exact ?? ""},set:{p.exactBase=$0.isEmpty ? nil : $0})) {
                    Text("Use render scale").tag("")
                    ForEach(p.exactChoices,id:\.self) { size in Text(size.replacingOccurrences(of:"x",with:" × ")).tag(size) }
                }
            }
            Label("Rendering at "+p.baseSize+" before upscaling",systemImage:"viewfinder").foregroundStyle(mint)
            if !p.qhd { note("Below 58%, distant details can look softer. Try Quality if foliage or distant wires shimmer. Changing resolution can trigger shader compilation.") }
            DisclosureGroup("Window, HUD and aspect ratio") {
                VStack(spacing:10) {
                    if !p.wideOutput && !p.qhd {
                        toggle("Virtual 4K HUD and map",choice(\.virtualUI))
                        note("Uses a 4K layout at the selected output. Check map markers and menu alignment.")
                    } else if p.wideOutput { note("Virtual 4K layout requires a 16∶9 output.") }
                    toggle(p.wideOutput ? "Keep 16∶10 aspect ratio" : "Keep 16∶9 aspect ratio",choice(\.fit,fallback:true))
                    note("Adds black bars when needed so the picture stays in proportion in fullscreen.")
                    toggle(p.qhd ? "Fix window at 1440p" : "Keep window and HUD size",choice(\.fixedWindow))
                    note(p.qhd ? "Keeps the game window at 2560 × 1440." : (p.wideOutput ? "Keeps the window at 1728 × 1080." : "Keeps the window at 1920 × 1080 even at lower output resolutions."))

                }.padding(.top,10)
            }
        }
    }
    var motion:some View {
        Card("Frame generation") {
            if p.temporalScaler {
                toggle("Frame generation",$p.generation)
                note("Adds an intermediate picture between rendered frames. Motion looks smoother, but input still responds at the rendered frame rate.")
                if p.generation && p.sameQueue {
                    note("MetalFX 4 uses its own interpolation. Switch it off to restore motion projection and camera cut protection.")
                } else if p.generation {
                    DisclosureGroup("Frame generation options") {
                        if p.hdrActive {
                            note("Native HDR uses MetalFX interpolation on the 10-bit picture. Motion projection resumes when HDR is off if selected.")
                        } else {
                            toggle("Motion projection",choice(\.projectFrames,fallback:true))
                            note("Uses scene motion to create intermediate frames. Turn off to use MetalFX interpolation throughout.")
                        }
                        if p.qhd {
                            toggle("Even frame spacing · 120 Hz",choice(\.evenFrames))
                            note("Shows frames at more regular intervals on a 120 Hz display. Try it if camera pans feel uneven around 30 FPS. It can add display latency.")
                        }
                        toggle("Protect camera cuts",choice(\.cutGuard))
                        note("Try this if two views overlap after a cut. It skips one generated frame after a camera reset or a pause over 150 ms.")
                    }
                }
            }
            else { note("For smoother motion, choose MetalFX temporal or FSR 4 Lite under Display. Frame generation is unavailable with spatial or bilinear scaling.") }
        }
    }
    var detailFilters:some View {
        Card("Edges and fine detail") {
            if p.scaler != "bilinear" {
                Picker("Sharpening",selection:Binding(get:{p.sharpMode},set:{p.sharpMode=$0})) {
                    Text("Off").tag(0)
                    Text("55%").tag(1)
                    if p.temporalScaler { Text("Adaptive").tag(2) }
                }.pickerStyle(.segmented)
                note(p.temporalScaler ? "55% brings out texture detail but can exaggerate flicker. Adaptive uses the same strength and eases off where speckles alternate between frames." : "55% increases contrast around edges. Switch it off if you see halos.")
                if p.temporalScaler && p.sharpMode != 2 {
                    toggle("Stabilise fine detail",choice(\.temporalDetail))
                    note("Reduces alternating speckles after upscaling. It may soften moving textures. Adaptive sharpening includes this filter.")
                }
            }
            toggle("Repair power lines",Binding(get:{p.repairWires},set:{p.setWires($0)}))
            note("Restores thin wires in the upscaled picture and follows their fade into the distance. Turn off if wires look too thick.")
        }
    }
    var textures:some View {
        Card("Surface detail") {
            if p.scaler != "bilinear" {
                toggle("Soften grain",choice(\.clean))
                note("Softens low-contrast grain before the HUD is drawn. Turn it off if fabric or grass loses texture.")
            }
            toggle("Finer textures · Experimental",choice(\.fineTextures))
            note("Samples sharper versions of repeating surfaces such as pavement and concrete. Works independently of High textures. Turn off if fine patterns sparkle when moving.")
            toggle("4× texture filtering",choice(\.tiledAF))
            note("Keeps roads and pavements clearer as they stretch into the distance. Preserves stronger filtering if the game already uses it.")
            toggle("High textures · Experimental",choice(\.highTextures))
            note("Sets the Series S texture preset to High for this session. Our fixed-camera test found no consistent increase in detail. Turn off to restore Medium.")
        }
    }
    var colour:some View {
        Card("Brightness and colour") {
            toggle("Native HDR · Experimental",choice(\.nativeHDR))
            if p.nativeHDR == true && !p.hdrActive {
                note("Native HDR is inactive. Use 1080p or FSR 4 at 1440p with linear or nearest window scaling.")
            } else {
                note("Uses the game’s HDR10 picture and the display’s available brightness range. Applies to this launch only and takes priority over XDR highlights.")
            }
            toggle("XDR highlights · Experimental",choice(\.xdr)).disabled(p.hdrActive)
            note("Brightens highlights on compatible screens. The source is SDR, so clipped detail stays clipped. White HUD elements may also brighten.")
            Divider()
            if p.metalTemporal {
                toggle("Automatic exposure",choice(\.autoExposure,fallback:true))
                note("MetalFX adjusts to scene brightness by default. Turn off to test fixed exposure indoors.")
            } else { note("Choose MetalFX temporal under Display to adjust automatic exposure.") }
            TrialGroup(p:$p,section:.colour)
        }
    }
    @LabState private var developerOpen = false
    var developer:some View {
        DisclosureGroup("Developer",isExpanded:$developerOpen) {
            VStack(alignment:.leading,spacing:12) {
                note("Try one change per launch. Wait for shader compilation to finish, then compare the same scene in Runs.")
                Divider()
                toggle("Native ARM64 Wine · Experimental",choice(\.armWine))
                note("Runs Wine natively with a separate shader cache. The first launch can take longer. Turn off to return to CrossOver and Rosetta.")
                toggle("Native FP16 conversion",choice(\.nativeFP16))
                note("Lets the GPU convert numbers into a smaller format. Trying this can trigger shader compilation, so wait before comparing FPS.")
                if p.rayMode == .hardware {
                    toggle("Translate game rays directly",choice(\.translateRT))
                    note("Bypasses the Lab shader pack. Check reflections, shadows and indoor lighting after compilation.")
                } else { note("Select Metal RT to test direct ray translation.") }
                DisclosureGroup("Automatic resolution and slow frame reports") {
                    VStack(spacing:9) {
                        Picker("Frame budget",selection:Binding(get:{p.budget},set:{p.budgetMode=$0})) {
                            Text("Off").tag("off")
                            Text("Report only").tag("observe")
                            Text("Adaptive · 30 FPS").tag("adaptive").disabled(!p.canAdapt)
                        }
                        note("Reports log slow frames and frame times every five seconds. Adaptive needs 1080p, Balanced, a temporal upscaler and no exact size. Other setups use reports only.")
                        if p.budget=="adaptive" { note("Lowers detail to 960 × 544 when the game struggles to reach 30 FPS. Expect softer detail and a pause on resize. A GPU timeout occurred in testing. MetalFX scaler prewarming is disabled in this mode.") }
                    }.padding(.top,10)
                }
                TrialGroup(p:$p,section:.memory)
                TrialGroup(p:$p,section:.audio)
            }.padding(.top,12)
        }
    }
    var performance:some View {
        VStack(spacing:16) {
            Card("Ray tracing and GPU") {
                Picker("Ray tracing",selection:Binding(get:{p.rayMode},set:{p.rays=$0})) {
                    ForEach(RayMode.allCases,id:\.self) { mode in Text(mode.label).tag(mode) }
                }.pickerStyle(.segmented)
                note(p.rayMode.hint)
                toggle("Radiance Cache Optimisation · Experimental",Binding(get:{p.rayMode != .compute && p.optimiseRadiance == true},set:{p.optimiseRadiance=$0})).disabled(p.rayMode == .compute)
                note(p.rayMode == .compute ? "Select Metal RT or Hybrid to use this option. Compute keeps full tracing." : "Off by default. Skipping these rays can make characters glow and rooms go dark in daylight. Changes apply on next launch.")
                if p.rayMode != .compute {
                    toggle("Parallel RT geometry",Binding(get:{p.parallelGeometry},set:{p.overlapRT=$0}))
                    note("Prepares several parts of the scene for ray tracing at once. On by default with Metal RT. Turn it off if shadows or reflections flicker.")
                }
                Divider()
                toggle("Fast shaders · Experimental",Binding(get:{!p.bounds},set:{p.bounds = !$0}))
                note("Disables shader bounds checks. This Mac gained about 0.6 rendered FPS in the warmed balcony test. Switch off if you see flashing, missing effects or GPU errors.")
                if p.useFSR {
                    toggle("FSR 4 on Metal 4 · Experimental",choice(\.fsrInlineCommands))
                    note("Sends upscaling and rendering work to the GPU together to reduce waiting. HDR and frame generation work as before. Turn off if the game pauses unexpectedly.")
                } else {
                    toggle("Metal 4 commands",choice(\.metal4))
                    note("Uses a newer way to send work to the GPU. Turn off if the game freezes or lighting breaks.")
                    if p.hdrActive {
                        note("Native HDR uses the standard MetalFX presentation path. Same-queue interpolation is suspended.")
                    } else if p.useMetal4 && p.scaler != "bilinear" {
                        toggle("MetalFX 4 on the same queue",choice(\.inlineFX))
                        note("Lets MetalFX create the extra frames. This disables motion projection, custom frame spacing and camera cut protection.")
                    } else { note("MetalFX 4 needs Metal 4 commands and a MetalFX upscaler.") }
                }
            }
            Card("CPU, memory and storage") {
                toggle("Dynamic CPU scheduling",choice(\.dynamicCPU))
                note("Balances rendering jobs across CPU workers. Test in busy streets.")
                toggle("Parallel lighting",choice(\.splitLights))
                note("Splits lighting work across workers. Disable if lighting flickers or the game stalls.")
                toggle("Allow more GPU memory",choice(\.highMemory))
                note("Lets graphics reuse up to 14 GiB instead of 10.8 GiB on this Mac. Try it if driving into new areas stutters. Turn it off if the Mac slows down. Total memory use can be higher.")
                toggle("Persistent streaming cache",choice(\.streamStore))
                note("Reuses decoded assets between sessions. Allows about 8 GiB of cached data on disk.")
            }
            Card("Performance tracking") {
                toggle("Log stutters over 60 ms",choice(\.hitchLog))
                note("Saves a log whenever a frame takes longer than 60 milliseconds. Open logs from Runs or press F11 in game for live performance.")
                DisclosureGroup("GPU timing") {
                    Picker("Record",selection:Binding<Int>(get:{p.timings ? (p.sampled == true ? 1 : 2) : 0},set:{p.timings=$0 != 0;p.sampled=$0 == 1})) {
                        Text("Off").tag(0)
                        Text("Every 8th frame").tag(1)
                        Text("Every frame").tag(2)
                    }.pickerStyle(.segmented).padding(.vertical,8)
                    note("Use sampling to inspect GPU work. Recording adds overhead, so leave it off when comparing FPS. Wait for shaders to settle in Overview.")
                }
            }
            Card("Advanced testing") {
                developer
            }
            if !p.inherited.isEmpty {
                Card("Saved overrides") {
                    note("These older settings are still applied to this profile. Duplicate the profile before removing one if you want to compare runs.")
                    ForEach(p.inherited,id:\.self) { item in
                        HStack {
                            Text(item.rawValue)
                            Spacer()
                            Button("Remove") { p.clear(item) }
                        }
                    }
                }
            }
        }
    }
    var world:some View {
        VStack(spacing:16) {
            Card("Series S+ · Experimental") {
                note("Uses Series X values for trees, distant objects, grass shadows and shadows from leaves and fences (Medium), plus ray-tracing geometry (High). About 3% slower in two 1440p scenes. Dense grass is untested.")
                let upgraded=p.sceneryCopy
                if upgraded.sceneLevels == p.sceneLevels {
                    Label("This profile already uses these scenery settings",systemImage:"checkmark.circle.fill").foregroundStyle(mint)
                } else {
                    Button { copyScenery(upgraded) } label: {
                        Label("Create S+ profile…",systemImage:"plus.square.on.square")
                    }
                    note("Copies your current profile and changes only these scenery settings. Keeps your resolution, upscaler and controls. Choose the original profile to switch back.")
                }
            }
            Card("Population and distance") {
                slider("Crowds",$p.crowd,0...1.5)
                slider("Traffic",$p.traffic,0...1.5)
                slider("Draw distance",$p.detail,0.2...1.5)
                note("100% is the game default. Reduce crowds and traffic if busy streets stutter. Increase draw distance to see more detail farther away, at a possible FPS cost.")
            }
            Card("Weather and lighting") {
                toggle("Dynamic weather",choice(\.weatherFix))
                note("Restores weather progression on supported game builds.")
                toggle("Free-roam rain",choice(\.rainFix))
                note("Allows rain outside missions. Weather still determines when it rains.")
                Divider()
                GameOptions(p:$p,tiers:true)
            }
            Card("Scenery and shadows") {
                toggle("Distant scenery flicker fix",choice(\.sceneryFix))
                note("Try this if distant trees or buildings blink. Waiting for visibility checks can lower FPS.")
                SceneOptions(p:$p)
                GameOptions(p:$p,tiers:false)
                note("Adjust motion blur in the game with F10.")
            }
        }
    }
    var body:some View {
        switch page {
        case .game:
            Picker("Graphics section",selection:$tab) {
                ForEach(GraphicsTab.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
            switch tab {
            case .display: display
            case .motion:
                motion
                detailFilters
            case .textures: textures
            case .colour: colour
            }
            Card("Picture defaults") {
                DisclosureGroup("Reset picture settings") {
                    note("Resets window scaling, HDR, XDR, texture filters, power lines, frame spacing, cut protection and the scenery flicker fix across all tabs in this profile. Keeps resolution, upscaler, frame generation on/off, exposure and night lighting experiments.")
                    Button("Reset picture settings") { p.resetPictureOptions() }.padding(.top,8)
                }
            }
        case .performance: performance
        case .world: world
        default: EmptyView()
        }
    }
}
struct QueueStatus:Sendable {
    let pending:Int, seconds:Int
    init?(_ line:Substring) {
        let a=line.split(separator:" ")
        guard a.count==4, a[0]=="lab_queue", let n=Int(a[1]), let t=Int(a[3]),n>=0,t>=0 else {return nil}
        pending=n; seconds=t
    }
    var ready:Bool {pending==0 && seconds>=15}
    var text:String {
        if pending>0 {return "Compiling · \(pending) pending"}
        return ready ? "Shaders quiet · \(seconds)s" : "Settling · \(seconds) / 15s"
    }
}
// Read only the tail so a multi-hour diagnostics log never loads into memory.
func metrics(_ file:URL) -> Metrics? {
    guard let f = try? FileHandle(forReadingFrom:file) else { return nil }
    defer { try? f.close() }
    guard let end = try? f.seekToEnd() else { return nil }
    let limit:UInt64 = 2_097_152
    try? f.seek(toOffset:end > limit ? end-limit : 0)
    guard let bytes = try? f.read(upToCount:Int(limit)) else { return nil }
    var samples:[(Double,Double)] = []
    var frameReport:String?
    var lastQueue:QueueStatus?
    var state:QueueStatus?
    var quiet=[Double]()
    var previousPipes:String?
    for line in String(decoding:bytes,as:UTF8.self).split(separator:"\n") {
        if line.hasPrefix("lab_queue "), let q=QueueStatus(line) { lastQueue=q; state=q; continue }
        guard line.contains("metal frame summary") || line.contains("metal frame budget") else {continue}
        let clean = String(line).replacingOccurrences(of:"\u{1b}\\[[0-9;]*m",with:"",options:.regularExpression)
        let words = clean.split(separator:" ")
        if clean.contains("metal frame budget") {
            func value(_ prefix:String) -> Int? {
                words.first(where:{$0.hasPrefix(prefix)}).flatMap { Int($0.dropFirst(prefix.count)) }
            }
            if let slow=value("over_40ms="), let p95=value("p95_us="), let p99=value("p99_us=") {
                frameReport=String(format:"Last 5 s   ·   P95 %.1f ms   ·   P99 %.1f ms   ·   %d over 40 ms",Double(p95)/1000,Double(p99)/1000,slow)
            }
            continue
        }
        guard let fps = words.first(where:{$0.hasPrefix("fps=")}).flatMap({Double($0.dropFirst(4))}),
              let gpu = words.first(where:{$0.hasPrefix("gpu_ms=")}).flatMap({Double($0.dropFirst(7))}),
              fps.isFinite, gpu.isFinite, fps > 0 else { continue }
        samples.append((fps,gpu))
        let pipes=clean.components(separatedBy:"pipelines=[").dropFirst().first?.components(separatedBy:"]").first
        if let q=state, q.ready, q.seconds>=20, pipes != nil, pipes==previousPipes,
           words.contains("gpu_errors=0"), words.contains("skipped=0") { quiet.append(fps) }
        previousPipes=pipes
        state=nil
    }
    guard !samples.isEmpty else { return nil }
    func median(_ list:[Double]) -> Double {
        let a = list.sorted()
        return (a[(a.count-1)/2]+a[a.count/2])/2
    }
    samples=Array(samples.suffix(6))
    let gpu = samples.map{$0.1}.filter{$0>0}
    return Metrics(frameReport:frameReport,fps:median(samples.map{$0.0}),gpu:gpu.isEmpty ? nil : median(gpu),samples:samples.reversed().map{$0.0},queue:lastQueue,warm:quiet.isEmpty ? nil : median(Array(quiet.suffix(6))))
}
struct Metrics:Sendable {
    let frameReport:String?
    let fps:Double
    let gpu:Double?
    let samples:[Double]
    let queue:QueueStatus?
    let warm:Double?
    var label:String {
        let gpuText = gpu.map { String(format:"   •   %.1f ms GPU",$0) } ?? ""
        return String(format:"%.1f FPS",fps) + gpuText + "   •   \(samples.count) windows"
    }
}
func score(_ url:URL) -> String? { metrics(url)?.label }

struct Snapshot:Sendable {
    let name:String
    let flags:[String:String]
    let qualityApplied:Bool
    let result:Metrics?
    init(_ url:URL) {
        result = metrics(url)
        var header = ""
        if let f = try? FileHandle(forReadingFrom:url) {
            defer { try? f.close() }
            if let data = try? f.read(upToCount:16384) { header = String(decoding:data,as:UTF8.self) }
        }
        qualityApplied=header.contains("Series S quality applied GI/BVH/volume/light")
        let lines = header.components(separatedBy:"\n")
        name = lines.first?.hasPrefix("Profile  ") == true ? String(lines[0].dropFirst(9)) : "Unknown profile"
        var values = [String:String]()
        for line in lines.dropFirst(2) where lines.first?.hasPrefix("Profile  ") == true {
            if line.isEmpty { break }
            let parts = line.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        if values["RAYS"] == "compute" && values["WINMAC_UPSCALER_MODE"] == nil {
            values["WINMAC_UPSCALER_MODE"]="quality"
        }
        flags = values
    }
    func changes(from other:Snapshot) -> [String] {
        Set(flags.keys).union(other.flags.keys).filter { flags[$0] != other.flags[$0] }.sorted()
    }
}

// Show the controls behind the lighting preset, keeping the raw entries
// available for older or incomplete logs that cannot be reconstructed.
func changedSettings(_ before:[String:String],_ after:[String:String]) -> [String] {
    var keys=Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    if Profile.restored(before,name:"") != nil && Profile.restored(after,name:"") != nil {
        keys.subtract(["WINMAC_AMBIENT_MIX","WINMAC_AMBIENT_SETTLE","WINMAC_AMBIENT_REFLECT","WINMAC_AMBIENT_REFLECT_FLOOR","WINMAC_AMBIENT_AIR"])
    }
    return keys.sorted{ flagName($0)<flagName($1) }
}
func flagName(_ key:String) -> String {
    if let trial=Trial.all.first(where:{$0.flag==key}) { return trial.title }
    if let f=GameField.fields.first(where:{$0.flag==key}) {return f.label}
    if key == "WINMAC_TITLE_SET" {return "Ray tracing and scenery"}
    if key == "WINMAC_METAL_BOUNDS" { return "Shader bounds checks" }
    if key == "WINMAC_MIP_BANDS" { return "Parallel texture loading" }
    if key == "WINMAC_METAL_SYNC_SCRATCH" { return "Reuse descriptor memory" }
    let names = ["WINMAC_METAL4_CMD":"Metal 4 commands","WINMAC_MTL4_FX":"MetalFX 4",
                 "WINMAC_SHADER_REPLACE":"Shader replacements","WINMAC_RAY_QUERIES":"Translated rays",
                 "WINMAC_VIRTUAL_4K_UI":"Virtual 4K HUD","WINMAC_RENDER_SIZE":"Exact render size",
                 "WINMAC_FRAME_BUDGET":"Frame budget","WINMAC_DSTORAGE_STORE":"Streaming cache",
                 "WINMAC_SUBRENDER_LPT":"Dynamic CPU scheduling","WINMAC_LIGHTING_SPLIT":"Parallel lighting",
                 "WINMAC_METAL_F16_RNE":"Native FP16 conversion","WINMAC_WEATHER_FIX":"Dynamic weather",
                 "WINMAC_RAIN_FIX":"Free-roam rain","WINMAC_HITCH_MS":"Stutter threshold",
                 "WINMAC_METALFX_AUTO_EXPOSURE":"Automatic exposure","WINMAC_ULTRAWIDE":"16∶10 output","WINMAC_WINE_ARM64":"Native ARM64 Wine","WINMAC_FINE_TEXTURES":"Finer textures","WINMAC_HIGH_TEXTURES":"High textures","WINMAC_HDR":"Native HDR","WINMAC_XDR":"XDR highlights","WINMAC_RAY_EMPTY_PROGRAMS":"Radiance Cache Optimisation","WINMAC_METAL_RT_OVERLAP":"Parallel RT geometry","WINMAC_FG_EVEN":"Even frame spacing","WINMAC_FG_CUT_GUARD":"Camera cut protection","WINMAC_METAL_WIRE_EARLY":"Fast wire check","RAYS":"Ray tracing","WINMAC_UPSCALER_MODE":"Render scale","WINMAC_METAL_BUDGET_GB":"Metal RAM budget","WINMAC_METALFX_SHARPNESS":"Sharpening","WINMAC_METAL_TILE_AF":"Texture filtering","WINMAC_AMBIENT":"Interior fill","WINMAC_AMBIENT_FLOOR":"Minimum light",
                 "WINMAC_AMBIENT_LEFT":"Steady lighting","WINMAC_AMBIENT_GUARD":"Camera turn guard",
                 "WINMAC_METAL_ASPECT":"Aspect ratio","WINMAC_METAL_FPS_OVERLAY":"FPS counter",
                 "WINMAC_METAL_PRESENT_FILTER":"Window scaling","WINMAC_DRAW_SCALE":"Draw distance",
                 "WINMAC_KEYS":"Automatic Enter","WINMAC_METAL_GPU_TIMES":"GPU timings",
                 "WINMAC_FAST_PAD":"Fast controller polling","WINMAC_PAD_SYMBOLS":"Button prompts","WINMAC_METALFX_FG":"Frame generation","WINMAC_AMBIENT_LOCAL":"Local flash guard",
                 "WINMAC_WIRE_OVERLAY":"Power line repair","WINMAC_METAL_WIRE_GAPS":"Legacy wire filter","WINMAC_TEMPORAL_DETAIL":"Temporal detail",
                 "WINMAC_PANEL_LIGHTS":"Ceiling lights","WINMAC_OUTPUT":"Output resolution",
                 "WINMAC_FSR4":"FSR 4","WINMAC_FSR4_MODE":"FSR model","WINMAC_FIDELITYFX_METALFX":"MetalFX mode","WINMAC_METALFX_CLEAN":"Fine stippling"]
    return names[key] ?? key.replacingOccurrences(of:"WINMAC_",with:"").replacingOccurrences(of:"_",with:" ").localizedCapitalized
}
func flagValue(_ key:String,_ raw:String?) -> String {
    if let trial=Trial.all.first(where:{$0.flag==key}) { return raw==trial.value ? "On" : "Off" }
    if ["WINMAC_HIGH_TEXTURES","WINMAC_FINE_TEXTURES","WINMAC_WINE_ARM64"].contains(key) { return raw=="1" ? "On" : "Off" }
    if key=="WINMAC_TITLE_SET",let text=raw,let levels=SceneSetting.decode(text) {
        return SceneSetting.all.compactMap{ field in levels[field.id].map{ field.label+" · "+SceneSetting.label($0) } }.joined(separator:", ")
    }
    if key.hasPrefix("WINMAC_XML_") { return GameField.display(raw) }
    if key=="WINMAC_METALFX_AUTO_EXPOSURE" { return raw=="0" ? "Off" : "On" }
    if key=="WINMAC_HITCH_MS" { return raw.map { $0+" ms" } ?? "Off" }
    if ["WINMAC_SUBRENDER_LPT","WINMAC_LIGHTING_SPLIT","WINMAC_METAL_F16_RNE","WINMAC_WEATHER_FIX","WINMAC_RAIN_FIX","WINMAC_ULTRAWIDE"].contains(key) { return raw == nil ? "Off" : "On" }
    if key == "WINMAC_METALFX_SHARPNESS" { return raw == "0.55" ? "55%" : raw ?? "Game" }
    if key == "WINMAC_METAL_TILE_AF" { return raw == "4" ? "4× minimum" : raw ?? "Game" }
    if key == "WINMAC_TEMPORAL_DETAIL" && raw=="2" { return "Adaptive" }
    if ["WINMAC_FAST_PAD","WINMAC_METAL_RT_OVERLAP","WINMAC_FG_EVEN","WINMAC_FG_CUT_GUARD","WINMAC_XDR"].contains(key) { return raw=="1" ? "On" : "Off" }
    if key == "WINMAC_WIRE_OVERLAY" || key == "WINMAC_METAL_WIRE_EARLY" { return raw == "1" ? "On" : "Off" }
    if key=="WINMAC_FRAME_BUDGET" { return raw?.capitalized ?? "Off" }
    if key=="WINMAC_SHADER_REPLACE" { return raw=="0" ? "Off" : "Lab pack" }
    if ["WINMAC_METAL4_CMD","WINMAC_MTL4_FX","WINMAC_RAY_QUERIES","WINMAC_VIRTUAL_4K_UI","WINMAC_DSTORAGE_STORE"].contains(key) { return raw=="1" ? "On" : "Off" }
    if key == "WINMAC_RAY_EMPTY_PROGRAMS" { return raw == Profile.radianceProgram ? "On" : "Off" }
    if key == "RAYS" { return RayMode(rawValue:raw ?? "")?.label ?? "Unknown" }
    if key == "WINMAC_UPSCALER_MODE" { return (raw ?? "quality").capitalized }
    if key == "WINMAC_METAL_BUDGET_GB" { return raw.map { $0+" GiB" } ?? "Auto" }
    if key == "WINMAC_PAD_SYMBOLS" { return raw == "1" ? "PlayStation" : "Xbox" }
    if key == "WINMAC_KEYS" { return raw == nil ? "On" : "Off" }
    if key == "WINMAC_OUTPUT" { return (raw ?? "1920x1080").replacingOccurrences(of:"x",with:" × ") }
    if key == "WINMAC_AMBIENT_LEFT" { return raw == "2.5" ? "On" : "Off" }
    if key == "WINMAC_AMBIENT", let raw,raw.hasPrefix("estimate:") { return String(raw.dropFirst(9))+"×" }
    if raw == nil && ["WINMAC_MIP_BANDS","WINMAC_METAL_SYNC_SCRATCH","WINMAC_AMBIENT","WINMAC_PANEL_LIGHTS","WINMAC_METAL_WIRE_GAPS","WINMAC_TEMPORAL_DETAIL","WINMAC_METALFX_CLEAN","WINMAC_AMBIENT_GUARD","WINMAC_AMBIENT_LOCAL","WINMAC_METAL_GPU_TIMES"].contains(key) { return "Off" }
    guard let value = raw else { return "Default" }
    switch key {
    case "WINMAC_AMBIENT_LOCAL": return value == "2" ? "Hold pulses" : value == "1" ? "Limit" : "Off"
    case "WINMAC_METAL_WIRE_GAPS": return value == "2" ? "Fine" : value == "1" ? "Standard" : "Off"
    case "WINMAC_METAL_BOUNDS","WINMAC_MIP_BANDS","WINMAC_METAL_SYNC_SCRATCH","WINMAC_AMBIENT_GUARD","WINMAC_METAL_FPS_OVERLAY","WINMAC_METAL_GPU_TIMES","WINMAC_METALFX_FG","WINMAC_TEMPORAL_DETAIL","WINMAC_PANEL_LIGHTS","WINMAC_METALFX_CLEAN":
        return value == "1" ? "On" : "Off"
    default: return value.isEmpty ? "Empty" : value
    }
}
final class Comparison:ObservableObject {
    @Published var first:URL?
    @Published var second:URL?
    @Published var pair:[Snapshot] = []
}
struct CompareRuns:View {
    @ObservedObject var m:Model
    let files:[URL]
    @StateObject private var model=Comparison()
    private var urls:[URL] { [model.first ?? files[1],model.second ?? files[0]] }
    func column(_ i:Int,_ selection:Binding<URL?>) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(i == 0 ? "A" : "B").font(.headline).foregroundStyle(mint)
                Picker(i == 0 ? "Reference" : "Comparison",selection:Binding(get:{urls[i]},set:{selection.wrappedValue=$0})) {
                    ForEach(files,id:\.self) { url in Text(url.deletingPathExtension().lastPathComponent).tag(url) }
                }.labelsHidden().frame(maxWidth:.infinity)
            }
            if model.pair.count == 2 {
                if let r = model.pair[i].result {
                    HStack(alignment:.firstTextBaseline) {
                        Text(String(format:"%.1f",r.fps)).font(.system(size:30,weight:.bold,design:.rounded))
                        Text("FPS").font(.caption.bold()).foregroundStyle(.secondary)
                        Spacer()
                        if let gpu = r.gpu { Text(String(format:"%.1f ms GPU",gpu)).font(.callout) }
                    }.monospacedDigit()
                    Text("\(r.samples.count) samples  ·  \(model.pair[i].flags["WINMAC_OUTPUT"] ?? "Native")").foregroundStyle(.secondary).font(.caption)
                } else { Text("No frame samples").foregroundStyle(.secondary) }
                let snap=model.pair[i]
                if let p=Profile.restored(snap.flags,name:snap.name) {
                    Button("Restore as new profile…") { m.beginCopy(p,suffix:" restored") }.controlSize(.small)
                } else { Text("Settings unavailable in this version").font(.caption).foregroundStyle(.secondary) }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        Card("Compare runs") {
            HStack(spacing:18) { column(0,$model.first); Divider(); column(1,$model.second) }
            if urls[0] == urls[1] {
                Text("Choose two different sessions.").foregroundStyle(.orange)
            } else if model.pair.count == 2 {
                let a = model.pair[0], b = model.pair[1]
                if let x=a.result?.warm, let y=b.result?.warm {
                    Text(String(format:"Warm median   %.2f → %.2f FPS    %+.1f%%",x,y,100*(y/x-1))).foregroundStyle(mint)
                } else if let x = a.result, let y = b.result {
                    Text(String(format:"Unfiltered B vs A     %+.1f FPS     %+.1f%%",y.fps-x.fps,100*(y.fps/x.fps-1)))
                        .monospacedDigit().fontWeight(.semibold).foregroundStyle(y.fps >= x.fps ? mint : .orange)
                }
                Divider()
                if a.flags.isEmpty || b.flags.isEmpty {
                    Text("Launch settings unavailable for one or both runs.")
                } else {
                    let keys = changedSettings(a.flags,b.flags)
                    if keys.isEmpty { Text("Identical launch settings").foregroundStyle(.secondary) }
                    ForEach(keys,id:\.self) { key in
                        HStack {
                            Text(flagName(key)).help(key)
                            Spacer()
                            Text(flagValue(key,a.flags[key])).foregroundStyle(.secondary)
                            Image(systemName:"arrow.right").foregroundStyle(.secondary)
                            Text(flagValue(key,b.flags[key])).foregroundStyle(mint)
                        }.font(.callout).textSelection(.enabled)
                    }
                }
            }
            Text("Median of up to six recent 5-second samples. Loading and menus count. Match the scene and camera for a fair comparison.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.task(id:urls) {
            let selected=urls
            model.pair=[]
            let snapshots=await Task.detached(priority:.utility) { selected.map(Snapshot.init) }.value
            if !Task.isCancelled { model.pair=snapshots }
        }
    }
}
struct RunLabel: View {
    let url:URL
    @StateObject var value = RunScore()
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            Text(url.deletingPathExtension().lastPathComponent).monospacedDigit().lineLimit(1)
            if let result = value.text { Text(result).font(.callout).monospacedDigit().foregroundStyle(mint) }
        }.task(id:url) {
            let file = url
            value.text = await Task.detached(priority:.utility) { score(file) }.value
        }
    }
}
final class RunScore:ObservableObject { @Published var text:String? }
// Reconstruct only typed launcher controls. Never pass raw log values into a process.
extension Profile {
    static func restored(_ f:[String:String], name:String) -> Profile? {
        var p=Profile(name:name)
        func on(_ key:String) -> Bool { f["WINMAC_"+key]=="1" }
        func number(_ key:String) -> Double { Double(f["WINMAC_"+key] ?? "") ?? -1 }
        guard let selected=RayMode(rawValue:f["RAYS"] ?? "") else { return nil }
        p.rays=selected
        p.renderMode=f["WINMAC_UPSCALER_MODE"]
        p.scaler=on("FSR4") ? "fsr4" : (f["WINMAC_FIDELITYFX_METALFX"] ?? "")
        p.resolution=f["WINMAC_OUTPUT"] ?? "Native"
        if p.resolution=="1920x1080" { p.resolution="Native" }
        p.virtualUI=on("VIRTUAL_4K_UI")
        p.exactBase=f["WINMAC_RENDER_SIZE"]
        p.streamStore=on("DSTORAGE_STORE")
        if !p.useFSR {
            p.metal4=on("METAL4_CMD")
            p.inlineFX=on("MTL4_FX")
        }
        p.translateRT=on("RAY_QUERIES")
        p.budgetMode=f["WINMAC_FRAME_BUDGET"]
        p.presentation=f["WINMAC_METAL_PRESENT_FILTER"]
        p.crowd=number("CROWD_DENSITY")
        p.traffic=number("TRAFFIC_DENSITY")
        p.detail=number("DRAW_SCALE")
        guard ["temporal","fsr4","spatial","bilinear"].contains(p.scaler),
              ["Native","2560x1440","1728x1080","1664x936","1280x720"].contains(p.resolution),
              !p.qhd || p.useFSR,
              ["linear","nearest","metalfx"].contains(p.windowFilter),
              (0...1.5).contains(p.crowd), (0...1.5).contains(p.traffic),
              (0.2...1.5).contains(p.detail) else { return nil }
        p.generation=on("METALFX_FG")
        p.fps=on("METAL_FPS_OVERLAY")
        p.bounds=on("METAL_BOUNDS")
        p.highMemory=f["WINMAC_METAL_BUDGET_GB"]=="14"
        p.cache=on("METAL_BUFFER_CACHE")
        p.parallelMips=on("MIP_BANDS")
        p.prewarm=on("ASYNC_PREWARM")
        p.timings=on("METAL_GPU_TIMES")
        p.sampled=f["WINMAC_METAL_GPU_SAMPLE"]=="8"
        p.fixedWindow=f["WINMAC_WINDOW_SIZE"] != nil
        p.fit=f["WINMAC_METAL_ASPECT"]=="fit"
        p.intro=f["WINMAC_KEYS"] == nil
        p.clean=on("METALFX_CLEAN")
        if let text=f["WINMAC_TITLE_SET"] {
            guard let values=SceneSetting.decode(text) else {return nil}
            p.sceneLevels=values
        }
        var overrides=[String:String]()
        for field in GameField.fields {
            if let value=f[field.flag] {
                guard field.options.contains(value) else {return nil}
                overrides[field.id]=value
            }
        }
        if !overrides.isEmpty { p.gameXML=overrides }
        p.temporalDetail=on("TEMPORAL_DETAIL") || f["WINMAC_TEMPORAL_DETAIL"]=="2"
        p.adaptiveSharp=f["WINMAC_TEMPORAL_DETAIL"]=="2"
        p.armWine=on("WINE_ARM64")
        p.highTextures=on("HIGH_TEXTURES")
        p.nativeHDR=on("HDR") || on("NATIVE_HDR")
        p.xdr=on("XDR")
        p.cutGuard=on("FG_CUT_GUARD")
        p.evenFrames=on("FG_EVEN")
        p.dynamicCPU=f["WINMAC_SUBRENDER_LPT"]=="dynamic"
        p.splitLights=on("LIGHTING_SPLIT")
        p.nativeFP16=on("METAL_F16_RNE")
        p.weatherFix=on("WEATHER_FIX")
        p.rainFix=on("RAIN_FIX")
        p.autoExposure=f["WINMAC_METALFX_AUTO_EXPOSURE"] != "0"
        p.hitchLog=f["WINMAC_HITCH_MS"]=="60"
        p.sceneryFix=on("WAIT_FOR_CULL")
        p.projectFrames=f["WINMAC_METALFX_FG_PROJECT"] != "0"
        // Older runs without this flag used serial geometry. Keep that choice when restoring a run.
        if let list=f["WINMAC_RAY_EMPTY_PROGRAMS"] { p.optimiseRadiance = list == Profile.radianceProgram }
        p.overlapRT = selected == .compute ? nil : on("METAL_RT_OVERLAP")
        p.sharpen=f["WINMAC_METALFX_SHARPNESS"]=="0.55"
        p.fineTextures=on("FINE_TEXTURES")
        p.tiledAF=f["WINMAC_METAL_TILE_AF"]=="4"
        p.psPrompts=on("PAD_SYMBOLS")
        p.nativePad=on("DUALSENSE")
        p.trials=Set(Trial.all.filter{ f[$0.flag]==$0.value }.map{$0.id})
        p.fastPad=on("FAST_PAD")
        p.setWires(on("WIRE_OVERLAY") || ["1","2"].contains(f["WINMAC_METAL_WIRE_GAPS"] ?? ""))
        // Logs before Lab 1.9 used the original render size.
        // Old run logs may contain retired options. Never replay those flags.
        var expected=f.filter { !$0.key.hasPrefix("WINMAC_AMBIENT") }
        for key in ["WINMAC_PANEL_LIGHTS","WINMAC_METAL_SYNC_SCRATCH","WINMAC_METAL_TEX_VIEW_LEVELS","WINMAC_XML_motionBlur","WINMAC_XML_motionBlurScale"] {
            expected[key]=nil
        }
        if p.useFSR && expected["WINMAC_FSR4_MTL4_INLINE"]=="1" { p.fsrInlineCommands=true }
        else if p.useFSR { expected["WINMAC_METAL4_CMD"]=nil; expected["WINMAC_MTL4_FX"]=nil }
        if expected["BRIDGE_DIR"]=="lab-detail11" && p.fineTextures==true {
            expected["BRIDGE_DIR"]=p.useFSR ? nil : "launcher-metal"
        }
        if selected != .compute && expected["WINMAC_RAY_EMPTY_PROGRAMS"] == nil { expected["WINMAC_RAY_EMPTY_PROGRAMS"]="" }
        if selected != .compute && expected["WINMAC_METAL_RT_OVERLAP"] == nil { expected["WINMAC_METAL_RT_OVERLAP"]="0" }
        if expected["WINMAC_UPSCALER_MODE"] == nil { expected["WINMAC_UPSCALER_MODE"]="quality" }
        return p.flags == expected ? p : nil
    }
}

struct SessionPanel:View {
    @ObservedObject var m:Model
    let url:URL
    @StateObject private var data=SessionData()
    var body:some View {
        let live = !m.running.isEmpty
        Card(live ? "Live session" : "Latest session") {
            if let s=data.snapshot {
                HStack {
                    Text(s.name).font(.headline).lineLimit(1)
                    Text(String(url.lastPathComponent.prefix(19))).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let p=Profile.restored(s.flags,name:s.name) {
                        Button("Restore as new profile…") { m.beginCopy(p, suffix:" restored") }
                    }
                    Button("Runs") { m.page = .logs }
                }
                if s.flags["WINMAC_HIGH_TEXTURES"]=="1" || GameField.fields.contains(where:{$0.tier && s.flags[$0.flag] != nil}) {
                    Text(s.qualityApplied ? "Series S applied the quality override" : "Quality override requested • unconfirmed in log header")
                        .font(.caption).foregroundStyle(s.qualityApplied ? mint : Color.orange)
                }
                if let r=s.result {
                    if let report=r.frameReport {
                        Text(report).font(.callout).monospacedDigit().foregroundStyle(mint)
                            .help("95% and 99% of rendered frames arrived within these times. Lower is better.")
                    }
                    if let q=r.queue {
                        HStack {
                            Circle().fill(q.ready ? mint : Color.orange).frame(width:8,height:8)
                            Text((live ? "" : "Last reading · ")+q.text)
                            Spacer()
                            if let fps=r.warm { Text(String(format:"Warm median  %.1f FPS",fps)) }
                        }.font(.callout).monospacedDigit().help("Up to six recent samples after 15 quiet seconds. Menus can still count.")
                    }
                    HStack(spacing:18) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(String(format:"%.1f FPS",r.fps)).help("Median of the displayed samples, including menus and loading").font(.system(size:24,weight:.bold,design:.rounded)).foregroundStyle(mint)
                            if let gpu=r.gpu { Text(String(format:"%.1f ms GPU",gpu)).foregroundStyle(.secondary) }
                        }.monospacedDigit()
                        Divider()
                        VStack(alignment:.leading,spacing:5) {
                            HStack(alignment:.bottom,spacing:6) {
                                ForEach(r.samples.indices,id:\.self) { i in
                                    let fps=r.samples[i]
                                    RoundedRectangle(cornerRadius:3).fill(mint.opacity(i==r.samples.count-1 ? 1 : 0.42))
                                        .frame(maxWidth:48).frame(height:max(2,30*fps/(r.samples.max() ?? 1)))
                                        .help(String(format:"%.1f FPS",fps))
                                }
                            }.frame(height:30,alignment:.bottom)
                            Text("5-second samples · latest on right").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                } else {
                    Text(live ? "Waiting for frame samples…" : "No frame samples recorded").foregroundStyle(.secondary)
                }
                if !s.flags.isEmpty {
                    Divider()
                    let now=m.current.flags
                    let keys=changedSettings(s.flags,now)
                    if keys.isEmpty {
                        Label("Next launch matches this session",systemImage:"checkmark.circle").foregroundStyle(mint)
                    } else {
                        DisclosureGroup("Changes for next launch (\(keys.count))") {
                            ForEach(keys,id:\.self) { key in
                                HStack {
                                    Text(flagName(key)).help(key)
                                    Spacer()
                                    Text(flagValue(key,s.flags[key])).foregroundStyle(.secondary)
                                    Image(systemName:"arrow.right")
                                    Text(flagValue(key,now[key])).foregroundStyle(mint)
                                }.font(.callout).padding(.top,4)
                            }
                        }
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }.task(id:url.path+m.running) {
            let file=url
            repeat {
                let snap=await Task.detached(priority:.utility) { Snapshot(file) }.value
                guard !Task.isCancelled else { return }
                data.snapshot=snap
                if !live { return }
                try? await Task.sleep(for:.seconds(5))
            } while !Task.isCancelled
        }
    }
}
final class SessionData:ObservableObject { @Published var snapshot:Snapshot? }

typealias LabState<Value> = SwiftUI.State<Value>
struct Dashboard:View {
    @LabState private var editingBindings = false
    @StateObject var m = Model()
    @MainActor private func pollPad() {
        guard let g=GCController.controllers().first?.extendedGamepad else {if m.hasPad {m.hasPad=false};m.padHeld=false;return}
        if !m.hasPad {m.hasPad=true}
        let page=(g.dpad.right.isPressed ? 1 : 0)-(g.dpad.left.isPressed ? 1 : 0)
        let profile=(g.rightShoulder.isPressed ? 1 : 0)-(g.leftShoulder.isPressed ? 1 : 0)
        let held=page != 0 || profile != 0
        defer {m.padHeld=held}
        guard held,!m.padHeld,NSApp.isActive,NSApp.keyWindow?.isMainWindow==true,NSApp.keyWindow?.attachedSheet==nil,
              m.running.isEmpty,!m.editing,!m.removing else {return}
        if page != 0,let i=Page.allCases.firstIndex(of:m.page) {
            m.page=Page.allCases[(i+page+Page.allCases.count)%Page.allCases.count]
        } else if profile != 0 {
            let n=m.config.profiles.count
            m.config.index=(m.config.index+profile+n)%n
        }
    }
    var profile:Binding<Profile> {
        Binding(get:{m.current},set:{let index = m.config.index; m.config.profiles[index] = $0})
    }
    func summary(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:15,weight:.semibold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    @ViewBuilder var overview:some View {
        let p=m.current
        let flags=p.flags
        VStack(spacing:0) {
            SunsetBanner(shortcut:"Edit graphics") { m.page = .game }
            HStack {
                summary("Render base",p.baseSize)
                summary("Output",p.resolution == "Native" ? "1920 × 1080" : p.resolution.replacingOccurrences(of:"x",with:" × "))
                summary("Upscaler",p.scalerLabel)
                summary("Frame generation",flags["WINMAC_METALFX_FG"] == "1" ? "On" : "Off")
            }.padding(.horizontal,20).padding(.vertical,15).background(panel)
        }.clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).stroke(.white.opacity(0.12)))
        if m.config.profiles.count > 1 {
            DisclosureGroup("Compare saved profiles") {
                VStack(alignment:.leading,spacing:10) {
                    let other=m.config.profiles.filter{$0.id != p.id}
                    if let ref=other.first(where:{$0.id==m.referenceID}) ?? other.first {
                        Picker("Compare against",selection:Binding(get:{ref.id},set:{m.referenceID=$0})) {
                            ForEach(other,id:\.id) { item in Text(item.name).tag(item.id) }
                        }
                        let keys=changedSettings(ref.flags,flags)
                        if keys.isEmpty { Text("Same launch settings").foregroundStyle(.secondary) }
                        ForEach(keys,id:\.self) { key in
                            HStack {
                                Text(flagName(key))
                                Spacer()
                                Text(flagValue(key,ref.flags[key])).foregroundStyle(.secondary)
                                Image(systemName:"arrow.right")
                                Text(flagValue(key,flags[key])).foregroundStyle(mint)
                            }
                        }
                    }
                }.padding(.top,8).font(.callout)
            }
        }
        Card("Profile options") {
            HStack {
                Toggle("FPS counter",isOn:profile.fps).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text("F11 opens the performance panel").font(.callout).foregroundStyle(.secondary)
            }
            if !p.inherited.isEmpty {
                Button("Review saved overrides (\(p.inherited.count))") { m.page = .performance }
            }
            let enabled = p.activeTests
            if !enabled.isEmpty {
                Divider()
                LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)],alignment:.leading,spacing:9) {
                    ForEach(enabled,id:\.self) { item in
                        Label(item,systemImage:"checkmark.circle.fill").foregroundStyle(.primary,mint).font(.callout)
                    }
                }
            }
            if p.highMemory == true { Label("Metal RAM budget · 14 GiB",systemImage:"memorychip").foregroundStyle(mint) }
            if !p.bounds {
                Label("Fast shaders · Bounds checks off",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            if p.timings { Label("GPU profiling is on. Disable it for FPS tests.",systemImage:"stopwatch").foregroundStyle(.orange) }
        }
        if let file=m.files.first { SessionPanel(m:m,url:file).id(file) }
    }
    @ViewBuilder var controls:some View {
        Card("Controller and buttons") {
            Toggle("PlayStation prompts",isOn:Binding(get:{m.current.psPrompts ?? false},set:{profile.wrappedValue.psPrompts=$0}))
                .help("Use the game’s PlayStation icons on supported builds")
                .toggleStyle(.switch).controlSize(.small)
            Text("Shows PlayStation symbols instead of Xbox letters on supported builds. Your button assignments stay the same.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button("Edit button mappings…") { editingBindings = true }
                .sheet(isPresented:$editingBindings) { BindingEditor() }
            Text("Saved button mappings reload during play and apply to every profile.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Toggle("Native DualSense · USB or Bluetooth",isOn:Binding(get:{m.current.nativePad ?? false},set:{profile.wrappedValue.nativePad=$0}))
                .toggleStyle(.switch).controlSize(.small)
            Text("Uses the first connected DualSense and pauses Wine controller input until you disconnect it. Adjust feedback with F10. Audio stays on your Mac’s selected output.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TrialGroup(p:profile,section:.pad)
            Toggle("Fast controller polling · Experimental",isOn:Binding(get:{m.current.fastPad ?? false},set:{profile.wrappedValue.fastPad=$0}))
                .toggleStyle(.switch).controlSize(.small)
            Text("Checks input every 4 ms instead of 8 ms while a controller is connected. Can pick up quick taps sooner and uses more CPU.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        Card("In-game shortcuts") {
            Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:10) {
                GridRow { Text("F6"); Text("Release the mouse") }
                GridRow { Text("F7"); Text("Toggle first-person view") }
                GridRow { Text("F10"); Text("Game settings, motion blur and controller feedback") }
                GridRow { Text("F11"); Text("Performance panel") }
            }.font(.callout)
        }
    }
    func duplicate() { m.beginCopy(m.current) }
    var sidebar:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                SunsetMark()
                Text("WinMac").font(.system(size:20,weight:.black,design:.rounded)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.8)
                Text("LAB").font(.system(size:10,weight:.heavy)).foregroundStyle(rose).padding(.horizontal,6).padding(.vertical,4).background(rose.opacity(0.13),in:RoundedRectangle(cornerRadius:5))
            }.padding(.bottom,14)
            ForEach(Page.allCases,id:\.self) { item in
                Button { m.page = item } label:{
                    HStack(spacing:12) {
                        Image(systemName:item.icon).frame(width:19).foregroundStyle(m.page == item ? rose : .white.opacity(0.64))
                        Text(item.rawValue).fontWeight(.medium)
                        Spacer()
                    }.padding(11).contentShape(Rectangle())
                        .background(m.page == item ? rose.opacity(0.16) : Color.clear,in:RoundedRectangle(cornerRadius:10))
                        .foregroundStyle(m.page == item ? .white : Color.white.opacity(0.77))
                }.buttonStyle(.plain)
            }
            Divider().padding(.vertical,6)
            HStack {
                Text("PROFILES").tracking(1.4).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Button { duplicate() } label:{Image(systemName:"plus.circle").font(.title3)}
                    .buttonStyle(.plain).foregroundStyle(mint).help("Duplicate current profile (⌘D)").keyboardShortcut("d",modifiers:.command)
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing:4) {
                        ForEach(Array(m.config.profiles.enumerated()),id:\.element.id) { i,p in
                            Button { m.config.index=i } label:{
                                HStack(spacing:9) {
                                    Image(systemName:i==m.config.index ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(i==m.config.index ? mint : Color.secondary)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(p.name).lineLimit(2).minimumScaleFactor(0.86).fontWeight(.medium).multilineTextAlignment(.leading)
                                        Text((p.resolution=="Native" ? "1080" : String(p.resolution.split(separator:"x").last ?? ""))+"p · "+p.scalerLabel)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:0)
                                }.padding(9).contentShape(Rectangle())
                                    .background(i==m.config.index ? panel : Color.clear,in:RoundedRectangle(cornerRadius:9))
                            }.buttonStyle(.plain).id(p.id).help(p.name)
                        }
                    }
                }.onChange(of:m.current.id,initial:true) { _,id in reader.scrollTo(id) }
            }
            Divider()
            Text("SERIES S").tracking(1.5).font(.caption.bold()).foregroundStyle(mint).padding(.top,10)
            Text(m.current.rayMode.label + " · Rays").fontWeight(.medium)
            if m.hasPad { Text("← →  Pages   ·   L1 R1  Profiles").font(.caption).foregroundStyle(mint) }
            Text("Native Metal").font(.callout).foregroundStyle(.secondary)
        }.padding(18).frame(width:218).background(dusk.opacity(0.86))
          .overlay(alignment:.trailing){ Rectangle().fill(.white.opacity(0.08)).frame(width:1) }
    }
    var profiles:some View {
        HStack {
            Text(m.page.rawValue).font(.system(size:26,weight:.heavy,design:.rounded)).tracking(-0.5)
            Spacer()
            Text(m.current.name).lineLimit(1).fontWeight(.medium).foregroundStyle(mint).help("Active profile · Edits save automatically")
            Menu {
                Button("Duplicate profile…") { duplicate() }
                Button("Rename…") { m.name = m.current.name; m.copy = false; m.editing = true }
                Button("Delete profile…",role:.destructive) { m.removing = true }.disabled(m.config.profiles.count < 2)
            } label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).frame(width:34).help("Duplicate, rename or delete a profile")
        }
    }
    var setup:some View {
        Card("Game executable") {
            Text(m.config.exe).textSelection(.enabled).foregroundStyle(.secondary)
            Button("Choose executable…") {
                let box = NSOpenPanel()
                box.allowsMultipleSelection = false
                box.directoryURL = URL(fileURLWithPath:m.config.exe).deletingLastPathComponent()
                if box.runModal() == .OK,let url = box.url { m.config.exe = url.path }
            }
            Divider()
            Toggle("Press Enter automatically on startup",isOn:profile.intro)
        }
    }
    @ViewBuilder var runs:some View {
        DisclosureGroup("Previous ray tracing benchmarks") { RayResults() }
        if m.files.count >= 2 { CompareRuns(m:m,files:m.files).id(m.files.map(\.path) + [m.running]) }
        Card("Local session logs") {
            Button("Open logs in Finder") {
                try? fm.createDirectory(at:logs,withIntermediateDirectories:true)
                NSWorkspace.shared.open(logs)
            }
            if m.files.isEmpty { Text("Your first run will appear here with its launch settings.").foregroundStyle(.secondary) }
            Text("Warm comparisons use up to six samples after the shader queue settles. Other medians include loading. Match the scene and camera before comparing.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(m.files,id:\.self){ url in
                Divider()
                HStack {
                    RunLabel(url:url).id(url.path + m.running)
                    Spacer()
                    let captures=url.deletingPathExtension().appendingPathExtension("lighting")
                    if fm.fileExists(atPath:captures.path) {
                        Button { NSWorkspace.shared.open(captures) } label:{ Image(systemName:"photo.stack") }.help("Open lighting captures")
                    }
                    Button("View log") { NSWorkspace.shared.open(url) }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label:{Image(systemName:"folder")}
                }
            }
        }
    }
    var footer:some View {
        HStack(spacing:12) {
            let error = issue(m.config.exe)
            Circle().fill(error == nil ? mint : .orange).frame(width:8,height:8)
            VStack(alignment:.leading,spacing:4) {
                Text(m.running.isEmpty ? (error ?? (m.status.isEmpty ? "Ready to launch" : m.status)) : "Running • " + m.running).fontWeight(.semibold).lineLimit(2).help(m.status)
                Text(m.running.isEmpty ? m.current.rayMode.label + "  ·  " + m.current.baseSize + " base" : (m.captureNote.isEmpty ? "Edits apply to your next run" : m.captureNote)).lineLimit(2).help(m.captureNote).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !m.running.isEmpty && m.burst != nil {
                if let folder=m.burst, !m.captureNote.isEmpty && !m.capturing {
                    Button { NSWorkspace.shared.open(folder) } label:{ Image(systemName:"photo.stack") }.help("Open capture folder")
                }
                Button(m.capturing ? "Requested" : "Capture lighting") { m.captureLighting() }
                    .disabled(m.capturing)
                    .help("Return to the game within four seconds. Saves 12 game frames, generated frames and available MetalFX colour and depth inputs beside the run log. Replaces this run’s previous burst.")
            }
            Button { m.launch() } label:{
                Label(m.running.isEmpty ? "Launch game" : "In session",systemImage:"play.fill")
                    .font(.system(size:15,weight:.heavy,design:.rounded)).foregroundStyle(dusk).frame(width:170,height:46)
                    .background(sunset,in:RoundedRectangle(cornerRadius:13)).shadow(color:rose.opacity(0.2),radius:10,y:3)
            }.buttonStyle(.plain).keyboardShortcut(.return,modifiers:.command).help("Launch game (⌘Return)").disabled(error != nil || !m.running.isEmpty).opacity(error == nil && m.running.isEmpty ? 1 : 0.45)
        }.padding(.horizontal,26).padding(.vertical,16).background(dusk.opacity(0.86)).overlay(alignment:.top){ Divider() }
    }
    var body:some View {
        HStack(spacing:0) {
            sidebar
            VStack(spacing:0) {
                profiles.padding(.horizontal,26).padding(.vertical,20)
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        if m.page == .home { overview }
                        else if m.page == .controls { controls }
                        else if m.page == .setup {
                            setup
                            Card("Shader preparation") {
                                Text("Shaders prepare automatically before play. After an update, rebuild Metal pipelines from recent sessions here to reduce stutters. New scenes can still compile during play.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                Button("Prepare recent pipelines") { m.launch(prepareRecent:true) }
                                    .disabled(!m.running.isEmpty || issue(m.config.exe) != nil)
                            }
                            Card("WinMac fork") {
                                Text(root.path).textSelection(.enabled)
                                Button("Reveal folder"){NSWorkspace.shared.open(root)}
                                Text("Profile edits save automatically on this Mac. Leave F10 picture settings at Default to use launcher values.").foregroundStyle(.secondary)
                            }
                        } else if m.page == .logs { runs }
                        else { Options(p:profile,page:m.page,copyScenery:{ m.beginCopy($0,suffix:" · S+") }).id(m.current.id) }
                    }.padding(.horizontal,26).padding(.bottom,18)
                }
                .id(m.page)
                footer
            }
        }.frame(minWidth:840,minHeight:645)
        .task {
            while !Task.isCancelled {
                pollPad()
                try? await Task.sleep(for:.milliseconds(NSApp.isActive && m.running.isEmpty ? 75 : 1000))
            }
        }
        .background(LinearGradient(colors:[Color(red:0.218,green:0.110,blue:0.233),Color(red:0.094,green:0.075,blue:0.162),dusk],startPoint:.topLeading,endPoint:.bottomTrailing))
        .preferredColorScheme(.dark).tint(mint)
        .alert(m.copy ? "Duplicate profile" : "Rename profile",isPresented:$m.editing) {
            TextField("Profile name",text:$m.name)
            Button("Cancel",role:.cancel){}
            Button("Save"){
                var p = m.copy ? (m.source ?? m.current) : m.current
                p.name = m.name.trimmingCharacters(in:.whitespacesAndNewlines)
                if m.copy { p.id = UUID(); m.config.profiles.append(p); m.config.index = m.config.profiles.count-1 }
                else { profile.wrappedValue = p }
            }.disabled(m.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || m.config.profiles.contains{$0.name.caseInsensitiveCompare(m.name.trimmingCharacters(in:.whitespacesAndNewlines)) == .orderedSame && (m.copy || $0.id != m.current.id)})
        }
        .alert("Delete this profile?",isPresented:$m.removing) {
            Button("Cancel",role:.cancel){}
            Button("Delete",role:.destructive) { let i = m.config.index; m.config.index = 0; m.config.profiles.remove(at:i) }
        }
    }
}
func check() throws {
    let baseline = Profile(name:"A")
    var compact=baseline
    compact.sharpMode=2
    precondition(compact.sharpMode==2 && compact.flags["WINMAC_TEMPORAL_DETAIL"]=="2")
    compact.sharpMode=1
    precondition(compact.flags["WINMAC_TEMPORAL_DETAIL"]=="1")
    compact.sharpMode=0
    precondition(compact.flags["WINMAC_METALFX_SHARPNESS"]==nil)
    compact.setWires(true)
    precondition(compact.flags["WINMAC_WIRE_OVERLAY"]=="1" && compact.flags["WINMAC_METAL_WIRE_GAPS"]==nil && compact.flags["WINMAC_METAL_WIRE_EARLY"]==nil)
    compact.setWires(false)
    precondition(compact.flags["WINMAC_WIRE_OVERLAY"]=="0" && Profile.restored(compact.flags,name:"Off")?.flags==compact.flags)
    compact=baseline
    compact.fill=true; compact.panelLights=true; compact.parallelMips=true; compact.reuseDescriptors=true
    compact.presentation="nearest"; compact.cache=false; compact.prewarm=false
    precondition(compact.inherited.count==4)
    for old in compact.inherited { compact.clear(old) }
    precondition(compact.flags==baseline.flags && compact.inherited.isEmpty)
    let second = Profile(name:"B",scaler:"spatial",generation:true,fill:true,timings:true)
    precondition(baseline.flags["WINMAC_AMBIENT"] == nil && baseline.flags["WINMAC_METAL_GPU_TIMES"] == nil)
    precondition(second.flags["WINMAC_METALFX_FG"] == "0" && second.flags["WINMAC_AMBIENT_FLOOR"] == nil)
    for trial in [baseline,second] {
        precondition(Profile.restored(trial.flags,name:"Test")?.flags == trial.flags)
    }
    for mode in RayMode.allCases {
        var copy=baseline
        copy.rays=mode
        let decoded=try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(copy))
        precondition(decoded.rayMode==mode && Profile.restored(decoded.flags,name:"Check")?.rayMode==mode)
        precondition(command(decoded.flags,"test",script).environment?["RAYS"]==mode.rawValue)
        var expected:Set<String> = mode == .compute ? [] : ["RAYS"]
        if mode != .compute { expected.formUnion(["WINMAC_METAL_RT_OVERLAP","WINMAC_RAY_EMPTY_PROGRAMS"]) }
        precondition(Set(changedSettings(baseline.flags,copy.flags)) == expected)
    }
    var fsr = baseline
    fsr.generation=true
    fsr.scaler="fsr4"
    fsr.resolution="Native"
    precondition(fsr.flags["WINMAC_FSR4"]=="1" && fsr.flags["BRIDGE_DIR"]==nil)
    precondition(fsr.flags["WINMAC_METALFX_FG"]=="1" && fsr.flags["WINMAC_FIDELITYFX_METALFX"]=="temporal")
    precondition(Profile.restored(fsr.flags,name:"FSR")?.useFSR == true)
    var scene=fsr
    precondition(scene.flags["WINMAC_TITLE_SET"]==nil)
    for field in SceneSetting.all {
        for level in field.choices {
            scene.sceneLevels=[field.id:level]
            precondition(scene.flags["WINMAC_TITLE_SET"]==field.id+"="+level)
            precondition(Profile.restored(scene.flags,name:"Scene")?.sceneLevels==scene.sceneLevels)
        }
    }
    scene.sceneLevels=["bvh_quality":"2","tree_quality":"1"]
    scene.gameXML=["grassLod":"1.000000"]
    precondition(command(scene.flags,"test",root).environment?["WINMAC_TITLE_SET"]=="bvh_quality=2,tree_quality=1,grass_lod=1.000000")
    scene.gameXML=["globalIlluminationQuality":"High","volumetricsLightingQuality":"Medium"]
    precondition(command(scene.flags,"test",root).environment?["WINMAC_TITLE_SET"]=="bvh_quality=2,tree_quality=1,global_illumination_quality=2,volumetrics_lighting_quality=1")
    precondition(SceneSetting.decode("bvh_quality=3")==nil && SceneSetting.decode("bvh_quality=2,bvh_quality=1")==nil)
    var clampTest=fsr
    clampTest.trials=["METALFX_TEMPORAL_CLAMP"]
    precondition(clampTest.flags["WINMAC_METALFX_TEMPORAL_CLAMP"]=="1")
    precondition(Profile.restored(clampTest.flags,name:"Clamp")?.flags==clampTest.flags)
    var originalScene=fsr
    originalScene.sceneLevels=["local_shadow_quality":"1"]
    let enhanced=originalScene.sceneryCopy
    precondition(originalScene.sceneLevels==["local_shadow_quality":"1"])
    precondition(enhanced.sceneLevels?["local_shadow_quality"]=="1")
    precondition(enhanced.sceneryCopy.flags==enhanced.flags)
    precondition(enhanced.flags["WINMAC_CONSOLE"]=="series-s")
    precondition(changedSettings(originalScene.flags,enhanced.flags).count==1)
    precondition(Profile.restored(enhanced.flags,name:"S+")?.flags==enhanced.flags)
    for (key,level) in Profile.enhancedScenery {
        precondition(enhanced.flags["WINMAC_TITLE_SET"]?.split(separator:",").contains(Substring(key+"="+level)) == true)
    }
    var qhd=fsr
    qhd.resolution="2560x1440"
    qhd.nativeHDR=true
    qhd.fixedWindow=true
    precondition(qhd.flags["WINMAC_UPSCALER"]=="metalfx" && qhd.flags["WINMAC_FSR4"]=="1")
    precondition(qhd.flags["WINMAC_RENDER_SIZE"]=="1120x630" && qhd.flags["WINMAC_OUTPUT"]=="2560x1440")
    precondition(qhd.flags["WINMAC_WINDOW_SIZE"]=="2560x1440" && qhd.flags["WINMAC_HDR"]=="1")
    precondition(Profile.restored(qhd.flags,name:"QHD")?.flags==qhd.flags)
    for size in Profile.qhdSizes {
        qhd.exactBase=size
        precondition(qhd.flags["WINMAC_RENDER_SIZE"]==size && qhd.flags["WINMAC_METALFX_FG"]=="1")
        precondition(Profile.restored(qhd.flags,name:"QHD")?.flags==qhd.flags)
    }
    qhd.evenFrames=true
    precondition(qhd.flags["WINMAC_FG_EVEN"]=="1" && qhd.flags["WINMAC_METALFX_FG_SPACING"]=="0")
    precondition(!qhd.inherited.contains(.spacing) && Profile.restored(qhd.flags,name:"Paced")?.flags==qhd.flags)
    qhd.exactBase="1920x1080"
    precondition(qhd.exact=="1120x630")
    fsr.resolution="1280x720"
    precondition(fsr.flags["WINMAC_FSR4"]==nil && fsr.flags["BRIDGE_DIR"]=="launcher-metal")
    var unknown=baseline.flags
    unknown["RAYS"]="unknown"
    precondition(Profile.restored(unknown,name:"Test")==nil)
    var invalid=baseline.flags
    invalid["WINMAC_OUTPUT"]="unknown"
    precondition(Profile.restored(invalid,name:"Test")==nil)
    invalid=baseline.flags
    invalid["OTHER"]="1"
    precondition(Profile.restored(invalid,name:"Test")==nil)
    var scaled=baseline
    var legacy=baseline.flags
    legacy.removeValue(forKey:"WINMAC_UPSCALER_MODE")
    precondition(Profile.restored(legacy,name:"Old")?.scaleMode == "quality")
    scaled.renderMode="50%"
    precondition(scaled.baseSize=="960 × 544" && Profile.restored(scaled.flags,name:"Half")?.scaleMode=="50%")
    scaled.panelLights=true
    scaled.renderMode="balanced"
    precondition(scaled.flags["WINMAC_PANEL_LIGHTS"] == nil)
    precondition(scaled.baseSize=="1120 × 624")
    scaled.resolution="1664x936"
    precondition(scaled.baseSize=="960 × 544")
    scaled.resolution="1280x720"
    precondition(scaled.baseSize=="736 × 416")
    scaled.renderMode="quality"
    precondition(scaled.flags["WINMAC_PANEL_LIGHTS"] == nil)
    scaled.renderMode="62%"
    precondition(scaled.baseSize=="800 × 448" && Profile.restored(scaled.flags,name:"Scaled")?.scaleMode=="62%")
    var wire=baseline
    wire.fastWireCheck=true
    precondition(wire.flags == baseline.flags)
    wire.fineWires=true
    precondition(wire.flags["WINMAC_WIRE_OVERLAY"]=="1" && Profile.restored(wire.flags,name:"Check")?.flags==wire.flags)
    wire.resetPictureOptions()
    precondition(wire.flags==baseline.flags && wire.fastWireCheck==nil)
    var faster = baseline
    faster.bounds = false
    precondition(changedSettings(baseline.flags,faster.flags) == ["WINMAC_METAL_BOUNDS"])
    precondition(Profile.restored(faster.flags,name:"Fast")?.flags == faster.flags)
    precondition(command(faster.flags,"test",script).environment?["WINMAC_METAL_BOUNDS"]=="0")
    precondition(flagValue("WINMAC_METAL_BOUNDS","0")=="Off")
    var memory = baseline
    for (control,key) in [(\Profile.parallelMips,"WINMAC_MIP_BANDS")] {
        memory[keyPath:control] = true
        precondition(memory.flags == baseline.flags.merging([key:"1"]) { _,v in v })
        precondition(command(memory.flags,"test",script).environment?[key]=="1")
        precondition(Profile.restored(memory.flags,name:"Memory")?[keyPath:control] == true)
        memory[keyPath:control] = false
        precondition(memory.flags == baseline.flags)
    }
    memory.highMemory = true
    precondition(command(memory.flags,"test",script).environment?["WINMAC_METAL_BUDGET_GB"]=="14")
    precondition(Profile.restored(memory.flags,name:"High")?.highMemory == true)
    memory.highMemory = false
    precondition(memory.flags == baseline.flags && memory.flags["WINMAC_METAL_BUDGET_GB"] == nil)
    var detail = baseline
    detail.sharpen = true
    precondition(detail.flags["WINMAC_METALFX_SHARPNESS"]=="0.55" && detail.flags["WINMAC_METAL_TILE_AF"]==nil)
    detail.tiledAF = true
    precondition(Profile.restored(detail.flags,name:"Both")?.flags == detail.flags)
    detail.scaler="bilinear"
    precondition(detail.flags["WINMAC_METALFX_SHARPNESS"]==nil && detail.flags["WINMAC_METAL_TILE_AF"]=="4")
    detail.scaler="temporal"
    detail.resetPictureOptions()
    precondition(detail.flags == baseline.flags)
    var pad = baseline
    pad.nativePad = true
    precondition(pad.flags["WINMAC_DUALSENSE"] == "1" && pad.flags["WINMAC_DUALSENSE_AUDIO"] == "0")
    precondition(pad.flags["WINMAC_PAD_RUMBLE"] == "0" && pad.flags["WINMAC_PAD_SYMBOLS"] == nil)
    pad.nativePad = false
    precondition(pad.flags == baseline.flags)
    pad.fastPad = true
    precondition(pad.flags["WINMAC_FAST_PAD"] == "1")
    precondition(Profile.restored(pad.flags,name:"Fast")?.flags == pad.flags)
    pad.fastPad = false
    precondition(pad.flags == baseline.flags)
    pad.psPrompts = true
    let savedPad = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(pad))
    precondition(savedPad.flags["WINMAC_PAD_SYMBOLS"] == "1")
    let psEnv = command(pad.flags,"test",script).environment!
    precondition(psEnv["WINMAC_PROMPTS"] == "playstation" && psEnv["WINMAC_PAD_SYMBOLS"] == nil)
    precondition(command(baseline.flags,"test",script).environment?["WINMAC_PROMPTS"] == "xbox")
    var full=pad
    full.fineWires=true
    full.panelLights=true
    full.pulseFill=true
    full.temporalDetail=true
    full.resolution="1664x936"
    full.timings=true
    full.sampled=true
    precondition(Profile.restored(full.flags,name:"Test")?.flags == full.flags)
    pad.psPrompts = false
    precondition(pad.flags == baseline.flags && pad.flags["WINMAC_PAD_SYMBOLS"] == nil)
    var vision = baseline
    vision.wireGaps = true
    precondition(baseline.flags["WINMAC_METAL_WIRE_GAPS"] == nil && vision.flags["WINMAC_WIRE_OVERLAY"] == "1" && vision.flags["WINMAC_METAL_WIRE_GAPS"] == nil)
    let old = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(baseline))
    precondition(old.wireGaps == nil && old.steadyFill == nil)
    precondition(old.flags["WINMAC_METAL_ASPECT"] == "fit" && old.flags["WINMAC_METALFX_CLEAN"] == nil)
    precondition(old.flags["WINMAC_WINDOW_SIZE"] == nil)
    vision.fixedWindow = true
    precondition(vision.flags["WINMAC_WINDOW_SIZE"] == "1920x1080")
    vision.fixedWindow = false
    precondition(vision.flags["WINMAC_WINDOW_SIZE"] == nil)
    vision.fit = false
    vision.presentation = "linear"
    vision.clean = true
    vision.guardFill = true
    precondition(vision.flags["WINMAC_METAL_ASPECT"] == "stretch" && vision.flags["WINMAC_METAL_PRESENT_FILTER"] == "linear")
    precondition(vision.flags["WINMAC_METALFX_CLEAN"] == "1" && vision.flags["WINMAC_AMBIENT_GUARD"] == nil)
    vision.scaler = "bilinear"
    precondition(vision.flags["WINMAC_METALFX_CLEAN"] == nil)
    vision.steadyFill = true
    precondition(vision.flags["WINMAC_AMBIENT_LEFT"] == nil)
    vision.fill = true
    vision.resolution = "1664x936"
    precondition(vision.baseSize == "1109 × 624" && vision.flags["WINMAC_OUTPUT"] == "1664x936")
    precondition(second.flags["WINMAC_AMBIENT_GUARD"] == nil)
    precondition(old.windowFilter == "linear" && old.flags["WINMAC_METAL_PRESENT_FILTER"] == "linear")
    var custom = second
    custom.steadyFill = false
    custom.guardFill = true
    custom.presentation = "nearest"
    precondition(custom.flags["WINMAC_AMBIENT_GUARD"] == nil)
    precondition(custom.flags["WINMAC_METAL_PRESENT_FILTER"] == "nearest")
    custom.presentation = "metalfx"
    precondition(custom.flags["WINMAC_METAL_PRESENT_FILTER"] == "metalfx")
    var trial = baseline
    trial.fineWires = true
    trial.temporalDetail = true
    precondition(trial.flags["WINMAC_WIRE_OVERLAY"] == "1" && trial.flags["WINMAC_TEMPORAL_DETAIL"] == "1")
    trial.scaler = "spatial"
    precondition(trial.flags["WINMAC_TEMPORAL_DETAIL"] == nil)
    trial.scaler = "temporal"
    trial.fixedWindow = true
    for (mode, base) in [("Native","1280 × 720"), ("1664x936","1109 × 624"), ("1280x720","853 × 480")] {
        trial.resolution = mode
        precondition(trial.baseSize == base && trial.flags["WINMAC_WINDOW_SIZE"] == "1920x1080")
        precondition(trial.flags["WINMAC_OUTPUT"] == (mode == "Native" ? nil : mode))
    }
    let restored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(trial))
    precondition(restored.flags == trial.flags)
    var defaults = trial
    defaults.wireGaps = true
    defaults.clean = true
    defaults.generation = true
    defaults.presentation = "metalfx"
    defaults.resetPictureOptions()
    precondition(defaults.flags["WINMAC_METAL_PRESENT_FILTER"] == "linear")
    precondition(defaults.flags["WINMAC_OUTPUT"] == "1280x720" && defaults.flags["WINMAC_METALFX_FG"] == "1")
    for key in ["WINMAC_PANEL_LIGHTS","WINMAC_TEMPORAL_DETAIL","WINMAC_WINDOW_SIZE","WINMAC_METALFX_CLEAN","WINMAC_METAL_WIRE_GAPS","WINMAC_AMBIENT","WINMAC_AMBIENT_GUARD","WINMAC_AMBIENT_LOCAL"] {
        precondition(defaults.flags[key] == nil)
    }
    var sparse = second
    sparse.sampled = true
    precondition(sparse.flags["WINMAC_METAL_GPU_SAMPLE"] == "8" && second.flags["WINMAC_METAL_GPU_SAMPLE"] == nil)
    sparse.timings = false
    precondition(sparse.flags["WINMAC_METAL_GPU_SAMPLE"] == nil && sparse.flags["WINMAC_METAL_GPU_TIMES"] == nil)
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let baseXML="<rage__fwSystemSettingsCollection>\r\n  <graphics>\r\n    <versionMajor value=\"6\" />\r\n  </graphics>\r\n  <advancedGraphics>\r\n    <versionMajor value=\"6\" />\r\n  </advancedGraphics>\r\n</rage__fwSystemSettingsCollection>"
    for field in GameField.fields where field.tier {
        for value in field.options {
            let changed=try GameXML.edit(baseXML,[field.id:value])
            let check=try GameXML.read(changed)
            precondition(check[field.id]==value && changed.contains("<"+field.id+">"+value+"</"+field.id+">\r\n  </"+field.section+">"))
            let again=try GameXML.edit(changed,[field.id:"High"])
            precondition(again.components(separatedBy:"<"+field.id+">").count==2)
            var profile=baseline
            profile.gameXML=[field.id:value]
            precondition(command(profile.flags,"test",script).environment?[field.flag]==value)
            precondition(Profile.restored(profile.flags,name:"Test")?.gameXML==profile.gameXML)
        }
    }
    let fixture="<rage__fwSystemSettingsCollection><advancedGraphics><versionMajor value=\"6\" /><grassLod value=\"0.800000\" /></advancedGraphics></rage__fwSystemSettingsCollection>"
    let original=dir.appendingPathComponent("settings.xml")
    try fixture.write(to:original,atomically:true,encoding:.utf8)
    var xmlProfile=baseline
    xmlProfile.gameXML=["grassLod":"1.000000"]
    let copy=try GameXML.stage(xmlProfile.gameXML!,in:dir)!
    let saved=try String(contentsOf:original,encoding:.utf8)
    let edited=try String(contentsOf:copy,encoding:.utf8)
    precondition(saved==fixture && edited==fixture.replacingOccurrences(of:"0.800000",with:"1.000000"))
    precondition((try? GameXML.edit(fixture,["grassLod":"7"]))==nil)
    precondition((try? GameXML.edit(fixture,["vehicleHDCount":"2"]))==nil)
    precondition(Profile.restored(xmlProfile.flags,name:"Test")?.gameXML==xmlProfile.gameXML)
    xmlProfile.gameXML=["motionBlur":"false"]
    xmlProfile.setConsoleFields(seriesX:false)
    precondition(xmlProfile.gameXML==["motionBlur":"false","grassLod":"0.800000","manualMipBias":"-1.500000","decorationResolutionShift":"1","vehicleHDCount":"0","shadowAlphaTintedShadows":"false"])
    xmlProfile.setConsoleFields(seriesX:true)
    precondition(xmlProfile.gameXML==["motionBlur":"false","grassLod":"1.000000","manualMipBias":"0.000000","decorationResolutionShift":"0","vehicleHDCount":"2","shadowAlphaTintedShadows":"true"])
    precondition(xmlProfile.flags["WINMAC_CONSOLE"]=="series-s")
    let groups:[TrialSection]=[.pad,.colour,.memory,.audio]
    precondition(groups.flatMap{$0.items.map{$0.id}}.sorted()==Trial.all.map{$0.id}.sorted())
    var allTrials=baseline
    allTrials.nativePad=true
    allTrials.trials=Set(Trial.all.map{$0.id})
    for trial in Trial.all { precondition(allTrials.flags[trial.flag]==trial.value) }
    precondition(Profile.restored(allTrials.flags,name:"Trials")?.flags==allTrials.flags)
    let roundTrip=try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(allTrials))
    precondition(roundTrip.flags==allTrials.flags)
    allTrials.trials?.remove("DUALSENSE_NOTCH")
    precondition(allTrials.flags["WINMAC_DUALSENSE_EARLY_BRAKE"]==nil)
    allTrials.nativePad=false
    precondition(!allTrials.flags.keys.contains(where:{$0.hasPrefix("WINMAC_DUALSENSE")}))
    var textureTest=Profile(name:"Textures")
    let ordinary=textureTest.flags
    textureTest.highTextures=true
    precondition(textureTest.flags==ordinary.merging(["WINMAC_HIGH_TEXTURES":"1"],uniquingKeysWith:{_,v in v}))
    precondition(Profile.restored(textureTest.flags,name:"High")?.highTextures==true)
    textureTest.fineTextures=true
    precondition(textureTest.flags["BRIDGE_DIR"]=="launcher-metal" && textureTest.flags["WINMAC_FINE_TEXTURES"]=="1")
    precondition(Profile.restored(textureTest.flags,name:"Fine")?.fineTextures==true)
    textureTest.scaler="fsr4"
    textureTest.resolution="Native"
    precondition(textureTest.flags["WINMAC_FSR4"]=="1" && textureTest.flags["BRIDGE_DIR"]==nil && textureTest.flags["WINMAC_FINE_TEXTURES"]=="1")
    precondition(Profile.restored(textureTest.flags,name:"FineFSR")?.fineTextures==true)
    textureTest.armWine=true
    for scaler in ["temporal","fsr4"] {
        textureTest.scaler=scaler
        let flags=textureTest.flags
        precondition(flags["BRIDGE_DIR"]==nil && flags["WINMAC_WINE_ARM64"]=="1")
        precondition((flags["WINMAC_FSR4"]=="1") == (scaler=="fsr4"))
        precondition(Profile.restored(flags,name:"Native")?.flags==flags)
    }
    let session=try GameXML.stage([:],in:dir,highTextures:true)!
    let textureCopy=try String(contentsOf:session,encoding:.utf8)
    precondition(textureCopy==fixture)
    let combinedInput=baseXML.replacingOccurrences(of:"  </graphics>",with:"    <hdr value=\"false\" />\r\n  </graphics>")
    try combinedInput.write(to:original,atomically:true,encoding:.utf8)
    let requests=Dictionary(uniqueKeysWithValues:GameField.fields.filter{$0.tier}.map{($0.id,"High")})
    let staged=try GameXML.stage(requests,in:dir,hdr:true,highTextures:true)!
    let stagedText=try String(contentsOf:staged,encoding:.utf8)
    let decoded=try GameXML.read(stagedText)
    precondition(requests.count==3 && requests.allSatisfy { decoded[$0.key]==$0.value })
    precondition(stagedText.contains("<hdr value=\"true\"") && (try? String(contentsOf:original,encoding:.utf8))==combinedInput)
    try fixture.write(to:original,atomically:true,encoding:.utf8)
    var hdrTest=Profile(name:"HDR")
    hdrTest.xdr=true
    hdrTest.nativeHDR=true
    precondition(hdrTest.flags["WINMAC_HDR"]=="1" && hdrTest.flags["WINMAC_XDR"]==nil)
    precondition(Profile.restored(hdrTest.flags,name:"HDR")?.hdrActive == true)
    hdrTest.generation=true
    hdrTest.metal4=true
    hdrTest.inlineFX=true
    hdrTest.projectFrames=true
    for scaler in ["temporal","fsr4"] {
        hdrTest.scaler=scaler
        hdrTest.fsrMetal4FG=true
        let combined=hdrTest.flags
        precondition(combined["WINMAC_HDR"]=="1" && combined["WINMAC_METALFX_FG"]=="1")
        precondition(combined["WINMAC_METALFX_FG_PROJECT"]=="0" && combined["WINMAC_MTL4_FX"]==(scaler=="fsr4" ? nil : "0"))
        precondition(Profile.restored(combined,name:"HDR FG")?.hdrActive == true)
    }
    hdrTest.presentation="metalfx"
    precondition(hdrTest.flags["WINMAC_HDR"]==nil)
    let hdrFixture=fixture.replacingOccurrences(of:"</rage__fwSystemSettingsCollection>",with:#"<hdr value="false" /></rage__fwSystemSettingsCollection>"#)
    try hdrFixture.write(to:original,atomically:true,encoding:.utf8)
    let hdrCopy=try GameXML.stage([:],in:dir,hdr:true)!
    let hdrText=try String(contentsOf:hdrCopy,encoding:.utf8)
    let unchanged=try String(contentsOf:original,encoding:.utf8)
    precondition(hdrText.contains(#"<hdr value="true""#) && unchanged==hdrFixture)
    let sample = dir.appendingPathComponent("score.log")
    try (1...7).map { "metal frame summary fps=\($0) gpu_ms=\($0)" }.joined(separator:"\n").write(to:sample,atomically:true,encoding:.utf8)
    precondition(score(sample)?.contains("4.5 FPS") == true)
    var geometry=Profile(name:"Geometry")
    for mode in RayMode.allCases {
        geometry.rays=mode
        var testProfile = geometry
        for enabled in [false,true,false] {
            if enabled || testProfile.optimiseRadiance != nil { testProfile.optimiseRadiance = enabled }
            let value:String? = mode == .compute ? nil : (enabled ? Profile.radianceProgram : "")
            precondition(command(testProfile.flags,"test",script).environment?["WINMAC_RAY_EMPTY_PROGRAMS"] == value)
            precondition(Profile.restored(testProfile.flags,name:"Cache")?.flags == testProfile.flags)
        }
        precondition(geometry.flags["WINMAC_METAL_RT_OVERLAP"] == (mode == .compute ? nil : (mode == .hardware ? "1" : "0")))
    }
    geometry.rays = .hardware
    geometry.overlapRT=false
    let optedOut = try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(geometry))
    precondition(optedOut.flags["WINMAC_METAL_RT_OVERLAP"]=="0")
    var legacyGeometry=optedOut.flags
    legacyGeometry.removeValue(forKey:"WINMAC_RAY_EMPTY_PROGRAMS")
    legacyGeometry.removeValue(forKey:"WINMAC_METAL_RT_OVERLAP")
    precondition(Profile.restored(legacyGeometry,name:"Legacy")?.flags == optedOut.flags)
    precondition(Profile.restored(optedOut.flags,name:"Old run")?.overlapRT == false)
    geometry.overlapRT=true
    for mode in RayMode.allCases {
        geometry.rays=mode
        precondition(geometry.flags["WINMAC_METAL_RT_OVERLAP"] == (mode == .compute ? nil : "1"))
        precondition(Profile.restored(geometry.flags,name:"Copy")?.flags==geometry.flags)
    }
    var gpu=Profile(name:"GPU")
    gpu.rays = .hardware; gpu.renderMode="balanced"; gpu.metal4=true; gpu.inlineFX=true
    gpu.translateRT=true; gpu.streamStore=true; gpu.virtualUI=true; gpu.budgetMode="adaptive"
    gpu.generation=true; gpu.cutGuard=true
    precondition(gpu.flags["WINMAC_METALFX_FG_PROJECT"]=="0" && gpu.flags["WINMAC_FG_CUT_GUARD"]==nil)
    precondition(command(gpu.flags,"test",script).environment?["WINMAC_LOG"]?.contains("frame_budget=info")==true)
    precondition(command(gpu.flags,"test",script).environment?["WINMAC_METALFX_PREWARM"]=="0")
    precondition(command(baseline.flags,"test",script).environment?["WINMAC_METALFX_PREWARM"]==nil)
    precondition(gpu.flags["WINMAC_FRAME_BUDGET"]=="adaptive" && gpu.flags["WINMAC_SHADER_REPLACE"]=="0")
    precondition(gpu.flags["WINMAC_MTL4_FX"]=="1" && gpu.flags["WINMAC_OUTPUT"]=="1920x1080")
    precondition(Profile.restored(gpu.flags,name:"check")?.flags==gpu.flags)
    for out in ["Native","1728x1080","1664x936","1280x720"] {
        gpu.resolution=out
        for size in gpu.exactChoices {
            gpu.exactBase=size
            precondition(gpu.flags["WINMAC_RENDER_SIZE"]==size && gpu.budget=="observe")
            precondition(Profile.restored(gpu.flags,name:"check")?.flags==gpu.flags)
        }
    }
    gpu.rays = .hybrid; gpu.resolution="Native"; gpu.scaler="fsr4"
    precondition(gpu.flags["WINMAC_SHADER_REPLACE"]==nil && !gpu.useMetal4)
    let fsrDefaults=command(gpu.flags,"test.exe",root).environment
    precondition(fsrDefaults?["WINMAC_METAL4_CMD"]=="0" && fsrDefaults?["WINMAC_MTL4_FX"]=="0")
    gpu.fsrQueueOverride=true
    gpu.generation=true
    gpu.fsrMetal4FG=true
    gpu.evenFrames=true
    gpu.cutGuard=true
    let fastFSR=gpu.flags
    precondition(!gpu.sameQueue && fastFSR["WINMAC_FSR4_MODE"]=="lite")
    precondition(fastFSR["WINMAC_METALFX_FG"]=="1" && fastFSR["WINMAC_MTL4_FX"]==nil)
    precondition(Profile.restored(fastFSR,name:"FSR")?.flags==fastFSR)
    gpu.fsrInlineCommands=true
    let inline=gpu.flags
    precondition(inline["WINMAC_METAL4_CMD"]=="1" && inline["WINMAC_MTL4_FX"]=="0" && inline["WINMAC_FSR4_MTL4_INLINE"]=="1")
    precondition(Profile.restored(inline,name:"Inline")?.flags==inline)
    gpu.fsrInlineCommands=false
    let disabledQueue = command(gpu.flags,"test.exe",root).environment
    precondition(disabledQueue?["WINMAC_METAL4_CMD"]=="0" && disabledQueue?["WINMAC_MTL4_FX"]=="0")
    precondition(gpu.flags["WINMAC_MTL4_FX"]==nil)
    gpu.scaler="temporal"
    precondition(gpu.useMetal4)
    var lab=Profile(name:"Eight")
    let experimental=["WINMAC_SUBRENDER_LPT":"dynamic","WINMAC_LIGHTING_SPLIT":"1","WINMAC_METAL_F16_RNE":"1","WINMAC_WEATHER_FIX":"1","WINMAC_RAIN_FIX":"1","WINMAC_HITCH_MS":"60","WINMAC_METALFX_AUTO_EXPOSURE":"0","WINMAC_ULTRAWIDE":"1"]
    precondition(experimental.keys.allSatisfy { lab.flags[$0]==nil })
    lab.dynamicCPU=true; lab.splitLights=true; lab.nativeFP16=true; lab.weatherFix=true; lab.rainFix=true
    lab.autoExposure=false; lab.hitchLog=true; lab.fixedWindow=true; lab.resolution="1728x1080"; lab.renderMode="balanced"
    precondition(lab.baseSize=="1008 × 624" && lab.flags["WINMAC_WINDOW_SIZE"]=="1728x1080")
    precondition(experimental.allSatisfy { lab.flags[$0.key]==$0.value })
    precondition(Profile.restored(lab.flags,name:"Restored")?.flags==lab.flags)
    let savedLab=try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(lab))
    precondition(savedLab.flags==lab.flags)
    lab.scaler="spatial"
    precondition(lab.flags["WINMAC_METALFX_AUTO_EXPOSURE"]==nil)
    var prior=Profile(name:"Prior")
    prior.gameXML=["motionBlur":"true","motionBlurScale":"1.000000","grassLod":"0.800000"]
    prior.evenFrames=true
    precondition(prior.inherited == [.spacing])
    prior.clear(.spacing)
    precondition(prior.activeXML == ["grassLod":"0.800000"] && prior.evenFrames == nil)
    precondition(prior.flags["WINMAC_XML_motionBlur"]==nil)
    prior.trials=["METAL_TEX_VIEW_LEVELS"]
    precondition(prior.flags["WINMAC_METAL_TEX_VIEW_LEVELS"]==nil)
    var motion=Profile(name:"Motion")
    motion.sharpen=true;motion.adaptiveSharp=true;motion.temporalDetail=true
    motion.sceneryFix=true
    motion.projectFrames=false
    motion.evenFrames=true
    precondition(motion.flags["WINMAC_FG_EVEN"]==nil)
    motion.xdr=true;motion.cutGuard=true;motion.generation=true
    precondition(motion.flags["WINMAC_TEMPORAL_DETAIL"]=="2" && motion.flags["WINMAC_FG_CUT_GUARD"]=="1")
    precondition(Profile.restored(motion.flags,name:"Copy")?.flags==motion.flags)
    precondition(motion.flags["WINMAC_FG_EVEN"]=="1")
    precondition(motion.flags["WINMAC_METALFX_FG_SPACING"]=="0" && motion.flags["WINMAC_METALFX_FG_PROJECT"]=="0")
    precondition(motion.flags["WINMAC_WAIT_FOR_CULL"]=="1")
    motion.scaler="bilinear"
    precondition(motion.flags["WINMAC_FG_EVEN"]==nil)
    motion.scaler="temporal"
    motion.resetPictureOptions()
    precondition(motion.flags["WINMAC_FG_EVEN"]==nil)
    precondition(motion.flags["WINMAC_XDR"]==nil && motion.flags["WINMAC_FG_CUT_GUARD"]==nil)
    let row=" gpu_ms=40 pipelines=[1, 2] gpu_errors=0 skipped=0\n"
    let test="metal frame budget p95_us=36000 p99_us=41500 over_40ms=2\nlab_queue 2 4 0\nmetal frame summary fps=8"+row+"lab_queue 0 6 21\nmetal frame summary fps=22"+row
    try test.write(to:sample,atomically:true,encoding:.utf8)
    precondition(metrics(sample)?.frameReport?.contains("2 over 40 ms")==true)
    precondition(metrics(sample)?.warm==22 && metrics(sample)?.queue?.ready==true)
    let colored = dir.appendingPathComponent("color.log")
    try "Profile  Test\nfile.exe\nWINMAC_METALFX_FG=1\n\nmetal frame summary \u{1b}[3mfps\u{1b}[0m=\u{1b}[0m19.10 gpu_ms=50.4".write(to:colored,atomically:true,encoding:.utf8)
    let snap=Snapshot(colored)
    precondition(snap.result?.fps == 19.1 && snap.result?.gpu == 50.4 && snap.name == "Test")
    precondition(snap.changes(from:Snapshot(sample)) == ["WINMAC_METALFX_FG"])
    precondition(baseline.activeTests.isEmpty && trial.activeTests.contains("Temporal detail"))
    let mock = dir.appendingPathComponent("test.sh")
    try """
    #!/bin/bash
    [[ $# == 1 && "$1" == 'a file.exe' && $RAYS == compute && $WINMAC_CONSOLE == series-s && -z $WINMAC_AMBIENT && $WINMAC_METAL_GPU_TIMES == 1 && -z $WINMAC_METAL_RT ]]
    """.write(to:mock,atomically:true,encoding:.utf8)
    try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:mock.path)
    let task = command(second.flags,"a file.exe",mock)
    try task.run()
    task.waitUntilExit()
    precondition(task.terminationStatus == 0)
    if let file=ProcessInfo.processInfo.environment["LAB_CHECK_PROFILES"] {
        let original=try JSONDecoder().decode(Config.self,from:Data(contentsOf:URL(fileURLWithPath:file)))
        let saved=try JSONDecoder().decode(Config.self,from:JSONEncoder().encode(original))
        precondition(saved.profiles.map(\.id)==original.profiles.map(\.id) && saved.index==original.index)
        precondition(saved.profiles.map(\.flags)==original.profiles.map(\.flags))
        print("Saved profiles verified", saved.profiles.count)
    }
    print("Launch checks passed",issue(Config().exe) ?? "Ready")
}
@main struct Lab:App {
    init(){
        if CommandLine.arguments.contains("--check") { try! check(); exit(0) }
        if GameXML.shared, let error = SavesFolder.run(root: root, ["prepare"], environment: ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("WINMAC_") && !$0.key.hasPrefix("WINE") }) {
            let alert = NSAlert()
            alert.messageText = "Could not prepare shared saves"
            alert.informativeText = error
            alert.runModal()
            exit(1)
        }
    }
    var body:some Scene {
        Window("WinMac Lab",id:"launcher") { Dashboard() }
            .defaultSize(width:1000,height:775)
            .windowResizability(.contentMinSize)
    }
}
SWIFT
sed -n '/^private struct BindingEditor:/,$p' tools/macos/launcher/Controls.swift |
    sed 's/@State /@LabState /g;/let settings: Settings/d;s/settings.process(root: root).environment ?? \[\:\]/[:]/' >> target/launcher/Lab.swift
swiftc -parse-as-library -target arm64-apple-macos15.0 tools/macos/launcher/Bindings.swift tools/macos/launcher/LabSunset.swift target/launcher/Lab.swift -o target/launcher/WinMacLab
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
art="$HOME/Library/Application Support/WinMac Lab/Artwork/Sunset.jpg"
if [[ -f "$art" ]]; then cp "$art" "$app/Contents/Resources/Sunset.jpg"; fi
cover="$HOME/Library/Application Support/WinMac Lab/Artwork/Cover.jpg"
if [[ -f "$cover" ]]; then cp "$cover" "$app/Contents/Resources/Cover.jpg"; fi
cp target/launcher/WinMacLab "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>WinMacLab</string>
<key>CFBundleIdentifier</key><string>local.winmac.lab</string>
<key>CFBundleName</key><string>WinMac Lab</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>55</string>
<key>CFBundleShortVersionString</key><string>1.25.3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -insert Checkout -string "$PWD" "$app/Contents/Info.plist"
if [[ ! -f target/launcher-metal/x86_64-unix/winmac_metal.so || tools/macos/metal-bridge.sh -nt target/launcher-metal/x86_64-unix/winmac_metal.so || tools/metal/bridge/layer-hud.h -nt target/launcher-metal/x86_64-unix/winmac_metal.so || tools/metal/bridge/ambient-source.h -nt target/launcher-metal/x86_64-unix/winmac_metal.so ]]; then
  sh tools/macos/metal-bridge.sh target/launcher-metal /opt/homebrew/bin/x86_64-w64-mingw32-gcc
fi
cat > target/launcher/Icon.swift <<'ENDICON'
import AppKit
let dir = "target/launcher/Lab.iconset"
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size*scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
        let factor = CGFloat(n)/1024
        NSGraphicsContext.current!.cgContext.scaleBy(x:factor,y:factor)
        let bg = NSBezierPath(roundedRect:NSRect(x:87,y:87,width:850,height:850),xRadius:192,yRadius:192)
        NSGradient(starting:NSColor(red:0.28,green:0.13,blue:0.38,alpha:1),ending:NSColor(red:0.04,green:0.04,blue:0.11,alpha:1))!.draw(in:bg,angle:-70)
        for i in 0...2 {
            let y = CGFloat(361+i*141)
            let shape = NSBezierPath()
            shape.move(to:NSPoint(x:220,y:y))
            shape.line(to:NSPoint(x:512,y:y-147))
            shape.line(to:NSPoint(x:804,y:y))
            if i == 2 { shape.line(to:NSPoint(x:512,y:y+147)) }
            shape.lineWidth = 52
            shape.lineJoinStyle = .round
            shape.lineCapStyle = .round
            [NSColor.systemPurple,NSColor(red:1,green:0.41,blue:0.68,alpha:1),NSColor(red:1,green:0.76,blue:0.52,alpha:1)][i].set()
            if i == 2 { shape.close(); shape.fill() }
            shape.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"\(dir)/icon_\(size)x\(size)\(suffix).png"))
    }
}
ENDICON
mkdir -p target/launcher/Lab.iconset
swift target/launcher/Icon.swift
iconutil -c icns target/launcher/Lab.iconset -o "$app/Contents/Resources/Lab.icns"
plutil -insert CFBundleIconFile -string Lab "$app/Contents/Info.plist"
codesign --force --sign - "$app"
WINMAC_METAL_RT=1 "$app/Contents/MacOS/WinMacLab" --check
