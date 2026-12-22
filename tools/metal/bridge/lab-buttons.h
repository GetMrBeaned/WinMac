static NSString *const BUTTON_SOURCE = @
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct Hits { atomic_uint count; uint padding[3]; float4 marks[64]; };\n"
    "inline bool paper(texture2d<float> t,int2 p) {\n"
    "    return all(t.read(uint2(p)).rgb > .75f);\n"
    "}\n"
    "inline float segment(float2 p,float2 a,float2 b) {\n"
    "    float2 d=b-a;\n"
    "    return length(p-a-d*saturate(dot(p-a,d)/dot(d,d)));\n"
    "}\n"
    "inline float letter_b(float2 q) {\n"
    "    float2 u=float2(q.x,abs(q.y));\n"
    "    float spine=segment(q,float2(-.26,-.36),float2(-.26,.36));\n"
    "    float edge=segment(u,float2(-.26,.36),float2(.08,.36));\n"
    "    float bar=segment(q,float2(-.26,0),float2(.08,0));\n"
    "    float bowl=abs(length(float2(max(q.x-.08f,0.f),u.y-.18f))-.18f);\n"
    "    return min(min(spine,edge),min(bar,bowl));\n"
    "}\n"
    "// Require a centred, near-white disc and a thin dark circular outline.\n"
    "// Compare the ink to four letter stencils and skip ambiguous matches.\n"
    "kernel void find_buttons(texture2d<float> t [[texture(0)]],\n"
    "                         device Hits &out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {\n"
    "    int2 size=int2(t.get_width(),t.get_height()), p=int2(gid);\n"
    "    float r=size.y*.013f;\n"
    "    int a=int(round(.78f*r)), end=int(ceil(1.16f*r));\n"
    "    if(any(p<=end)||any(p>=size-end)||!paper(t,p+int2(a,0))||!paper(t,p-int2(a,0))\n"
    "       ||!paper(t,p+int2(0,a))||!paper(t,p-int2(0,a))) return;\n"
    "    int4 e=int4(a);\n"
    "    for(int i=0;i<4;i++){\n"
    "        int2 d=i==0?int2(-1,0):i==1?int2(1,0):i==2?int2(0,-1):int2(0,1);\n"
    "        while(e[i]<end && paper(t,p+d*e[i])) e[i]++;\n"
    "        if(e[i]==end || e[i]<.87f*r) return;\n"
    "    }\n"
    "    int2 delta=e.yw-e.xz;\n"
    "    if(any(delta<0)||any(delta>1)||abs(e.x+e.y-e.z-e.w)>2) return;\n"
    "    float2 c=float2(p)+.5f*float2(delta);\n"
    "    r=float(e.x+e.y+e.z+e.w-2)*.25f;\n"
    "    int rim=0;\n"
    "    for(int i=0;i<16;i++){\n"
    "        float theta=i*.39269908f;\n"
    "        float2 d=float2(cos(theta),sin(theta));\n"
    "        if(!paper(t,int2(round(c+.79f*r*d)))) return;\n"
    "        rim+=all(t.read(uint2(round(c+1.105f*r*d))).rgb<.36f);\n"
    "    }\n"
    "    if(rim<10) return;\n"
    "    float4 err=0; float mass=0; float2 shifted=0;\n"
    "    for(int y=-5;y<=5;y++) for(int x=-5;x<=5;x++){\n"
    "        float2 q=float2(x,y)*.1f;\n"
    "        constexpr sampler taps(coord::pixel,filter::linear);\n"
    "        float ink=1-saturate(t.sample(taps,c+.5f+r*q,level(0)).g);\n"
    "        float2 u=abs(q);\n"
    "        float A=min(segment(float2(u.x,q.y),float2(0,-.38),float2(.31,.37)),segment(q,float2(-.2,.16),float2(.2,.16)));\n"
    "        float B=letter_b(q);\n"
    "        // Small glyphs can sit half a pixel off the optical centre.\n"
    "        float2 offset=float2(.5f,-.5f)/r;\n"
    "        float2 bd=ink-(1-smoothstep(.06f,.14f,float2(letter_b(q+offset),letter_b(q-offset))));\n"
    "        shifted+=bd*bd;\n"
    "        float X=segment(u,float2(0),float2(.29,.38));\n"
    "        float Y=min(segment(float2(u.x,q.y),float2(0,.02),float2(.29,-.39)),segment(q,float2(0),float2(0,.36)));\n"
    "        mass+=ink; float4 diff=(ink-(1-smoothstep(.06f,.14f,float4(A,B,X,Y)))); err+=diff*diff;\n"
    "    }\n"
    "    err.y=min(err.y,min(shifted.x,shifted.y));\n"
    "    int k=0;\n"
    "    for(int i=1;i<4;i++) if(err[i]<err[k]) k=i;\n"
    "    if(mass<12 || mass>66 || err[k]>19) return;\n"
    "    for(int i=0;i<4;i++) if(i!=k && err[i]<err[k]+3) return;\n"
    "    uint n=atomic_fetch_add_explicit(&out.count,1,memory_order_relaxed);\n"
    "    if(n<64) out.marks[n]=float4((c+.5f)/float2(size),r/size.y,float(k));\n"
    "}\n"
    "struct Icon { float4 pos [[position]]; float2 q; float kind [[flat]]; };\n"
    "vertex Icon button_vertex(uint v [[vertex_id]], uint i [[instance_id]],device const uint4 *hits [[buffer(0)]]) {\n"
    "    if(i>=hits[0].x) return {float4(2,2,0,1),float2(0),0};\n"
    "    float4 m=as_type<float4>(hits[i+1]);\n"
    "    float2 q=float2((0x32u>>v)&1u,(0x2cu>>v)&1u)*1.44f-.72f;\n"
    "    float2 uv=m.xy+q*m.z*float2(9.f/16.f,1);\n"
    "    return {float4(uv*float2(2,-2)+float2(-1,1),0,1),q,m.w};\n"
    "}\n"
    "fragment float4 button_fragment(Icon in [[stage_in]]) {\n"
    "    float2 p=in.q,u=abs(p);\n"
    "    if(length(p)>.71f) discard_fragment();\n"
    "    float d;\n"
    "    switch(int(in.kind)){\n"
    "        case 0: d=segment(u,float2(0),float2(.34)); break;\n"
    "        case 1: d=abs(length(p)-.44f); break;\n"
    "        case 2: d=abs(max(u.x,u.y)-.39f); break;\n"
    "        default: d=min(segment(float2(u.x,p.y),float2(0,-.49),float2(.47,.33)),segment(p,float2(-.47,.33),float2(.47,.33)));\n"
    "    }\n"
    "    float aa=.5f*fwidth(p.x);\n"
    "    return float4(float3(.96f*smoothstep(.075f-aa,.075f+aa,d)),1);\n"
    "}\n";

static id<MTLComputePipelineState> button_search;
static id<MTLRenderPipelineState> button_draw;

static void make_buttons(void)
{
    const char *mode = getenv("WINMAC_PAD_SYMBOLS");
    if (!mode || strcmp(mode,"1")) return;
    NSError *error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:BUTTON_SOURCE options:nil error:&error];
    if (lib) {
        button_search = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"find_buttons"] error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"button_vertex"];
        d.fragmentFunction = [lib newFunctionWithName:@"button_fragment"];
        d.colorAttachments[0].pixelFormat = layer.pixelFormat;
        if (button_search) button_draw = [device newRenderPipelineStateWithDescriptor:d error:&error];
    }
    fprintf(stderr,"winmac_metal: face prompts: %s\n",button_draw ? "PlayStation" : (error.localizedDescription.UTF8String ?: "unavailable"));
}

// Each presentation command buffer retains its own tracked hit list. The
// source and any separate HUD plane stay read-only, including during FG.
static id<MTLBuffer> find_buttons(id<MTLCommandBuffer> cb, id<MTLTexture> plane, id<MTLTexture> hud)
{
    if (!button_draw || !plane) return nil;
    id<MTLBuffer> hits = [device newBufferWithLength:65*16 options:MTLResourceStorageModeShared];
    if (!hits) return nil;
    memset(hits.contents,0,hits.length);
    id<MTLComputeCommandEncoder> scan = [cb computeCommandEncoder];
    if (!scan) return nil;
    [scan waitForFence:fence];
    [scan setComputePipelineState:button_search];
    [scan setBuffer:hits offset:0 atIndex:0];
    for (int i=0;i<(hud ? 2 : 1);i++) {
        id<MTLTexture> t = i ? hud : plane;
        [scan setTexture:t atIndex:0];
        [scan dispatchThreads:MTLSizeMake(t.width,t.height,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
    }
    [scan endEncoding];
    return hits;
}

static void draw_buttons(id<MTLRenderCommandEncoder> enc, id<MTLBuffer> hits)
{
    if (!hits) return;
    [enc setRenderPipelineState:button_draw];
    [enc setVertexBuffer:hits offset:0 atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:64];
}
