#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

typedef struct {
    double x;
    double y;
    double width;
    double height;
} CMFRect;

typedef struct {
    int64_t value;
    int32_t timescale;
    uint32_t flags;
    int64_t epoch;
} CMFTime;

typedef struct {
    double width;
    double height;
} CMFSize;

typedef float __attribute__((ext_vector_type(3))) CMFSimd3;
typedef struct {
    float x;
    float y;
    float z;
} CMFVec3;

@interface NSObject (ClipsMemojiFixPrivate)
+ (id)localConfigurationWithStoreLocation:(id)location environment:(id)environment;
+ (id)defaultEnvironment;
+ (id)animojiNamed:(NSString *)name;
+ (NSArray *)animojiNames;
+ (id)renderer;
+ (void)flush;
+ (id)texture2DDescriptorWithPixelFormat:(NSUInteger)fmt width:(NSUInteger)w height:(NSUInteger)h mipmapped:(BOOL)mip;
- (NSString *)effectID;
- (NSData *)dataRepresentation;
- (id)avatar;
- (void)setAvatar:(id)avatar;
- (void)avatarDidChange;
- (void)setFaceTracker:(id)faceTracker;
- (void)setEnableDepthMask:(BOOL)enable withFlippedDepth:(BOOL)flipped;
- (id)scene;
- (id)world;
- (id)rootNode;
- (id)parentNode;
- (NSArray *)childNodes;
- (id)avatarNode;
- (id)pointOfView;
- (id)renderGraph;
- (id)legacyRenderer;
- (id)_legacyRenderer;
- (id)avtRendererTechnique;
- (id)geometry;
- (id)model;
- (id)colorAttachments;
- (id)objectAtIndexedSubscript:(NSUInteger)idx;
- (BOOL)isHidden;
- (BOOL)hasRenderableObjects;
- (BOOL)arMode;
- (void)setArMode:(BOOL)arMode;
- (BOOL)isWarmingUp;
- (NSUInteger)renderMode;
- (NSUInteger)avt_antialiasingMode;
- (void)setAvt_antialiasingMode:(NSUInteger)mode;
- (void)updateAtTime:(double)time;
- (id)snapshotImageWithSize:(CMFSize)size;
- (void)renderWithViewport:(CMFRect)viewport commandBuffer:(id)cmdBuf passDescriptor:(id)passDesc;
- (void)_cek_renderAtTime:(double)time enableAntialiasing:(BOOL)aa viewport:(CMFRect)viewport commandBuffer:(id)cmdBuf passDescriptor:(id)passDesc;
- (void)_implementCEKWorkaroundIfNeeded;
- (id)device;
- (id)newTextureWithDescriptor:(id)desc;
- (void)setStorageMode:(NSUInteger)mode;
- (void)setUsage:(NSUInteger)usage;
- (id)depthAttachment;
- (id)texture;
- (void)setTexture:(id)tex;
- (void)setLoadAction:(NSUInteger)action;
- (void)setStoreAction:(NSUInteger)action;
- (void)setClearDepth:(double)d;
- (NSUInteger)status;
- (NSError *)error;
- (void)addCompletedHandler:(void (^)(id))block;
@end

static BOOL gDisableDepthMask = NO;
static int gFixMode = 0; // 0=base, 1=arNO+noFL, 2=arYES+noFL, 3=arNO+noFL+_cek, 4=arNO+noFL+centerNode, 5=Fix4+renderWithVP
static BOOL gPendingFixApply = NO;
static int gTraceNextFrames = 0;
static __weak id gLastRenderer = nil;
static NSString *gLastEffectID = nil;

static os_log_t cmf_log(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.clipsmemojifix", "tweak");
    });
    return log;
}

static NSMutableArray<NSString *> *cmf_recentLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lines = [NSMutableArray array];
    });
    return lines;
}

static NSMutableArray<NSString *> *cmf_allLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lines = [NSMutableArray array];
    });
    return lines;
}

static NSString *cmf_logPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"ClipsMemojiFix.log"];
}

static id cmf_findKeyWindow(void) {
    Class uiAppCls = NSClassFromString(@"UIApplication");
    if (!uiAppCls) return nil;
    id app = ((id (*)(id, SEL))objc_msgSend)(uiAppCls, NSSelectorFromString(@"sharedApplication"));
    if (!app) return nil;

    SEL scenesSel = NSSelectorFromString(@"connectedScenes");
    if ([app respondsToSelector:scenesSel]) {
        NSSet *scenes = ((id (*)(id, SEL))objc_msgSend)(app, scenesSel);
        Class windowSceneCls = NSClassFromString(@"UIWindowScene");
        for (id scene in scenes) {
            if (windowSceneCls && ![scene isKindOfClass:windowSceneCls]) continue;
            SEL windowsSel = NSSelectorFromString(@"windows");
            if (![scene respondsToSelector:windowsSel]) continue;
            NSArray *windows = ((id (*)(id, SEL))objc_msgSend)(scene, windowsSel);
            for (id w in windows) {
                SEL isKeySel = NSSelectorFromString(@"isKeyWindow");
                if ([w respondsToSelector:isKeySel] && ((BOOL (*)(id, SEL))objc_msgSend)(w, isKeySel)) {
                    return w;
                }
            }
            if (windows.count > 0) return windows.firstObject;
        }
    }

    SEL keyWinSel = NSSelectorFromString(@"keyWindow");
    if ([app respondsToSelector:keyWinSel]) {
        return ((id (*)(id, SEL))objc_msgSend)(app, keyWinSel);
    }
    return nil;
}

static void cmf_updateBannerOnMain(void);
static void cmf_diag(NSString *msg);

@interface CMFBannerTapTarget : NSObject
- (void)handleCopyTap:(id)sender;
- (void)handleFixTap:(id)sender;
@end

@implementation CMFBannerTapTarget
- (void)handleCopyTap:(id)sender {
    NSString *full = nil;
    NSUInteger count = 0;
    @synchronized (cmf_allLines()) {
        count = cmf_allLines().count;
        full = [cmf_allLines() componentsJoinedByString:@"\n"];
    }
    Class pbCls = NSClassFromString(@"UIPasteboard");
    if (pbCls && full) {
        id pb = ((id (*)(id, SEL))objc_msgSend)(pbCls, NSSelectorFromString(@"generalPasteboard"));
        if (pb) {
            ((void (*)(id, SEL, id))objc_msgSend)(pb, NSSelectorFromString(@"setString:"), full);
        }
    }
    @synchronized (cmf_recentLines()) {
        NSMutableArray<NSString *> *recent = cmf_recentLines();
        [recent addObject:[NSString stringWithFormat:@"COPIED %lu lines to clipboard", (unsigned long)count]];
        while (recent.count > 4) {
            [recent removeObjectAtIndex:0];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}

- (void)handleFixTap:(id)sender {
    gFixMode = (gFixMode + 1) % 6;
    if (gFixMode == 0) {
        gDisableDepthMask = !gDisableDepthMask;
    }
    gPendingFixApply = YES;
    gTraceNextFrames = 4;
    cmf_diag([NSString stringWithFormat:@"FIX=%d dm=%@", gFixMode, gDisableDepthMask ? @"OFF" : @"ON"]);
}
@end

static CMFBannerTapTarget *cmf_tapTarget(void) {
    static CMFBannerTapTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        target = [CMFBannerTapTarget new];
    });
    return target;
}

static void cmf_updateBannerOnMain(void) {
    id window = cmf_findKeyWindow();
    if (!window) return;

    const NSInteger kTag = 0xC119F1;
    const NSInteger kBtnTag = 0xC119F2;
    id label = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kTag);
    id btn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kBtnTag);

    if (!label) {
        Class labelCls = NSClassFromString(@"UILabel");
        Class colorCls = NSClassFromString(@"UIColor");
        Class fontCls = NSClassFromString(@"UIFont");
        Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
        if (!labelCls || !colorCls || !fontCls) return;

        CMFRect winBounds = ((CMFRect (*)(id, SEL))objc_msgSend)(window, NSSelectorFromString(@"bounds"));
        double totalW = (winBounds.width > 120.0) ? (winBounds.width - 16.0) : 360.0;
        double btnW = 76.0;
        CMFRect frame = { 8.0, 56.0, totalW - btnW - 4.0, 72.0 };
        CMFRect btnFrame = { 8.0 + totalW - btnW, 56.0, btnW, 72.0 };

        label = [labelCls new];
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(label, NSSelectorFromString(@"setFrame:"), frame);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(label, NSSelectorFromString(@"setTag:"), kTag);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(label, NSSelectorFromString(@"setNumberOfLines:"), 5);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(label, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);

        id bg = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.78);
        id fg = ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor"));
        id font = ((id (*)(id, SEL, double, double))objc_msgSend)(fontCls, NSSelectorFromString(@"monospacedSystemFontOfSize:weight:"), 9.0, 0.0);
        if (!font) {
            font = ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"systemFontOfSize:"), 9.0);
        }

        ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"setBackgroundColor:"), bg);
        ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"setTextColor:"), fg);
        if (font) ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"setFont:"), font);

        SEL layerSel = NSSelectorFromString(@"layer");
        if ([label respondsToSelector:layerSel]) {
            id layer = ((id (*)(id, SEL))objc_msgSend)(label, layerSel);
            if (layer) {
                ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setCornerRadius:"), 6.0);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, NSSelectorFromString(@"setMasksToBounds:"), YES);
            }
        }
        if (tapCls) {
            id tap = [tapCls new];
            ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_tapTarget(), @selector(handleCopyTap:));
            ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"addGestureRecognizer:"), tap);
        }
        ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"addSubview:"), label);

        btn = [labelCls new];
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(btn, NSSelectorFromString(@"setFrame:"), btnFrame);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTag:"), kBtnTag);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setNumberOfLines:"), 2);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTextAlignment:"), 1);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(btn, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);
        id btnBg = ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.15, 0.35, 0.75, 0.85);
        ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setBackgroundColor:"), btnBg);
        ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setTextColor:"), fg);
        if (font) ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setFont:"), font);
        if ([btn respondsToSelector:layerSel]) {
            id layer = ((id (*)(id, SEL))objc_msgSend)(btn, layerSel);
            if (layer) {
                ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setCornerRadius:"), 6.0);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, NSSelectorFromString(@"setMasksToBounds:"), YES);
            }
        }
        if (tapCls) {
            id tap2 = [tapCls new];
            ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap2, NSSelectorFromString(@"addTarget:action:"), cmf_tapTarget(), @selector(handleFixTap:));
            ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"addGestureRecognizer:"), tap2);
        }
        ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"addSubview:"), btn);
    }

    NSString *text = nil;
    @synchronized (cmf_recentLines()) {
        text = [cmf_recentLines() componentsJoinedByString:@"\n"];
    }
    ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"setText:"), text ?: @"");
    ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"bringSubviewToFront:"), label);

    if (btn) {
        NSString *btnText = [NSString stringWithFormat:@"Fix:%d\nDM:%@", gFixMode, gDisableDepthMask ? @"OFF" : @"ON"];
        ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setText:"), btnText);
        ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"bringSubviewToFront:"), btn);
    }
}

static void cmf_diag(NSString *msg) {
    if (!msg) return;
    os_log_info(cmf_log(), "%{public}@", msg);

    @synchronized (cmf_allLines()) {
        NSMutableArray<NSString *> *all = cmf_allLines();
        [all addObject:msg];
        while (all.count > 200) {
            [all removeObjectAtIndex:0];
        }
    }

    @synchronized (cmf_recentLines()) {
        NSMutableArray<NSString *> *lines = cmf_recentLines();
        [lines addObject:msg];
        while (lines.count > 4) {
            [lines removeObjectAtIndex:0];
        }
    }

    NSString *line = [msg stringByAppendingString:@"\n"];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = cmf_logPath();
    if (data && path) {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        } else {
            [data writeToFile:path atomically:YES];
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}

static NSURL *cmf_localStoreURL(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:@"MemojiStore"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [NSURL fileURLWithPath:dir];
}

static NSString *cmf_inspectPixelBuffer(void *pb) {
    if (!pb) return @"buf=NULL";

    typedef size_t (*FnSize)(void *);
    typedef uint32_t (*FnFmt)(void *);
    typedef int (*FnLock)(void *, uint64_t);
    typedef void *(*FnBase)(void *);

    static FnSize pGetW, pGetH, pGetBPR;
    static FnFmt pGetFmt;
    static FnLock pLock, pUnlock;
    static FnBase pBase;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pGetW = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetWidth");
        pGetH = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetHeight");
        pGetBPR = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetBytesPerRow");
        pGetFmt = (FnFmt)dlsym(RTLD_DEFAULT, "CVPixelBufferGetPixelFormatType");
        pLock = (FnLock)dlsym(RTLD_DEFAULT, "CVPixelBufferLockBaseAddress");
        pUnlock = (FnLock)dlsym(RTLD_DEFAULT, "CVPixelBufferUnlockBaseAddress");
        pBase = (FnBase)dlsym(RTLD_DEFAULT, "CVPixelBufferGetBaseAddress");
    });

    if (!pGetW || !pGetH || !pGetBPR || !pLock || !pUnlock || !pBase) return @"cvSymMissing";

    size_t w = pGetW(pb);
    size_t h = pGetH(pb);
    size_t bpr = pGetBPR(pb);
    uint32_t fmt = pGetFmt ? pGetFmt(pb) : 0;

    int nonZero = 0;
    int alphaNonZero = 0;
    int samples = 0;
    if (pLock(pb, 1) == 0) {
        const uint8_t *base = (const uint8_t *)pBase(pb);
        if (base && w > 0 && h > 0 && bpr >= w * 4) {
            size_t stepY = (h > 40) ? (h / 40) : 1;
            size_t stepX = (w > 40) ? (w / 40) : 1;
            for (size_t y = 0; y < h; y += stepY) {
                const uint32_t *row = (const uint32_t *)(base + y * bpr);
                for (size_t x = 0; x < w; x += stepX) {
                    uint32_t px = row[x];
                    samples++;
                    if (px != 0) nonZero++;
                    if ((px & 0xFF000000u) != 0) alphaNonZero++;
                }
            }
        }
        pUnlock(pb, 1);
    }

    return [NSString stringWithFormat:@"%zux%zu nz=%d/%d a=%d", w, h, nonZero, samples, alphaNonZero];
}

#pragma mark - Replacement implementations

static BOOL cmf_cloudKitMirroringEnabled(id self, SEL _cmd) {
    return NO;
}

static id cmf_localConfiguration(id self, SEL _cmd, id daemonClient, id environment) {
    Class cfgCls = NSClassFromString(@"AVTCoreDataPersistentStoreConfiguration");
    Class envCls = NSClassFromString(@"AVTUIEnvironment");
    SEL localSel = NSSelectorFromString(@"localConfigurationWithStoreLocation:environment:");
    if (cfgCls && [cfgCls respondsToSelector:localSel]) {
        id env = environment;
        if (!env && envCls && [envCls respondsToSelector:@selector(defaultEnvironment)]) {
            env = [envCls defaultEnvironment];
        }
        id cfg = [cfgCls localConfigurationWithStoreLocation:cmf_localStoreURL() environment:env];
        cmf_diag([NSString stringWithFormat:@"store->local cfg=%@", cfg ? NSStringFromClass([cfg class]) : @"nil"]);
        return cfg;
    }
    cmf_diag(@"store->local FAILED");
    return nil;
}

static NSURL *cmf_storeLocationClass(id self, SEL _cmd, id domainID, id environment) {
    return cmf_localStoreURL();
}

static NSURL *cmf_storeLocationInstance(id self, SEL _cmd) {
    return cmf_localStoreURL();
}

static void (*orig_setEnableDepthMask)(id self, SEL _cmd, BOOL enable, BOOL flipped) = NULL;
static void cmf_setEnableDepthMask(id self, SEL _cmd, BOOL enable, BOOL flipped) {
    gLastRenderer = self;
    BOOL effEnable = gDisableDepthMask ? NO : enable;
    BOOL effFlip = gDisableDepthMask ? NO : flipped;
    if (orig_setEnableDepthMask) {
        orig_setEnableDepthMask(self, _cmd, effEnable, effFlip);
    }
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;

static NSString *cmf_nodeSummary(id node) {
    if (!node) return @"nil";
    NSMutableString *s = [NSMutableString stringWithString:[node description]];
    if ([node respondsToSelector:@selector(childNodes)]) {
        for (id ch in [node childNodes]) {
            [s appendFormat:@"\n  ch:%@", [ch description]];
            if ([ch respondsToSelector:@selector(childNodes)]) {
                for (id gch in [ch childNodes]) {
                    [s appendFormat:@"\n    gch:%@", [gch description]];
                }
            }
        }
    }
    return s;
}

static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    NSString *effectID = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")])
        ? [puppet effectID] : nil;
    if (effectID) gLastEffectID = [effectID copy];
    gTraceNextFrames = 5;
    id origRenderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;
    if (origRenderer) gLastRenderer = origRenderer;

    SEL getAvatarSel = NSSelectorFromString(@"avatar");
    id origAvatar = (origRenderer && [origRenderer respondsToSelector:getAvatarSel]) ? [origRenderer avatar] : nil;
    cmf_diag([NSString stringWithFormat:@"create id=%@ origAv=%@", effectID, origAvatar ? NSStringFromClass([origAvatar class]) : @"nil"]);
    return origRenderer;
}

static double cmf_readNumberProp(id obj, const char *selName) {
    if (!obj) return -999.0;
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    Method m = class_getInstanceMethod([obj class], sel);
    if (!m) return -999.0;
    const char *enc = method_getTypeEncoding(m);
    if (enc && enc[0] == 'f') {
        return (double)((float (*)(id, SEL))objc_msgSend)(obj, sel);
    }
    return ((double (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void cmf_writeNumberProp(id obj, const char *selName, double val) {
    if (!obj) return;
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    Method m = class_getInstanceMethod([obj class], sel);
    if (!m) return;
    const char *enc = method_getTypeEncoding(m);
    // e.g. v20@0:8f16 vs v24@0:8d16
    if (enc && strchr(enc, 'f') && !strchr(enc, 'd')) {
        ((void (*)(id, SEL, float))objc_msgSend)(obj, sel, (float)val);
    } else {
        ((void (*)(id, SEL, double))objc_msgSend)(obj, sel, val);
    }
}

static IMP orig_setFocalLength = NULL;
static BOOL gSetFLLockedFloat = NO;
static BOOL gSetFLChecked = NO;
static NSMutableDictionary<NSString *, NSDictionary *> *gSavedCamProps = nil;

static void cmf_saveCameraDefaults(id cam) {
    if (!cam) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ gSavedCamProps = [NSMutableDictionary dictionary]; });
    NSString *key = [NSString stringWithFormat:@"%p", cam];
    @synchronized (gSavedCamProps) {
        if (!gSavedCamProps[key]) {
            double fl = cmf_readNumberProp(cam, "focalLength");
            double fov = cmf_readNumberProp(cam, "fieldOfView");
            double sh = cmf_readNumberProp(cam, "sensorHeight");
            double zn = cmf_readNumberProp(cam, "zNear");
            double zf = cmf_readNumberProp(cam, "zFar");
            gSavedCamProps[key] = @{ @"fl": @(fl), @"fov": @(fov) };
            cmf_diag([NSString stringWithFormat:@"CAM_DEF %@ fl=%.4f fov=%.4f sh=%.4f zN=%.4f zF=%.2f",
                      [cam description], fl, fov, sh, zn, zf]);
        }
    }
}

static void cmf_restoreCameraDefaults(id cam) {
    if (!cam || !gSavedCamProps) return;
    NSDictionary *saved = nil;
    @synchronized (gSavedCamProps) {
        saved = gSavedCamProps[[NSString stringWithFormat:@"%p", cam]];
    }
    if (!saved) return;
    if (orig_setFocalLength && saved[@"fl"]) {
        double fl = [saved[@"fl"] doubleValue];
        if (gSetFLLockedFloat) ((void (*)(id, SEL, float))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), (float)fl);
        else ((void (*)(id, SEL, double))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), fl);
    }
    if (saved[@"fov"]) {
        cmf_writeNumberProp(cam, "setFieldOfView:", [saved[@"fov"] doubleValue]);
    }
}

static void cmf_centerRootJoint(id renderer) {
    if (!renderer) return;
    id av = [renderer respondsToSelector:@selector(avatar)] ? [renderer avatar] : nil;
    id avN = (av && [av respondsToSelector:@selector(avatarNode)]) ? [av avatarNode] : nil;
    if (!avN || ![avN respondsToSelector:@selector(childNodes)]) return;
    for (id ch in [avN childNodes]) {
        if ([[ch description] containsString:@"'skeleton'"] && [ch respondsToSelector:@selector(childNodes)]) {
            for (id jnt in [ch childNodes]) {
                SEL simdSel = NSSelectorFromString(@"setSimdPosition:");
                if ([jnt respondsToSelector:simdSel]) {
                    CMFSimd3 p = { 0.0f, 10.0f, 0.0f };
                    ((void (*)(id, SEL, CMFSimd3))objc_msgSend)(jnt, simdSel, p);
                } else {
                    SEL posSel = NSSelectorFromString(@"setPosition:");
                    Method pm = class_getInstanceMethod([jnt class], posSel);
                    const char *penc = pm ? method_getTypeEncoding(pm) : "";
                    if (penc && strstr(penc, "fff")) {
                        CMFVec3 p = { 0.0f, 10.0f, 0.0f };
                        ((void (*)(id, SEL, CMFVec3))objc_msgSend)(jnt, posSel, p);
                    }
                }
            }
        }
    }
}

static void cmf_setFocalLength_d(id self, SEL _cmd, double val) {
    cmf_saveCameraDefaults(self);
    static int flLogs = 0;
    if (flLogs < 6) {
        flLogs++;
        cmf_diag([NSString stringWithFormat:@"setFL(d) %.4f mode=%d on %@", val, gFixMode, [self description]]);
    }
    if (gFixMode != 0) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, double))orig_setFocalLength)(self, _cmd, val);
}

static void cmf_setFocalLength_f(id self, SEL _cmd, float val) {
    cmf_saveCameraDefaults(self);
    static int flLogs = 0;
    if (flLogs < 6) {
        flLogs++;
        cmf_diag([NSString stringWithFormat:@"setFL(f) %.4f mode=%d on %@", val, gFixMode, [self description]]);
    }
    if (gFixMode != 0) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, float))orig_setFocalLength)(self, _cmd, val);
}

static double (*orig_focalLengthForFrame)(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) = NULL;
static double cmf_focalLengthForFrame(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) {
    double fl = orig_focalLengthForFrame ? orig_focalLengthForFrame(self, _cmd, frame, size, ifOri) : 26.0;
    static int logs = 0;
    if (logs < 4) {
        logs++;
        cmf_diag([NSString stringWithFormat:@"JFX_fl=%.4f size=(%.0f,%.0f)", fl, size.width, size.height]);
    }
    return fl;
}

static void (*orig_applyHeadPose)(id self, SEL _cmd, id trackingInfo, BOOL gaze, id pov) = NULL;
static void cmf_applyHeadPose(id self, SEL _cmd, id trackingInfo, BOOL gaze, id pov) {
    if (orig_applyHeadPose) {
        orig_applyHeadPose(self, _cmd, trackingInfo, gaze, pov);
    }
}

static BOOL (*orig_setupHeadPose)(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) = NULL;
static BOOL cmf_setupHeadPose(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) {
    if (renderer) gLastRenderer = renderer;
    BOOL ok = orig_setupHeadPose ? orig_setupHeadPose(self, _cmd, frame, renderer, capOri, ifOri, isInit) : NO;
    if (gTraceNextFrames > 0 && renderer) {
        id av = [renderer respondsToSelector:@selector(avatar)] ? [renderer avatar] : nil;
        id avN = (av && [av respondsToSelector:@selector(avatarNode)]) ? [av avatarNode] : nil;
        id pov = [renderer respondsToSelector:@selector(pointOfView)] ? [renderer pointOfView] : nil;
        cmf_diag([NSString stringWithFormat:@"POSE ok=%d avN=%@ pov=%@", ok ? 1 : 0,
                  avN ? [avN description] : @"nil", pov ? [pov description] : @"nil"]);
    }
    return ok;
}

static BOOL cmf_quickCheckNonZero(void *pb) {
    if (!pb) return NO;
    typedef size_t (*FnSize)(void *);
    typedef int (*FnLock)(void *, uint64_t);
    typedef void *(*FnBase)(void *);
    static FnSize pGetW, pGetH, pGetBPR;
    static FnLock pLock, pUnlock;
    static FnBase pBase;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pGetW = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetWidth");
        pGetH = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetHeight");
        pGetBPR = (FnSize)dlsym(RTLD_DEFAULT, "CVPixelBufferGetBytesPerRow");
        pLock = (FnLock)dlsym(RTLD_DEFAULT, "CVPixelBufferLockBaseAddress");
        pUnlock = (FnLock)dlsym(RTLD_DEFAULT, "CVPixelBufferUnlockBaseAddress");
        pBase = (FnBase)dlsym(RTLD_DEFAULT, "CVPixelBufferGetBaseAddress");
    });
    if (!pGetW || !pGetH || !pGetBPR || !pLock || !pUnlock || !pBase) return NO;
    size_t w = pGetW(pb), h = pGetH(pb), bpr = pGetBPR(pb);
    if (w == 0 || h == 0 || bpr < w * 4) return NO;
    BOOL hit = NO;
    if (pLock(pb, 1) == 0) {
        const uint8_t *base = (const uint8_t *)pBase(pb);
        if (base) {
            size_t ys[3] = { h / 4, h / 2, (h * 3) / 4 };
            size_t xs[3] = { w / 4, w / 2, (w * 3) / 4 };
            for (int iy = 0; iy < 3 && !hit; iy++) {
                const uint32_t *row = (const uint32_t *)(base + ys[iy] * bpr);
                for (int ix = 0; ix < 3; ix++) {
                    if (row[xs[ix]] != 0) { hit = YES; break; }
                }
            }
        }
        pUnlock(pb, 1);
    }
    return hit;
}

static void (*orig_renderAnimoji)(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) = NULL;
static void cmf_renderAnimoji(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) {
    if (renderer) gLastRenderer = renderer;
    static int count = 0;
    static CFAbsoluteTime lastInspect = 0;
    count++;
    int curCount = count;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL periodic = (curCount <= 2) || ((now - lastInspect) > 2.0);
    if (periodic) lastInspect = now;

    if (!orig_renderAnimoji) return;

    void (^origBlock)(void *) = (void (^)(void *))completion;
    void (^wrapped)(void *) = ^(void *pixelBuffer) {
        BOOL hit = cmf_quickCheckNonZero(pixelBuffer);
        if (periodic || hit || gTraceNextFrames > 0) {
            NSString *pxInfo = cmf_inspectPixelBuffer(pixelBuffer);
            BOOL dm = (renderer && [renderer respondsToSelector:NSSelectorFromString(@"enableDepthMask")])
                ? ((BOOL (*)(id, SEL))objc_msgSend)(renderer, NSSelectorFromString(@"enableDepthMask")) : NO;
            BOOL hr = (renderer && [renderer respondsToSelector:@selector(hasRenderableObjects)])
                ? [renderer hasRenderableObjects] : NO;
            BOOL ar = (renderer && [renderer respondsToSelector:@selector(arMode)])
                ? [renderer arMode] : NO;
            cmf_diag([NSString stringWithFormat:@"%@rnd#%d f=%d dm=%d hr=%d ar=%d %@",
                      hit ? @"HIT! " : @"", curCount, gFixMode, dm ? 1 : 0, hr ? 1 : 0, ar ? 1 : 0, pxInfo]);
        }
        if (origBlock) origBlock(pixelBuffer);
    };
    orig_renderAnimoji(self, _cmd, renderer, pts, frame, depthData, wrapped);
}

static id cmf_depthTextureForDevice(id device, NSUInteger w, NSUInteger h) {
    static id cachedTex = nil;
    static NSUInteger cachedW = 0, cachedH = 0;
    if (cachedTex && cachedW == w && cachedH == h) return cachedTex;
    if (!device || w == 0 || h == 0) return nil;

    Class descCls = NSClassFromString(@"MTLTextureDescriptor");
    if (!descCls || ![descCls respondsToSelector:@selector(texture2DDescriptorWithPixelFormat:width:height:mipmapped:)]) return nil;
    id desc = [descCls texture2DDescriptorWithPixelFormat:252 width:w height:h mipmapped:NO]; // MTLPixelFormatDepth32Float
    if (!desc) return nil;
    [desc setStorageMode:2]; // MTLStorageModePrivate
    [desc setUsage:4];       // MTLTextureUsageRenderTarget
    id tex = [device newTextureWithDescriptor:desc];
    if (tex) {
        cachedTex = tex;
        cachedW = w;
        cachedH = h;
    }
    return tex;
}

static void cmf_dumpTree(id node, int depth, int *budget, NSMutableArray<NSString *> *out) {
    if (!node || depth > 4 || *budget <= 0) return;
    (*budget)--;
    BOOL hid = [node respondsToSelector:@selector(isHidden)] ? [node isHidden] : NO;
    id geo = [node respondsToSelector:@selector(geometry)] ? [node geometry] : nil;
    id mdl = [node respondsToSelector:@selector(model)] ? [node model] : nil;
    [out addObject:[NSString stringWithFormat:@"%*s%@ h=%d g=%@ m=%@",
                    depth * 2, "", [node description], hid ? 1 : 0,
                    geo ? NSStringFromClass([geo class]) : @"-",
                    mdl ? NSStringFromClass([mdl class]) : @"-"]];
    if ([node respondsToSelector:@selector(childNodes)]) {
        for (id ch in [node childNodes]) {
            cmf_dumpTree(ch, depth + 1, budget, out);
        }
    }
}

static void (*orig_renderAtTime)(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) = NULL;
static void cmf_renderAtTime(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) {
    Class avtCls = NSClassFromString(@"AVTRenderer");
    if (avtCls && ![self isKindOfClass:avtCls]) {
        if (orig_renderAtTime) orig_renderAtTime(self, _cmd, time, viewport, cmdBuf, passDesc);
        return;
    }

    static int rCount = 0;
    static BOOL dumpedWorld = NO;
    rCount++;
    int cur = rCount;

    if (!dumpedWorld && cur >= 2) {
        dumpedWorld = YES;
        Class camCls = NSClassFromString(@"VFXCamera");
        if (camCls && !gSetFLChecked) {
            gSetFLChecked = YES;
            Method mfl = class_getInstanceMethod(camCls, NSSelectorFromString(@"setFocalLength:"));
            const char *enc = mfl ? method_getTypeEncoding(mfl) : "";
            cmf_diag([NSString stringWithFormat:@"VFXCamera setFL enc=%s", enc ? enc : "nil"]);
        }
        id pov = [self respondsToSelector:@selector(pointOfView)] ? [self pointOfView] : nil;
        SEL camSel = NSSelectorFromString(@"camera");
        id cam = (pov && [pov respondsToSelector:camSel]) ? ((id (*)(id, SEL))objc_msgSend)(pov, camSel) : nil;
        if (cam) {
            cmf_diag([NSString stringWithFormat:@"CAM_NOW fl=%.4f fov=%.4f sh=%.4f zN=%.4f zF=%.2f",
                      cmf_readNumberProp(cam, "focalLength"),
                      cmf_readNumberProp(cam, "fieldOfView"),
                      cmf_readNumberProp(cam, "sensorHeight"),
                      cmf_readNumberProp(cam, "zNear"),
                      cmf_readNumberProp(cam, "zFar")]);
        }
    }

    if (gPendingFixApply) {
        gPendingFixApply = NO;
        id pov = [self respondsToSelector:@selector(pointOfView)] ? [self pointOfView] : nil;
        SEL camSel = NSSelectorFromString(@"camera");
        id cam = (pov && [pov respondsToSelector:camSel]) ? ((id (*)(id, SEL))objc_msgSend)(pov, camSel) : nil;
        cmf_restoreCameraDefaults(cam);

        if (gFixMode == 1 || gFixMode == 3 || gFixMode == 4 || gFixMode == 5) {
            if ([self respondsToSelector:@selector(_implementCEKWorkaroundIfNeeded)]) {
                [self _implementCEKWorkaroundIfNeeded];
            }
            if ([self respondsToSelector:@selector(setArMode:)]) {
                [self setArMode:NO];
            }
        } else if (gFixMode == 2 || gFixMode == 0) {
            if ([self respondsToSelector:@selector(setArMode:)]) [self setArMode:YES];
            if ([self respondsToSelector:@selector(setEnableDepthMask:withFlippedDepth:)]) {
                [self setEnableDepthMask:!gDisableDepthMask withFlippedDepth:!gDisableDepthMask];
            }
        }

        pov = [self respondsToSelector:@selector(pointOfView)] ? [self pointOfView] : nil;
        cam = (pov && [pov respondsToSelector:camSel]) ? ((id (*)(id, SEL))objc_msgSend)(pov, camSel) : nil;
        cmf_restoreCameraDefaults(cam);
    }

    if (gFixMode == 4 || gFixMode == 5) {
        cmf_centerRootJoint(self);
    }

    if (gTraceNextFrames > 0) {
        gTraceNextFrames--;
        id pov = [self respondsToSelector:@selector(pointOfView)] ? [self pointOfView] : nil;
        SEL camSel = NSSelectorFromString(@"camera");
        id cam = (pov && [pov respondsToSelector:camSel]) ? ((id (*)(id, SEL))objc_msgSend)(pov, camSel) : nil;
        cmf_diag([NSString stringWithFormat:@"DRAW#%d f=%d pov=%@ fl=%.3f fov=%.3f", cur, gFixMode,
                  pov ? [pov description] : @"nil",
                  cmf_readNumberProp(cam, "focalLength"),
                  cmf_readNumberProp(cam, "fieldOfView")]);
    }

    if (gFixMode == 3 || gFixMode == 5) {
        Class vfxTx = NSClassFromString(@"VFXTransaction");
        if (vfxTx && [vfxTx respondsToSelector:@selector(flush)]) [vfxTx flush];
        if ([self respondsToSelector:@selector(updateAtTime:)]) [self updateAtTime:time];
        if (gFixMode == 5 && [self respondsToSelector:@selector(renderWithViewport:commandBuffer:passDescriptor:)]) {
            [self renderWithViewport:viewport commandBuffer:cmdBuf passDescriptor:passDesc];
            return;
        }
        if ([self respondsToSelector:@selector(_cek_renderAtTime:enableAntialiasing:viewport:commandBuffer:passDescriptor:)]) {
            [self _cek_renderAtTime:time enableAntialiasing:NO viewport:viewport commandBuffer:cmdBuf passDescriptor:passDesc];
            return;
        }
    }

    if (orig_renderAtTime) {
        orig_renderAtTime(self, _cmd, time, viewport, cmdBuf, passDesc);
    }
}

#pragma mark - Helpers

static BOOL cmf_replaceClassMethod(const char *className, const char *selName, IMP newImp) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:className]);
    if (!cls) return NO;
    Method m = class_getClassMethod(cls, NSSelectorFromString([NSString stringWithUTF8String:selName]));
    if (!m) return NO;
    method_setImplementation(m, newImp);
    return YES;
}

static BOOL cmf_replaceInstanceMethod(const char *className, const char *selName, IMP newImp, IMP *origOut) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:className]);
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, NSSelectorFromString([NSString stringWithUTF8String:selName]));
    if (!m) return NO;
    IMP prev = method_setImplementation(m, newImp);
    if (origOut) *origOut = prev;
    return YES;
}

__attribute__((constructor))
static void ClipsMemojiFixInit(void) {
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarKit.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarPersistence.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarUI.framework"] load];

    NSMutableArray<NSString *> *miss = [NSMutableArray array];
    int ok = 0;

    if (cmf_replaceClassMethod("AVTCoreDataCloudKitMirroringConfiguration", "cloudKitMirroringEnabled", (IMP)cmf_cloudKitMirroringEnabled)) ok++; else [miss addObject:@"ck"];
    if (cmf_replaceClassMethod("AVTCoreDataPersistentStoreConfiguration", "remoteConfigurationWithDaemonClient:environment:", (IMP)cmf_localConfiguration)) ok++; else [miss addObject:@"cfg"];
    if (cmf_replaceClassMethod("AVTArchiverBasedStoreBackend", "storeLocationForDomainIdentifier:environment:", (IMP)cmf_storeLocationClass)) ok++; else [miss addObject:@"locC"];
    if (cmf_replaceInstanceMethod("AVTUIEnvironment", "storeLocation", (IMP)cmf_storeLocationInstance, NULL)) ok++; else [miss addObject:@"locI"];
    if (cmf_replaceInstanceMethod("AVTUIEnvironment", "imageStoreLocation", (IMP)cmf_storeLocationInstance, NULL)) ok++; else [miss addObject:@"imgL"];
    if (cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer", "createNewRendererForPuppet:", (IMP)cmf_createNewRendererForPuppet, (IMP *)&orig_createNewRendererForPuppet)) ok++; else [miss addObject:@"ren"];
    if (cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer", "setupHeadPoseAndBlendShapesForFrame:forRenderer:captureOrientation:interfaceOrientation:isInitialSetup:", (IMP)cmf_setupHeadPose, (IMP *)&orig_setupHeadPose)) ok++; else [miss addObject:@"pose"];
    if (cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer", "renderAnimoji:withPresentationTime:frame:depthData:completionBlock:", (IMP)cmf_renderAnimoji, (IMP *)&orig_renderAnimoji)) ok++; else [miss addObject:@"rnd"];
    if (cmf_replaceInstanceMethod("AVTRenderer", "setEnableDepthMask:withFlippedDepth:", (IMP)cmf_setEnableDepthMask, (IMP *)&orig_setEnableDepthMask)) ok++; else [miss addObject:@"dm"];
    if (cmf_replaceInstanceMethod("AVTRenderer", "renderAtTime:viewport:commandBuffer:passDescriptor:", (IMP)cmf_renderAtTime, (IMP *)&orig_renderAtTime)) ok++; else [miss addObject:@"scn"];
    if (cmf_replaceInstanceMethod("AVTAvatar", "applyHeadPoseWithTrackingInfo:gazeCorrection:pointOfView:", (IMP)cmf_applyHeadPose, (IMP *)&orig_applyHeadPose)) ok++; else [miss addObject:@"hp"];
    if (cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer", "JFX_focalLengthForFrame:workingSize:interfaceOrientation:", (IMP)cmf_focalLengthForFrame, (IMP *)&orig_focalLengthForFrame)) ok++; else [miss addObject:@"jfl"];

    Class vfxCamCls = NSClassFromString(@"VFXCamera");
    if (vfxCamCls) {
        Method mfl = class_getInstanceMethod(vfxCamCls, NSSelectorFromString(@"setFocalLength:"));
        const char *enc = mfl ? method_getTypeEncoding(mfl) : "";
        if (enc && strchr(enc, 'f') && !strchr(enc, 'd')) {
            gSetFLLockedFloat = YES;
            if (cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_f, &orig_setFocalLength)) ok++; else [miss addObject:@"fl"];
        } else {
            gSetFLLockedFloat = NO;
            if (cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_d, &orig_setFocalLength)) ok++; else [miss addObject:@"fl"];
        }
    } else {
        [miss addObject:@"vfxCam"];
    }

    cmf_diag([NSString stringWithFormat:@"CMF hooks=%d/13 miss=[%@]", ok, [miss componentsJoinedByString:@","]]);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}
