import Accelerate
import Metal
import Foundation
import QuartzCore

/// Each crease mask uses coordinates relative to its cloud.
struct CloudOpening {
    let x, y, angle, phase: CGFloat

    // A fallback pigment belongs to the painted opening, never to the diary's timestamp.
    let tone: Tone

    private init(_ column: Int, _ row: Int, _ angle: CGFloat, _ phase: CGFloat, _ tone: Tone) {
        x = CGFloat(column) / 552
        y = CGFloat(row) / 1196
        self.angle = angle
        self.phase = phase
        self.tone = tone
    }

    static let all: [CloudOpening] = [
        .init(405, 205, -0.630965, 5.634459, .dawn), .init(255, 363, -0.753002, 2.369267, .night),
        .init(252, 701, -2.295237, 2.478400, .noon), .init(362, 862, -1.060308, 2.327824, .night),
        .init(202, 1003, -0.394791, 1.041788, .dusk), .init(345, 1177, -0.146484, 2.918517, .dusk),
        .init(95, 1375, -1.575342, 3.530492, .dawn), .init(448, 1624, -1.237838, 5.305483, .night),
        .init(101, 1773, -0.556089, 2.459828, .dusk), .init(279, 2108, 2.221873, 3.225673, .night),
        .init(411, 2247, 0.488590, 3.304356, .night), .init(281, 2488, -0.141233, 1.086287, .dusk),
        .init(131, 2717, -0.428897, 0.967609, .night), .init(341, 3010, -2.424411, 2.713039, .dawn)
    ]

    static func height(_ index: Int) -> CGFloat {
        CGFloat(index / all.count) * DaylightMap.period + all[index % all.count].y
    }

    enum Tone {
        case dawn, noon, dusk, night

        init(hour: Int) {
            switch hour {
            case 5..<10: self = .dawn
            case 10..<15: self = .noon
            case 15..<19: self = .dusk
            default: self = .night
            }
        }

        var colors: (SIMD3<Float>, SIMD3<Float>) {
            switch self {
            case .dawn:  ([255,191,128], [255,240,207])
            case .noon:  ([255,216,140], [255,253,227])
            case .dusk:  ([252,176,109], [255,226,163])
            case .night: ([176,214,241], [251,253,255])
            }
        }
    }
}

/// The phone study has a matching atlas. A wide sky carries its own edges.
final class CloudLight: @unchecked Sendable {
    struct Opening {
        var center: SIMD4<Float>     // normalised screen position, tile, fade
        var contour: SIMD4<Float>    // phone tangent or wide fold offset, light drift, breathing
        var color: SIMD4<Float>      // first-line colour, touch
        var rim: SIMD4<Float>        // rim colour
        var scale: SIMD2<Float>      // signed world-to-material scales
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private static let program = SkyProgram<MTLRenderPipelineState>()
    private let pipeline: MTLRenderPipelineState
    private let openings: MTLTexture?

    var cost: Int { openings?.skyBytes ?? 0 }

    private static func atlas(on gpu: MTLDevice) -> MTLTexture? {
        guard let masks = Daylight.image("CloudOpenings.jpg"), let pixels = Daylight.decode(masks),
              let data = pixels.data, spreadLight(pixels) else { return nil }
        let atlas = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: pixels.width,
                                                            height: pixels.height, mipmapped: false)
        atlas.usage = .shaderRead
        atlas.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor: atlas) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, pixels.width, pixels.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: pixels.bytesPerRow)
        return texture
    }

    init?(largeScreen: Bool) {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else { return nil }
        if largeScreen {
            openings = nil
        } else {
            guard let masks = Self.atlas(on: gpu) else { return nil }
            openings = masks
        }
        device = gpu
        queue = commands
        do {
            pipeline = try Self.program.load(on: gpu) {
                let library = try gpu.makeLibrary(source: Self.source, options: nil)
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "cloudVertex")
                descriptor.fragmentFunction = library.makeFunction(name: "illuminate")
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                return try gpu.makeRenderPipelineState(descriptor: descriptor)
            }
        } catch {
            return nil
        }
    }

    // B follows the actual cloud edge. Diffuse that line once, before upload,
    // replacing the baked central highlight. No extra texture or per-frame blur.
    private static func spreadLight(_ pixels: CGContext) -> Bool {
        let w = pixels.width, h = pixels.height
        var rgba = vImage_Buffer(data: pixels.data, height: UInt(h), width: UInt(w), rowBytes: pixels.bytesPerRow)
        guard var ridge = try? vImage_Buffer(width: w, height: h, bitsPerPixel: 8) else { return false }
        defer { ridge.free() }
        guard var light = try? vImage_Buffer(width: w, height: h, bitsPerPixel: 8) else { return false }
        defer { light.free() }
        let edge = vImage_Flags(kvImageEdgeExtend)
        guard vImageExtractChannel_ARGB8888(&rgba, &ridge, 2, 0) == 0 else { return false }
        let gain = (0...255).map { UInt8(255 * smooth((CGFloat($0) - 64) / 108)) }
        // Feather only the finest edge first, preserving its faint branches.
        var buffer = rgba
        guard vImageTentConvolve_Planar8(&ridge, &light, nil, 0, 0, 3, 3, 0, edge) == 0,
              vImageOverwriteChannels_ARGB8888(&light, &buffer, &rgba, 2, 0) == 0 else { return false }
        guard vImageTableLookUp_Planar8(&ridge, &light, gain, 0) == 0 else { return false }
        // G and A carry the light in the cloud and the surrounding mist.
        for (size, channel): (UInt32, UInt8) in [(21, 4), (83, 1)] {
            var source = rgba
            guard vImageTentConvolve_Planar8(&light, &ridge, nil, 0, 0, size, size, 0, edge) == 0,
                  vImageOverwriteChannels_ARGB8888(&ridge, &source, &rgba, channel, 0) == 0 else { return false }
        }
        return true
    }

    static func light(_ frame: SkyFrame, map: DaylightMap, spot: SkySpot, power: CGFloat) -> Opening {
        let entry = frame.timeline.entries[spot.index]
        let bank = map.bank(entry.opening / 5)
        let slot = bank.slot(entry.opening % 5)
        let seam = CloudOpening.all[slot]
        let (tint, rim) = entry.cloudTone.colors
        let t = frame.time + 0.5
        let travel = 0.24 * sin(0.71 * t + seam.phase) * (1 - power)
        let drift = 0.5 + 0.5 * cos(0.64 * t + seam.phase) * (1 - power)
        // During a pinch the day is still travelling to the crease. Its glow
        // must travel with it, including when the gesture reverses.
        let projected = frame.projected(spot.index, theme: .cloudDream)
        let contour: SIMD2<Float>
        if frame.projection.expanded {
            let canvas = frame.projection.canvas
            contour = SIMD2(Float((projected.spot.center.x - spot.center.x) / (canvas.width * frame.scale)),
                            Float((projected.spot.center.y - spot.center.y) / (canvas.height * frame.scale)))
        } else {
            contour = SIMD2(Float(cos(seam.angle)), Float(sin(seam.angle)))
        }
        return Opening(center: SIMD4(Float(spot.center.x / frame.width), Float(spot.center.y / frame.height),
                                     Float(slot), Float(projected.fade)),
                       contour: SIMD4(contour.x, contour.y, Float(travel), Float(drift)),
                       color: SIMD4(tint / 255, Float(power)), rim: SIMD4(rim / 255, 0),
                       scale: SIMD2(Float(bank.sx), Float(bank.sy)))
    }

    func draw(_ frame: SkyFrame, field: SkyTexture, lights: [Opening], into output: MTLTexture) -> MTLCommandBuffer? {
        let center = frame.worldPoint(0.5, 0.5)
        guard let sky = field.gpu?.texture else { return nil }
        let offset = frame.worldScroll.truncatingRemainder(dividingBy: DaylightMap.period)
        var window = SIMD4(Float(1 / SkyArt.coverage), Float(1 / field.length), Float(field.start + frame.worldScroll),
                           openings == nil ? Float(SkyCanvas.wideAspect) : 0)
        var basis = frame.projection.inverse
        var camera = SIMD4(Float(center.x / frame.width), Float(center.y / frame.height),
                           Float(frame.scale), Float(offset))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        var count = UInt32(lights.count)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(sky, index: 0)
        encoder.setFragmentTexture(openings ?? sky, index: 1)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentBytes(&count, length: MemoryLayout<UInt32>.stride, index: 1)
        encoder.setFragmentBytes(&window, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
        encoder.setFragmentBytes(&basis, length: MemoryLayout<SIMD4<Float>>.stride, index: 4)
        if lights.isEmpty {
            var empty = Opening(center: .zero, contour: .zero, color: .zero, rim: .zero, scale: .zero)
            encoder.setFragmentBytes(&empty, length: MemoryLayout<Opening>.stride, index: 2)
        } else {
            lights.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return command
    }
}

@MainActor
final class CloudSurface {
    private let presentation: SkyMetal
    var layer: CAMetalLayer { presentation.layer }
    var backedUp: Bool { presentation.backedUp }
    private let gpu: CloudLight
    private var powers = [Int: CGFloat]()
    private var previous: CGFloat?

    init(_ gpu: CloudLight) {
        self.gpu = gpu
        presentation = SkyMetal(device: gpu.device, name: "sky.twilight")
    }

    func draw(_ frame: SkyFrame, field: SkyTexture, spots: [SkySpot]) -> Bool {
        guard frame.home > 0, let map = field.daylight?.map, layer.superlayer?.superlayer != nil else {
            layer.isHidden = true
            return frame.home == 0
        }
        let size = frame.surfaceSize(phoneWidth: 864)
        if layer.drawableSize != size { layer.drawableSize = size }
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.opacity = Float(frame.home * (1 - frame.lift * 0.86))
        let dt = max(0, frame.time - (previous ?? frame.time))
        previous = frame.time
        var next = [Int: CGFloat]()
        let lights = spots.map { spot in
            let touch = frame.touched == spot.index ? 1 : (frame.dragging ? 1 : 0.6) * frame.proximity(to: spot)
            let goal = max(touch, frame.dragging ? 0 : max(frame.innerLight, frame.reveal * 0.65))
            let start = powers[spot.index] ?? 0
            let power = frame.motion ? goal + (start - goal) * exp(-dt * (goal > start ? 17 : 6)) : goal
            next[spot.index] = power
            return CloudLight.light(frame, map: map, spot: spot, power: power)
        }
        powers = next
        let shown = presentation.present { gpu.draw(frame, field: field, lights: lights, into: $0) }
        layer.isHidden = !shown
        return shown
    }
}

private extension CloudLight {
    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct Pixel { float4 position [[position]]; float2 uv; };
    struct Opening { float4 center, contour, color, rim; float2 scale; };
    vertex Pixel cloudVertex(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2, id & 2);
        return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
    }

    constexpr sampler sheet(filter::linear, address::clamp_to_edge);
    constexpr sampler crease(filter::linear, address::clamp_to_edge);

    float lamp(float2 p, float radius, float aspect, float angle) {
        float2 d = float2(cos(angle),sin(angle));
        float r = length(float2(dot(d,p),dot(float2(-d.y,d.x),p)/aspect)) / radius;
        if (r < .12) return mix(1.f,.82f,r/.12f);
        if (r < .34) return mix(.82f,.43f,(r-.12f)/.22f);
        if (r < .7) return mix(.43f,.08f,(r-.34f)/.36f);
        return .08f*saturate((1-r)/.3f);
    }

    // A thin rim, transmitted light and distant mist all follow one fold.
    // A hold carries more light into the mist without widening the rim.
    float3 lightFold(float3 color, float4 cloud, float along, Opening l) {
        float q = l.color.w;
        float x = (along-.035f*l.contour.z)/(.062f+.011f*q);
        float w = l.center.w*(.86f+.14f*l.contour.w)*exp(-x*x)*(1.f-smoothstep(.105f,.16f,abs(along)));
        float z = 1.f-cloud.a;
        float3 spread = exp(-z*z*float3(349.f,28.f,4.7f))*smoothstep(0.f,.31f,cloud.a);
        float edge = spread.x, air = spread.y, mist = spread.z;
        float high = smoothstep(.76f,.97f,cloud.g);
        float3 tint = mix(l.color.rgb,l.rim.rgb,.55f-.38f*high);
        float3 pearl = mix(l.rim.rgb,float3(1),.39f);
        float wash = (.44f+.09f*high+.065f*q)*air+(.18f+.10f*q)*mist;
        float gain = w*(1.81f*edge+(.46f+.37f*q)*air+(.06f+.29f*q)*mist);
        color = mix(mix(color,tint,w*wash),pearl,1.f-exp(-gain));
        return color+w*(.018f+.015f*q)*(.63f*air+.41f*mist)*l.rim.rgb;
    }

    fragment float4 illuminate(Pixel frag [[stage_in]], constant float4 &camera [[buffer(0)]],
                               constant uint &count [[buffer(1)]], constant Opening *lights [[buffer(2)]],
                               constant float4 &basis [[buffer(4)]],
                               constant float4 &window [[buffer(3)]], texture2d<float> field [[texture(0)]], texture2d<float> seams [[texture(1)]]) {
        const float period = 2.555f, H = 13.f/6.f;
        float2 pixel = (frag.uv-camera.xy)/camera.z;
        float2 uv = float2(dot(pixel,basis.xy), dot(pixel,basis.zw))+.5f;
        float2 tex = float2(.5+(uv.x-.5)*window.x,(uv.y-window.z)*window.y);
        float4 cloud = field.sample(sheet,tex);
        float3 color = cloud.rgb;

        // The same moving curtain of cool sky, cream and peach as the canvas.
        float phase = .68f-6.2831853f*camera.w/period;
        float t = .5f+.5f*sin(phase), a = .5f+.5f*cos(phase);
        float2 p = uv*float2(1,H), axis = float2(.41,H);
        float f = saturate(dot(p,axis)/dot(axis,axis));
        float4 early = float4(151,196,224,.077f+.125f*t);
        float4 noon = float4(248,232,210,.038f+.081f*a);
        float4 late = float4(244,190,137,.145f*(1-t));
        float4 veil = f<.47f ? mix(early,noon,f/.47f) : mix(noon,late,(f-.47f)/.53f);
        color = mix(color,veil.rgb/255.f,veil.a);
        color += float3(255,244,203)/255.f * (.043f*(1-a)*lamp(p-float2(.91f-.75f*t,.71),.63,.57,.3));
        color += float3(255,223,150)/255.f * (.046f*(1-t)*lamp(p-float2(.43f+.29f*t,1.84),.77,.54,-.4));

        for (uint i=0; i<count; ++i) {
            Opening l = lights[i];
            float2 delta = frag.uv-l.center.xy;
            float2 local = float2(dot(delta,basis.xy),dot(delta,basis.zw));
            if (window.w>0) {
                float2 offset = local*float2(1,window.w)/camera.z;
                if (abs(offset.x)>.16f || abs(offset.y)>.085f) continue;
                // During a pinch, carry this day's own fold to its moving date.
                float4 fold = cloud;
                if (any(l.contour.xy!=0.f))
                    fold = field.sample(sheet,tex+l.contour.xy*window.xy,level(0.f));
                color = lightFold(color,fold,offset.x,l);
                continue;
            }
            float2 d = local*l.scale*float2(1,H)/(.434f*camera.z);
            if (dot(d,d)>.25f) continue;
            uint id = uint(l.center.z);
            float2 cell = float2(id%7,id/7);
            float4 map = seams.sample(crease,(cell+.5f+d)/float2(7,2),level(0.f));
            float q = l.color.w, fade = l.center.w, drift = l.contour.w;
            float u = dot(d,l.contour.xy);
            // Tile 3 is a diffuse opening with no painted filament. Shape it
            // along the cloud's tangent instead of brightening its round centre.
            if (id==3) {
                float v = dot(d,float2(-l.contour.y,l.contour.x));
                v += .011f*sin(29*u)+.003f*sin(82*u+.4f)+.002f*sin(161*u);
                float ends = 1.f-smoothstep(.052f,.215f,abs(u));
                float x = v/(.005f+.003f*ends+.001f*sin(52*u));
                map.bga = ends*exp(-x*x*float3(1.f,.061f,.006f))*float3(1,.65f,.25f);
            }
            // Lift the mist on both sides of the opening. Keep the small
            // variations in the painted cloud visible through the brightest part.
            float wisp = map.b*(.56f+.44f*map.b*map.b);
            float near = 1.f-exp(-3.1f*map.g);
            float far = 1.f-exp(-6.f*map.a);
            float breeze = 1.f-smoothstep(.02f,.35f,abs(u-l.contour.z));
            float shine = .76f+.11f*drift+.13f*breeze;
            float wash = (.44f*map.r+.08f*near+.28f*far)*(.74f+.12f*q);
            color = mix(color,l.color.rgb,fade*wash);
            float air = (.42f+.44f*q)*near+(.21f+.45f*q)*far;
            float filament = (1.06f+.16f*q)*wisp*shine;
            float3 tint = l.color.rgb*l.color.rgb;
            float3 light = (air*tint*tint+filament*l.rim.rgb)*fade;
            color += (1.f-color)*(1.f-exp(-light));
            color += fade*(.021f+.058f*q)*(.27f*near+.74f*far)*l.rim.rgb*(1.f-.66f*wisp);
        }
        return float4(color,1);
    }
    """#
}
