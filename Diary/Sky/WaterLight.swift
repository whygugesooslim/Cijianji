import CoreGraphics
import Foundation
import Metal

/// Both river textures share the riverbed, slope field, and nacre.
/// Only the lighting changes on a frame. There is no moving mesh.
final class WaterLight: @unchecked Sendable {
    struct Scene {
        var projection: SIMD4<Float>  // centre, scale, offset along the bed
        var light: SIMD4<Float>       // clock, glass, reciprocal surface width and height
        var window: SIMD4<Float>      // local top, inverse width and height, seeded wave phase
        var basis = SIMD4<Float>(1, 0, 0, 1)
    }

    #if !DIARY_BAKE
    /// Apply additive highlights to the pearl texture.
    /// Keeping the alpha outline avoids whitening a rectangle of water.
    static func sunlit(_ pearls: [CGImage]) -> [CGImage] {
        pearls.map(illuminate)
    }

    private static func illuminate(_ pearl: CGImage) -> CGImage {
        guard let canvas = Daylight.decode(pearl) else { return pearl }
        let rect = CGRect(x: 0, y: 0, width: pearl.width, height: pearl.height)
        canvas.setBlendMode(.plusLighter)
        canvas.setAlpha(0.32)
        canvas.draw(pearl, in: rect)
        canvas.setAlpha(1)
        canvas.setFillColor(red: 1, green: 0.96, blue: 0.79, alpha: 0.076)
        canvas.fill(rect)
        canvas.setBlendMode(.destinationIn)
        canvas.draw(pearl, in: rect)
        return canvas.makeImage() ?? pearl
    }
    #endif

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let waves: MTLTexture
    private let prism: MTLTexture
    #if !DIARY_BAKE
    var cost: Int { waves.skyBytes + prism.skyBytes }
    private typealias Program = SkyProgram<(MTLRenderPipelineState, MTLRenderPipelineState)>
    private static let phone = Program(), wide = Program()
    #endif
    private let surface: MTLRenderPipelineState
    private let finish: MTLRenderPipelineState

    private enum Failure: Error { case device, texture }

    private static func compile(_ gpu: MTLDevice, wide: Bool = false) throws -> (MTLRenderPipelineState, MTLRenderPipelineState) {
        #if DIARY_BAKE
        // Only the build-time renderer makes a six-second loop. In the app
        // the live river continues with absolute time and the user's seed.
        let source = "#define ARC_LOOP 1\n" + Self.source
        #else
        let source = wide ? "#define BROAD_RIVER 1\n" + Self.source : Self.source
        #endif
        let library = try gpu.makeLibrary(source: source, options: nil)
        func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "screenVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            return try gpu.makeRenderPipelineState(descriptor: descriptor)
        }
        return try (pipeline("water", .rgba8Unorm), pipeline("sun", .bgra8Unorm))
    }

    init(largeScreen: Bool = false) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else {
            throw Failure.device
        }
        device = gpu
        queue = commands
        #if DIARY_BAKE
        (surface, finish) = try Self.compile(gpu)
        var cuts = [UInt8](repeating: 0, count: 1728 * 4608 * 4)
        arc_prism(&cuts)
        guard let texture = Self.upload(gpu, 1728, 4608, cuts) else { throw Failure.texture }
        prism = texture
        #else
        let program = largeScreen ? Self.wide : Self.phone
        (surface, finish) = try program.load(on: gpu) { try Self.compile(gpu, wide: largeScreen) }
        func read(_ file: String) throws -> MTLTexture {
            guard let source = Daylight.image(file), let decoded = Daylight.decode(source), let data = decoded.data,
                  let texture = Self.upload(gpu, source.width, source.height, data)
            else { throw Failure.texture }
            return texture
        }
        prism = try read("Refraction.jpg")
        #endif
        var slopes = [Float](repeating: 0, count: 512 * 512 * 2)
        sky_wind(&slopes)
        let spectrum = slopes.map { sky_wind_channel($0) }.withUnsafeBytes { raw in
            Self.upload(gpu, 512, 512, raw.baseAddress!, format: .rg16Float)
        }
        guard let spectrum else { throw Failure.texture }
        waves = spectrum
    }

    static func upload(_ gpu: MTLDevice, _ width: Int, _ height: Int, _ pixels: UnsafeRawPointer,
                       format: MTLPixelFormat = .rgba8Unorm) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                 height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }

    func intermediate(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                 height: height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    func draw(_ scene: Scene, bed: MTLTexture, light: MTLTexture, into output: MTLTexture) -> MTLCommandBuffer? {
        guard let command = queue.makeCommandBuffer() else { return nil }
        var state = scene
        state.light.z = 1 / Float(light.width)
        state.light.w = 1 / Float(light.height)
        func encoder(_ target: MTLTexture, _ pipeline: MTLRenderPipelineState) -> MTLRenderCommandEncoder? {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&state, length: MemoryLayout<Scene>.stride, index: 0)
            return encoder
        }
        guard let first = encoder(light, surface) else { return nil }
        first.setFragmentTexture(bed, index: 0)
        first.setFragmentTexture(waves, index: 1)
        first.setFragmentTexture(prism, index: 2)
        first.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        first.endEncoding()
        guard let blur = command.makeBlitCommandEncoder() else { return nil }
        blur.generateMipmaps(for: light)
        blur.endEncoding()
        guard let last = encoder(output, finish) else { return nil }
        last.setFragmentTexture(light, index: 0)
        last.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        last.endEncoding()
        return command
    }
}

private extension WaterLight {
    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct Scene { float4 projection, light, window, basis; };
    struct Screen { float4 position [[position]]; float2 uv; };

    vertex Screen screenVertex(uint vertexID [[vertex_id]]) {
        float2 uv = float2((vertexID << 1) & 2, vertexID & 2);
        return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
    }

    constant sampler wrap(filter::linear, address::repeat);
    constant sampler bank(filter::linear, address::clamp_to_edge);
    constant sampler soft(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 slope(texture2d<float> wind, float x, float y, float2 offset = 0.) {
        return wind.sample(wrap, (float2(x, y) + 0.5 + offset) / 512.0).rg;
    }

    // Unproject once. Every material and every reflection uses that same river
    // coordinate. Only time changes the slope under a particular diary.
    fragment float4 water(Screen pixel [[stage_in]], constant Scene &s [[buffer(0)]],
                          texture2d<float> bed [[texture(0)]], texture2d<float> wind [[texture(1)]],
                          texture2d<float> prism [[texture(2)]]) {
        float2 delta = (pixel.uv - .5*s.light.zw - s.projection.xy) / s.projection.z;
        float2 at = float2(dot(delta,s.basis.xy),dot(delta,s.basis.zw)) + .5;
        float u = at.x, v = at.y - s.projection.w, t = s.light.x;
        // Keep the original perspective on the opening stretch. Extend its
        // tangent outside that range so deep scrolling never stretches a wave.
        float depth = saturate(v);
        #ifdef ARC_LOOP
        float sec = s.window.w, scale = 1./(.86+.27*depth);
        #else
        float sec = t*.47+s.window.w, scale = 1./(.86+.27*depth);
        #endif
        float z = ((depth-.5)*scale + (v-depth)*.995*scale*scale)*2.18;
        float sky = .5 + (depth-.5)*cos((v-depth)*3.14159265);
        float eye = (u-.5)*scale;
        // The large canvas looks across a broad reach. Keep small facets
        // and wavelets in proportion without narrowing the sun's path.
        #ifdef BROAD_RIVER
        const bool broad = true;
        #else
        const bool broad = false;
        #endif
        float xx = broad ? eye*1.75 : eye;
        bool glass = s.light.y > .5;
        bool flowing = broad && !glass;
        // Bend both ripple directions in river coordinates. Each frequency
        // receives the same displacement in its own texels, after projection.
        float bend = sin(6.7*u + 3.4*v - .087*t);
        float reach = sin(5.2*v - 2.1*u + 1.4*bend + .049*t);
        if (broad) z *= .72;
        #ifdef ARC_LOOP
        float ay = 18.*sin(v*7.83+.026*sin(t))+8.*cos(14.4*v+.04*cos(t));
        float band = 35.*sin(8.*v+.36*sin(.32*sin(t)+v*3.));
        float2 a = slope(wind, xx*121.+252.+sec*1.4+ay+.87*cos(t), z*304.+177.-5.7*sec+1.18*sin(t+.4));
        float2 b = slope(wind, xx*274.+75.-4.7*sec-ay*.43+1.57*sin(t+.7), z*537.-319.+6.1*sec-1.79*cos(t));
        float2 c = slope(wind, xx*623.+39.+sec*3.3+1.44*cos(t*2.), z*926.+193.-13.*sec+2.12*sin(2.*t+.34));
        float2 e = slope(wind, xx*1520.+140.-2.3*sec+2.06*sin(t*2.+.32), z*1615.+152.+15.*sec+1.8*cos(t*2.-.61));
        #else
        float ay = 18.*sin(v*7.83+.036*t)+8.*cos(14.4*v+.1*t);
        float band = 35.*sin(8.*v+.46*sin(t*.043+v*3.));
        float2 current = float(flowing) * float2(.03*xx + .059*reach, -.02*z + .031*bend + .069*eye);
        float2 a = slope(wind, xx*121.+252.+sec*1.4+ay, z*304.+177.-5.7*sec, current*float2(121,304));
        float2 b = slope(wind, xx*274.+75.-4.7*sec-ay*.43, z*537.-319.+6.1*sec,
                         current*float2(274,537) - float2(0.,99.*eye*float(flowing)));
        float2 c = slope(wind, xx*623.+39.+sec*3.3, z*926.+193.-13.*sec, current*float2(623,926));
        float2 e = slope(wind, xx*1520.+140.-2.3*sec, z*1615.+152.+15.*sec, current*float2(1520,1615));
        #endif
        float nx = .72*a.x+.45*b.x+.33*c.x+.235*e.y;
        float ny = .75*a.y+.5*b.y+.31*c.y+.21*e.x;
        float facet = 0., tint = 0.;
        if (glass) {
            #ifdef ARC_LOOP
            float2 q = float2(45.+u*472.+a.x*.72+1.27*sin(t),
                              (v+.08)*1265.+1.17*cos(t+.5)+.7*a.y);
            #else
            float2 q = float2(45.+u*472.+a.x*.72+8.*sin(.19*t),
                              (v+.08)*1265.+13.*cos(t*.18)+.7*a.y);
            if (broad) {
                // A shallow bend carries the glints through neighbouring
                // facets as the river turns, away from a visible tile repeat.
                q += float2(342.*u+36.*sin(v*4.2+u*3.1),-531.*(v+.08)+167.*u+24.*cos(6.*u-3.*v));
            }
            #endif
            q += (fract(s.window.w*float2(.0701,.1193))-.5)*float2(38.,56.);
            float3 cut = prism.sample(wrap, (q+.5)/float2(576,1536)).rgb*255.-128.;
            if (broad) cut *= .66;
            facet = cut.r/60.;
            nx = nx*.78+facet*1.23;
            ny = ny*.83+cut.g/60.*1.12;
            tint = cut.b/2.1;
        }
        float2 ripple = float2(.0037*nx, .00268*ny);
        if (flowing) ripple += float2(.0018,.0024) * a;
        float2 location = float2(.5+(u-.5+ripple.x)*s.window.y, (at.y-s.window.x+ripple.y)*s.window.z);
        float3 floorColour = bed.sample(bank, location).rgb*255.;
        float luma = dot(floorColour, float3(.25,.5,.25));
        float veil = smoothstep(150.,244.,luma);
        float glint = saturate(.49+.15*b.x+.23*a.y-.15*b.y+.36*veil);
        float dx = nx+eye*2.4+.23+band*.007, dy = ny-(.74-1.94*sky);
        if (flowing) {
            // The fine ripples bend the pigment more than the white crests.
            dx -= .08*c.x + .080*e.y;
            dy = (dy - .058*c.y - .060*e.x)*1.18;
        }
        float d = dx*dx*1.14+dy*dy;
        float k1 = 1./(1.+d*18.);
        float glow = 24./(1.+d*2.5)+35.*k1*k1;
        if (flowing) {
            // The sun-facing slopes reflect warm sky. The far side shows the blue bed.
            float path = cos(6.8*u-4.5*v+.056*t + .79*reach);
            float skyLight = smoothstep(-.64,1.17, .75*path - .16*bend + .25*reach + .13*a.x-.16*a.y+.12*b.x);
            float pool = smoothstep(.08,1.25, 1.-veil+.22*reach+.08*a.y-.08*a.x);
            float fold = smoothstep(-1.16,1.37, .88*ny-.23*nx+.18*a.y);
            float3 water = mix(float3(146,202,230),floorColour,float3(.67,.71,.70))
                - pool*float3(27,9,6)
                + float3(22,17,14) - fold*float3(44,32,25)
                + (4.*a.x - 3.*b.y)*float3(.99,.82,.56);
            float ridge = 1.-smoothstep(0.,.54,abs(ny+.24*a.x-.22));
            water += (4.*reach - 3.*bend)*float3(-1.,.2,.8)
                + ridge*float3(3,7,8)*(1.+.31*a.x);
            // Broken reflections catch the smaller ripples to the side of the crest.
            float2 lip = float2(dx,dy) + .38*c + .37*e.yx;
            float fleck = 1./(1.+30.*dot(lip,lip));
            water += float3(46,37,22)*fleck*(.52+.48*glint) + float3(4,3,2)*e.y;
            water = mix(water, float3(255,229,228), .51*skyLight);
            // Let the existing mip chain soften the clamped highlight.
            float light = (.38+.61*glint) * (.84+.37*skyLight);
            float beam = 161./(1.+42.*d+946.*d*d);
            float3 rgb = water + (beam + .86*glow)*light*float3(1.35,1.,.62);
            return float4(rgb/255., (1.56*beam+1.16*glow)*light/400.);
        }
        float sun = 636./(1.+91.*d+1180.*d*d);
        #ifdef ARC_LOOP
        float ray = (sun*.69+glow*.87)*(.23+.77*glint);
        #else
        float ray = (sun+glow)*(.3+.81*glint);
        #endif
        float wave = smoothstep(-.92,1.35,ny-.36*nx+.24*sky);
        float shadow = .62+.35*saturate((225.-luma)*.016);
        float reflected = (14.-32.*wave+4.*a.x-6.*b.y+6.*saturate(a.y))*shadow;
        float f = glint*(glass ? .79 : .97);
        float haze = 9.+10.*veil+.36*ay+4.1*b.y;
        float crystal = (tint+facet*15.)*(.68+.36*glint);
        if (broad) {
            sun *= .72;
            ray *= .74;
            haze *= .57;
            reflected *= .82;
        }
        #ifdef ARC_LOOP
        float3 rgb = mix(float3(197,215,222),floorColour,float3(.83,.78,.74))
        #else
        float3 rgb = mix(float3(203,206,216),floorColour,float3(.78,.75,.75))
        #endif
            + reflected*float3(1.18,.91,.74) + ray*float3(1.21,1.,.64)
            + f*float3(11,5,3) + haze*float3(1.04,.83,.68) + crystal*float3(1.24,.59,-.65);
        return float4(rgb/255., min(sun,400.)/400.);
    }

    fragment float4 sun(Screen pixel [[stage_in]], texture2d<float> light [[texture(0)]]) {
        float2 uv = pixel.uv;
        float3 colour = light.sample(soft,uv,level(0.)).rgb;
        #ifdef ARC_LOOP
        float hot = light.sample(soft,uv,level(5.075)).a*400.;
        colour += hot*(.34/255.)*float3(1.22,.95,.49);
        #else
        float hot = light.sample(soft,uv,level(3.66)).a*400.;
        colour += hot*(.45/255.)*float3(1.22,.95,.49);
        #endif
        return float4(colour,1.);
    }
    """#
}
