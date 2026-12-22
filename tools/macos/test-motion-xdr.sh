#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
  sed -n '/^            "struct Args { uint w; uint h; float sharpness; float clean; uint history;/,/^            "kernel void mfx_finish(/p' metal-bridge.sh | sed '$d;s/^            "//;s/\\n"$//'
  sed -n '/^    "static inline float3 display_rgb/,/^    "}\\n"/p' ../metal/bridge/layer-hud.h | sed 's/^    "//;s/\\n"$//'
  cat <<'MSL'
kernel void probe(texture2d<float,access::read> scene [[texture(0)]],device float *out [[buffer(0)]],device half2 *prev [[buffer(1)]]) {
    Args a={3,3,0.55f,0.0f,2};
    out[0]=cas_sample(scene,uint2(1,1),a,prev).g;
    out[1]=cas_sample(scene,uint2(1,1),a,prev).g;
    out[2]=display_rgb(float3(0.5f)).g;
    out[3]=display_rgb(float3(1.0f)).g;
}
MSL
} > "$tmp/test.metal"
swift - "$tmp/test.metal" <<'SWIFT'
import Metal
let d=MTLCreateSystemDefaultDevice()!
let q=d.makeCommandQueue()!
let src=try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8)
let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba32Float,width:3,height:3,mipmapped:false)
desc.storageMode = .shared
let tex=d.makeTexture(descriptor:desc)!
let taps:[Float]=[0.3,0.282,0.3,0.318,0.312,0.282,0.3,0.318,0.3]
let pixels=taps.map{SIMD4<Float>(repeating:$0/(1-$0))}
tex.replace(region:MTLRegionMake2D(0,0,3,3),mipmapLevel:0,withBytes:pixels,bytesPerRow:48)
func run(_ enhanced:Bool) throws -> [Float] {
    let defines=enhanced ? "#define LAB_STEADY 1\n#define LAB_XDR 1\n" : ""
    let lib=try d.makeLibrary(source:"#include <metal_stdlib>\nusing namespace metal;\n#define DETAIL_STABILITY 1\n"+defines+src,options:nil)
    let pipe=try d.makeComputePipelineState(function:lib.makeFunction(name:"probe")!)
    let hist=[SIMD2<Float16>](repeating:SIMD2(0.3,-0.012),count:9)
    let prev=d.makeBuffer(bytes:hist,length:36,options:.storageModeShared)!
    let out=d.makeBuffer(length:16,options:.storageModeShared)!
    let cb=q.makeCommandBuffer()!, e=cb.makeComputeCommandEncoder()!
    e.setComputePipelineState(pipe)
    e.setTexture(tex,index:0)
    e.setBuffer(out,offset:0,index:0)
    e.setBuffer(prev,offset:0,index:1)
    let one=MTLSize(width:1,height:1,depth:1)
    e.dispatchThreads(one,threadsPerThreadgroup:one)
    e.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    precondition(cb.status == .completed)
    return Array(UnsafeBufferPointer(start:out.contents().assumingMemoryBound(to:Float.self),count:4))
}
let a=try run(false), b=try run(true)
print("Standard",a,"Enhanced",b)
precondition(b[0]<a[0] && abs(a[1]-b[1])<0.00001)
precondition(a[2]==b[2] && a[3]==1 && abs(b[3]-1.18)<0.001)
SWIFT
