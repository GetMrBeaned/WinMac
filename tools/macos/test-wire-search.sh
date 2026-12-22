#!/bin/bash
# Compare the 48-angle filter against its complete search on the same Metal device.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^static NSString \*const PRESENT_SOURCE = @$/,/^    "fragment float4 overlay_fragment/p' ../metal/bridge/layer-hud.h |
    sed '1d;$d;s/^    "//;s/\\n"$//' > "$tmp/preview.metal"
swift - "$tmp/preview.metal" <<'SWIFT'
import Foundation
import Metal
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let source = try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8)
let pipes = try [0,1].map { mode -> MTLRenderPipelineState in
    let options = MTLCompileOptions()
    options.preprocessorMacros = ["WINMAC_WIRE_GAPS":2 as NSNumber,"WIRE_EARLY":mode as NSNumber]
    let lib = try device.makeLibrary(source:source,options:options)
    let d = MTLRenderPipelineDescriptor()
    d.colorAttachments[0].pixelFormat = .bgra8Unorm
    d.vertexFunction = lib.makeFunction(name:"present_vertex")
    d.fragmentFunction = lib.makeFunction(name:"present_linear_fragment")
    return try device.makeRenderPipelineState(descriptor:d)
}
let w=379,h=215
let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:w,height:h,mipmapped:false)
let src=device.makeTexture(descriptor:td)!
var input=[UInt8](repeating:255,count:w*h*4)
for y in 0..<h {
    for x in 0..<w {
        let i=4*(y*w+x)
        let line = (x+2*y)%109 == 0 || abs(y-90)==0 || x==172
        let gap = (x+y)%9 < 3
        let v:UInt8 = line && !gap ? 38 : UInt8(150 + (y/8+x/16)%12)
        input[i]=v; input[i+1]=v; input[i+2]=v
    }
}
src.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:input,bytesPerRow:w*4)
for (width,height) in [(w,h),(661,373),(271,149)] {
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    desc.usage = .renderTarget
    let dst=device.makeTexture(descriptor:desc)!
    let pass=MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture=dst
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    let images=pipes.map { pipe -> [UInt8] in
        let cb=queue.makeCommandBuffer()!
        let enc=cb.makeRenderCommandEncoder(descriptor:pass)!
        enc.setRenderPipelineState(pipe)
        enc.setFragmentTexture(src,index:0)
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        precondition(cb.status == .completed)
        var data=[UInt8](repeating:0,count:width*height*4)
        dst.getBytes(&data,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
        return data
    }
    precondition(images[0]==images[1])
    if width==w { precondition(zip(images[0],input).contains { a,b in Int(a)+8<Int(b) }) }
    print("Wire search matched at",width,height)
}
SWIFT
