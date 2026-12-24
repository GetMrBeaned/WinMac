// Capture only the game plane, before display filtering and UI composition.
// The interpolated image numbered N falls between real images N-1 and N.
// Arm the next temporal input from present. One pair at most between
// presents, even when the title submits several scaling operations.
static _Atomic int lighting_input;
// Upper bits identify the pending MetalFX input. Low bits count ambient
// writes between presents, including the two diffuse light targets.
static _Atomic unsigned lighting_pass;
static void lighting_arm(unsigned sample)
{
    atomic_store(&lighting_pass, sample << 8);
    atomic_store(&lighting_input, sample);
}
static int lighting_sample(void)
{
    static unsigned poll, left;
    static u64 start;
    const char *dir = getenv("WINMAC_LIGHT_BURST");
    if (!dir || dir[0] != '/') return 0;
    if (!start && !left && !(poll++ % 12)) {
        NSString *request = [@(dir) stringByAppendingPathComponent:@"request"];
        if (!unlink(request.fileSystemRepresentation)) start = now_ns() + 4000000000ULL;
    }
    if (start && now_ns() >= start) {
        start = 0;
        left = 12;
        lighting_arm(1);
        return 0;
    }
    if (!left) return 0;
    int sample = 13 - left--;
    lighting_arm(left ? sample + 1 : 0);
    return sample;
}

static void lighting_copy(id<MTLCommandBuffer> cb, id<MTLTexture> tex, int sample, NSString *kind)
{
    if (!tex || tex.width > 4096 || tex.height > 2160) return;
    BOOL bgra = tex.pixelFormat == MTLPixelFormatBGRA8Unorm || tex.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB;
    BOOL hdr = tex.pixelFormat == MTLPixelFormatRGBA16Float;
    BOOL combined = tex.pixelFormat == MTLPixelFormatDepth32Float_Stencil8;
    BOOL raw = hdr || combined || tex.pixelFormat == MTLPixelFormatRGB10A2Unorm || tex.pixelFormat == MTLPixelFormatR32Uint || tex.pixelFormat == MTLPixelFormatRGB9E5Float || tex.pixelFormat == MTLPixelFormatDepth32Float;
    if (!raw && !bgra && tex.pixelFormat != MTLPixelFormatRGBA8Unorm && tex.pixelFormat != MTLPixelFormatRGBA8Unorm_sRGB) {
        fprintf(stderr, "winmac_metal: unsupported light burst format %lu\n", (unsigned long)tex.pixelFormat);
        return;
    }
    NSUInteger w = tex.width, h = tex.height, rowBytes = (hdr ? 8 : 4)*w, pitch = (rowBytes + 255) & ~(NSUInteger)255;
    id<MTLBuffer> buf = [device newBufferWithLength:pitch*h options:MTLResourceStorageModeShared];
    if (!buf) return;
    NSString *path = [NSString stringWithFormat:@"%@/%02d-%@.%@", @(getenv("WINMAC_LIGHT_BURST")), sample, kind, raw ? @"bin" : @"ppm"];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b waitForFence:fence];
    [b copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
            sourceSize:MTLSizeMake(w,h,1) toBuffer:buf destinationOffset:0
            destinationBytesPerRow:pitch destinationBytesPerImage:pitch*h
            options:combined ? MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone];
    [b updateFence:fence];
    [b endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        @autoreleasepool {
            FILE *file = fopen(path.fileSystemRepresentation, "wb");
            if (!file) return;
            if (raw) {
                // ASCII width and height then tightly packed little-endian pixels in the named format.
                fprintf(file, "%lu %lu\n", (unsigned long)w, (unsigned long)h);
                for (NSUInteger y = 0; y < h; ++y)
                    if (fwrite((const uint8_t *)buf.contents + pitch*y, 1, rowBytes, file) != rowBytes) break;
                if (ferror(file)) fprintf(stderr, "winmac_metal: light input write failed\n");
                fclose(file);
                return;
            }
            fprintf(file, "P6 %lu %lu 255\n", (unsigned long)w, (unsigned long)h);
            uint8_t line[4096*3];
            for (NSUInteger y = 0; y < h; ++y) {
                const uint8_t *row = (const uint8_t *)buf.contents + pitch*y;
                for (NSUInteger x = 0; x < w; ++x) {
                    line[x*3] = row[x*4 + (bgra ? 2 : 0)];
                    line[x*3+1] = row[x*4+1];
                    line[x*3+2] = row[x*4 + (bgra ? 0 : 2)];
                }
                if (fwrite(line, 3, w, file) != w) break;
            }
            if (ferror(file)) fprintf(stderr, "winmac_metal: light burst write failed\n");
            fclose(file);
        }
    }];
}
