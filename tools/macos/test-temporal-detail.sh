#!/bin/bash
# Exercise the actual MetalFX output filter, including its reset and edge rejection.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^            "static inline float luma(float3 v)/,/^            "static inline float3 cas_sample/p' metal-bridge.sh |
    sed '$d;s/^            "//;s/\\n"$//' > "$tmp/detail.metal"
cat >> "$tmp/detail.metal" <<'MSL'
kernel void probe(device float4 *samples [[buffer(0)]], device half2 *history [[buffer(1)]]) {
    for (int i=0;i<7;i++) {
        float4 v=samples[i];
        samples[i].w=steady_detail(float3(v.x),float3(v.y),float3(v.y),float3(v.y),
                                  float3(v.y+(i==4?0.12f:0.0f)),history[0],v.z>0).g;
    }
}
MSL
swift - "$tmp/detail.metal" <<'SWIFT'
import Metal
let device=MTLCreateSystemDefaultDevice()!
let source="#include <metal_stdlib>\nusing namespace metal;\n#define DETAIL_STABILITY 1\n" + (try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8))
let library=try device.makeLibrary(source:source,options:nil)
let pipeline=try device.makeComputePipelineState(function:library.makeFunction(name:"probe")!)
let cases:[SIMD4<Float>]=[
    [0.32,0.3,0,0.32], [0.28,0.3,1,0.292], [0.32,0.3,1,0.308],
    [0.32,0.3,1,0.32], [0.28,0.3,1,0.28], [0.6,0.58,1,0.6], [0.56,0.58,0,0.56]
]
let data=device.makeBuffer(bytes:cases,length:cases.count*16,options:.storageModeShared)!
let history=device.makeBuffer(length:4,options:.storageModePrivate)!
let queue=device.makeCommandQueue()!, cb=queue.makeCommandBuffer()!
let e=cb.makeComputeCommandEncoder()!
e.setComputePipelineState(pipeline)
e.setBuffer(data,offset:0,index:0)
e.setBuffer(history,offset:0,index:1)
let one=MTLSize(width:1,height:1,depth:1)
e.dispatchThreads(one,threadsPerThreadgroup:one)
e.endEncoding()
cb.commit()
cb.waitUntilCompleted()
precondition(cb.status == .completed)
let actual=data.contents().assumingMemoryBound(to:SIMD4<Float>.self)
for i in cases.indices { precondition(abs(actual[i].w-cases[i].w)<0.001,"Mismatch at sample \(i)") }
print("Temporal detail passed all \(cases.count) samples on \(device.name)")
SWIFT
