#!/bin/bash
# Exercise the bridge's actual MSL with a sequence of controlled light samples.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^static const char \*AMBIENT_SOURCE =/,/^    ".*";$/p' ../metal/bridge/ambient-source.h |
    sed '1d;s/^    "//;s/\\n";\{0,1\}$//' > "$tmp/fill.metal"
cat >> "$tmp/fill.metal" <<'MSL'
kernel void pulse(device half4 *history [[buffer(0)]], device float4 *samples [[buffer(1)]]) {
    for (uint i=0; i<10; ++i) {
        float4 v = samples[i];
        samples[i].w = local_fill(float3(v.x), v.y, history[0], v.z > 0).g;
    }
}
MSL
grep -Fq 'setBuffer:ambient_history offset:0 atIndex:5]' metal-bridge.sh
grep -Fq 'setBuffer:ambient_depth offset:0 atIndex:3]' metal-bridge.sh
for mode in original pulse cached cached-pulse spiral-pulse; do
swift - "$tmp/fill.metal" "$mode" <<'SWIFT'
import Metal
let device = MTLCreateSystemDefaultDevice()!
let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let options = MTLCompileOptions()
options.mathMode = .safe
options.preprocessorMacros = ["LOCAL_FILL":NSNumber(value:1), "STABLE_FILL":NSNumber(value:1)]
let mode = CommandLine.arguments[2]
let pulse = mode.hasSuffix("pulse")
if mode.hasPrefix("cached") { options.preprocessorMacros?["AMBIENT_DEPTH_CACHE"] = NSNumber(value:1) }
if mode.hasPrefix("spiral") { options.preprocessorMacros?["AMBIENT_UNROLL_AO"] = NSNumber(value:1) }
if pulse { options.preprocessorMacros?["PULSE_FILL"] = NSNumber(value:1) }
let library = try device.makeLibrary(source: source, options: options)
for name in ["ambient_gather", "ambient_raise"] {
    _ = try device.makeComputePipelineState(function: library.makeFunction(name:name)!)
}
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name:"pulse")!)
// Input brightness, distance, history available, expected brightness.
let cases: [SIMD4<Float>] = pulse ? [
    [1,2,0,1], [3,2,1,1], [1,2,1,1], [0.3,2,1,1],
    [0.3,2,1,0.3], [2,4,1,2], [1,4,0,1], [1.05,4,1,1.05],
    [0,4,1,0], [1,4,1,1]
] : [
    [1,2,0,1], [2,2,1,1.18], [1,2,1,1.003], [0.5,2,1,0.85255],
    [0.5,2,1,0.5], [2,4,1,2], [1,4,0,1], [1.05,4,1,1.05],
    [0,4,1,0], [1,4,1,1]
]
let data = device.makeBuffer(bytes: cases, length: cases.count * 16, options: .storageModeShared)!
let history = device.makeBuffer(length: 8, options: .storageModePrivate)!
let queue = device.makeCommandQueue()!
let command = queue.makeCommandBuffer()!
let encoder = command.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setBuffer(history, offset:0, index:0)
encoder.setBuffer(data, offset:0, index:1)
let one = MTLSize(width:1,height:1,depth:1)
encoder.dispatchThreads(one, threadsPerThreadgroup:one)
encoder.endEncoding()
command.commit()
command.waitUntilCompleted()
precondition(command.status == .completed)
let actual = data.contents().assumingMemoryBound(to: SIMD4<Float>.self)
for i in cases.indices {
    precondition(abs(actual[i].w - cases[i].w) < 0.002, "Sample \(i) produced \(actual[i].w)")
}
print("Local fill passed all \(cases.count) samples on \(device.name)")
SWIFT
done
