#!/bin/bash
# Test both the production overlap predicate and the Metal passes it orders.
set -eu
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for k in DECODE POSITIONS; do
  sed -n "/^static const char \*const RT_${k}_SOURCE =/,/^    \"}\\\\n\";/p" tools/macos/metal-bridge.sh | sed '1d;s/^    "//;s/\\n";\{0,1\}$//' > "$tmp/$k.metal"
done
swift - "$tmp" <<'SWIFT'
import Foundation
import Metal
let dev=MTLCreateSystemDefaultDevice()!
let q=dev.makeCommandQueue()!
func pipeline(_ file:String, _ name:String) throws -> MTLComputePipelineState {
    let src=try String(contentsOfFile:CommandLine.arguments[1]+"/"+file+".metal",encoding:.utf8)
    let opts=MTLCompileOptions()
    opts.mathMode = .safe
    let lib=try dev.makeLibrary(source:src,options:opts)
    return try dev.makeComputePipelineState(function:lib.makeFunction(name:name)!)
}
let decode=try pipeline("DECODE","rt_positions"), copy=try pipeline("POSITIONS","rt_positions")
let jobs=128, triangles=257, verts=triangles*3
let span=(verts*12+255) & ~255
var input=(0..<(verts*2+8)).map { UInt32(truncatingIfNeeded: $0*73477) }
for j in 0..<3 {input[j]=Float(j).bitPattern;input[j+4]=Float(0.001).bitPattern}
let src=dev.makeBuffer(bytes:input,length:4*input.count,options:.storageModeShared)!
func run(_ parallel:Bool) -> Data {
    let bytes=span*jobs
    let buf=dev.makeBuffer(length:bytes,options:.storageModePrivate)!
    let dst=dev.makeBuffer(length:bytes,options:.storageModeShared)!
    memset(dst.contents(),0x5a,bytes)
    let cb=q.makeCommandBuffer()!,e=cb.makeComputeCommandEncoder(dispatchType:.concurrent)!
    for pass in 0...1 {
        e.setComputePipelineState(pass==0 ? decode : copy)
        for j in 0..<jobs {
            if (pass==1 && j==0) || (!parallel && j>0) {e.memoryBarrier(scope:[.buffers,.textures])}
            if pass==0 {
                var a:[UInt32]=[UInt32(verts),8,0,UInt32(input.count),0]
                e.setBuffer(src,offset:0,index:0)
                e.setBuffer(buf,offset:span*j,index:1)
                e.setBytes(&a,length:20,index:2)
            } else {
                var a:[UInt32]=[UInt32(triangles),0,0,30,12,UInt32(verts),0,UInt32(3*verts),0,0,0,0]
                for i in 0..<3 { e.setBuffer(buf,offset:span*j,index:i) }
                e.setBuffer(dst,offset:span*j,index:3)
                e.setBytes(&a,length:48,index:4)
            }
            e.dispatchThreads(MTLSize(width:pass==0 ? verts:triangles,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1))
        }
    }
    e.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    precondition(cb.status == .completed)
    return Data(bytes:dst.contents(),count:bytes)
}
let baseline=run(false)
precondition(Set(baseline).count>10)
for _ in 0..<10 {precondition(run(true)==baseline)}
print("10 matching buffers on",dev.name,baseline.count,"bytes each")
SWIFT
