#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

// Pure renegedae
// Pure C rect matching ARM64 CGRect ABI (4 doubles) so we only need -framework Foundation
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

// Safe dynamic declarations for Apple private frameworks
@interface NSObject (ClipsMemojiFixPrivate)
+ (id)localConfigurationWithStoreLocation:(id)location environment:(id)environment;
+ (id)defaultEnvironment;
+ (id)animojiNamed:(NSString *)name;
+ (NSArray *)animojiNames;
+ (id)renderer;
+ (void)flush;
- (NSString *)effectID;
- (NSData *)dataRepresentation;
- (id)avatar;
- (void)setAvatar:(id)avatar;
- (void)setFaceTracker:(id)faceTracker;
- (void)setEnableDepthMask:(BOOL)enable withFlippedDepth:(BOOL)flipped;
- (id)scene;
- (id)world;
- (id)rootNode;
- (id)parentNode;
- (NSArray *)childNodes;
- (id)avatarNode;
- (id)pointOfView;
- (BOOL)isHidden;
- (BOOL)hasRenderableObjects;
- (BOOL)arMode;
- (BOOL)isWarmingUp;
- (NSUInteger)renderMode;
- (NSUInteger)avt_antialiasingMode;
- (void)setAvt_antialiasingMode:(NSUInteger)mode;
- (void)updateAtTime:(double)time;
- (id)snapshotWithSize:(CMFSize)size;
- (void)renderWithViewport:(CMFRect)viewport commandBuffer:(id)cmdBuf passDescriptor:(id)passDesc;
- (void)_cek_renderAtTime:(double)time enableAntialiasing:(BOOL)aa viewport:(CMFRect)viewport commandBuffer:(id)cmdBuf passDescriptor:(id)passDesc;
- (void)_implementCEKWorkaroundIfNeeded;
- (id)depthAttachment;
- (id)texture;
- (NSUInteger)status;
- (NSError *)error;
- (void)addCompletedHandler:(void (^)(id))block;
@end

static BOOL gDisableDepthMask = NO;
static int gRenderTryMode = 0; // 0=orig, 1=VFX+renderWithViewport, 2=VFX+AA0+orig, 3=VFX+_cek
static __weak id gLastRenderer = nil;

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
- (void)handleDepthTap:(id)sender;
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

- (void)handleDepthTap:(id)sender {
    gRenderTryMode = (gRenderTryMode + 1) % 4;
    if (gRenderTryMode == 0) {
        gDisableDepthMask = !gDisableDepthMask;
        id r = gLastRenderer;
        if (r && [r respondsToSelector:@selector(setEnableDepthMask:withFlippedDepth:)]) {
            [r setEnableDepthMask:!gDisableDepthMask withFlippedDepth:!gDisableDepthMask];
        }
    }
    cmf_diag([NSString stringWithFormat:@"MODE Try=%d dm=%@", gRenderTryMode, gDisableDepthMask ? @"OFF" : @"ON"]);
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

        // Right-side Depth toggle label
        btn = [labelCls new];
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(btn, NSSelectorFromString(@"setFrame:"), btnFrame);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTag:"), kBtnTag);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setNumberOfLines:"), 2);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTextAlignment:"), 1); // NSTextAlignmentCenter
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
            ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap2, NSSelectorFromString(@"addTarget:action:"), cmf_tapTarget(), @selector(handleDepthTap:));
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
        NSString *btnText = [NSString stringWithFormat:@"Try:%d\nDM:%@", gRenderTryMode, gDisableDepthMask ? @"OFF" : @"ON"];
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

// Inspect CVPixelBuffer via dlsym so we don't need -framework CoreVideo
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

    if (!pGetW || !pGetH || !pGetBPR || !pLock || !pUnlock || !pBase) {
        return @"cvSymMissing";
    }

    size_t w = pGetW(pb);
    size_t h = pGetH(pb);
    size_t bpr = pGetBPR(pb);
    uint32_t fmt = pGetFmt ? pGetFmt(pb) : 0;

    int nonZero = 0;
    int alphaNonZero = 0;
    int samples = 0;
    if (pLock(pb, 1 /* kCVPixelBufferLock_ReadOnly */) == 0) {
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

    return [NSString stringWithFormat:@"%zux%zu fmt=0x%X nz=%d/%d a=%d", w, h, fmt, nonZero, samples, alphaNonZero];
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

static id cmf_loadBuiltinAnimoji(NSString *effectID) {
    if (effectID.length == 0) return nil;
    Class animojiCls = NSClassFromString(@"AVTAnimoji");
    SEL animojiNamedSel = NSSelectorFromString(@"animojiNamed:");
    if (!animojiCls || ![animojiCls respondsToSelector:animojiNamedSel]) return nil;

    id animoji = [animojiCls animojiNamed:effectID];
    if (!animoji) animoji = [animojiCls animojiNamed:effectID.lowercaseString];
    if (!animoji && [effectID containsString:@"."]) {
        NSString *tail = effectID.pathExtension;
        if (tail.length > 0) animoji = [animojiCls animojiNamed:tail.lowercaseString];
    }
    return animoji;
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;

static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    NSString *effectID = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")])
        ? [puppet effectID] : nil;
    NSUInteger dataLen = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"dataRepresentation")])
        ? [[puppet dataRepresentation] length] : 0;

    id origRenderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;
    if (origRenderer) gLastRenderer = origRenderer;

    SEL getAvatarSel = NSSelectorFromString(@"avatar");
    id origAvatar = (origRenderer && [origRenderer respondsToSelector:getAvatarSel]) ? [origRenderer avatar] : nil;
    if (origAvatar) {
        cmf_diag([NSString stringWithFormat:@"create id=%@ data=%lu origAv=%@", effectID, (unsigned long)dataLen, NSStringFromClass([origAvatar class])]);
        return origRenderer;
    }

    id animoji = cmf_loadBuiltinAnimoji(effectID);
    if (!animoji) {
        cmf_diag([NSString stringWithFormat:@"create id=%@ data=%lu origAv=nil animoji=NIL", effectID, (unsigned long)dataLen]);
        return origRenderer;
    }

    Class rendererCls = NSClassFromString(@"AVTRenderer");
    Class trackerCls = NSClassFromString(@"AVTFaceTracker");
    SEL rendererSel = NSSelectorFromString(@"renderer");
    SEL setAvatarSel = NSSelectorFromString(@"setAvatar:");
    SEL setTrackerSel = NSSelectorFromString(@"setFaceTracker:");
    SEL setDepthSel = NSSelectorFromString(@"setEnableDepthMask:withFlippedDepth:");

    if (rendererCls && [rendererCls respondsToSelector:rendererSel]) {
        id freshRenderer = [rendererCls renderer];
        if (freshRenderer) {
            gLastRenderer = freshRenderer;
            if ([freshRenderer respondsToSelector:setAvatarSel]) [freshRenderer setAvatar:animoji];
            if (trackerCls && [freshRenderer respondsToSelector:setTrackerSel]) [freshRenderer setFaceTracker:[[trackerCls alloc] init]];
            if ([freshRenderer respondsToSelector:setDepthSel]) [freshRenderer setEnableDepthMask:!gDisableDepthMask withFlippedDepth:!gDisableDepthMask];
            cmf_diag([NSString stringWithFormat:@"NEW id=%@ av=%@", effectID, NSStringFromClass([animoji class])]);
            return freshRenderer;
        }
    }
    return origRenderer;
}

static BOOL (*orig_setupHeadPose)(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) = NULL;
static BOOL cmf_setupHeadPose(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) {
    if (renderer) gLastRenderer = renderer;
    return orig_setupHeadPose ? orig_setupHeadPose(self, _cmd, frame, renderer, capOri, ifOri, isInit) : NO;
}

static void (*orig_renderAnimoji)(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) = NULL;
static void cmf_renderAnimoji(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) {
    if (renderer) gLastRenderer = renderer;
    static int count = 0;
    static CFAbsoluteTime lastInspect = 0;
    count++;
    int curCount = count;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL shouldInspect = (curCount <= 2) || ((now - lastInspect) > 2.0);
    if (shouldInspect) lastInspect = now;

    if (!shouldInspect || !orig_renderAnimoji) {
        if (orig_renderAnimoji) orig_renderAnimoji(self, _cmd, renderer, pts, frame, depthData, completion);
        return;
    }

    void (^origBlock)(void *) = (void (^)(void *))completion;
    void (^wrapped)(void *) = ^(void *pixelBuffer) {
        NSString *pxInfo = cmf_inspectPixelBuffer(pixelBuffer);
        BOOL dm = NO;
        if (renderer && [renderer respondsToSelector:NSSelectorFromString(@"enableDepthMask")]) {
            dm = ((BOOL (*)(id, SEL))objc_msgSend)(renderer, NSSelectorFromString(@"enableDepthMask"));
        }
        cmf_diag([NSString stringWithFormat:@"rnd#%d dm=%d %@", curCount, dm ? 1 : 0, pxInfo]);
        if (origBlock) origBlock(pixelBuffer);
    };
    orig_renderAnimoji(self, _cmd, renderer, pts, frame, depthData, wrapped);
}

static double cmf_readOpacity(id node) {
    if (!node) return -1.0;
    SEL sel = NSSelectorFromString(@"opacity");
    Method m = class_getInstanceMethod([node class], sel);
    if (!m) return -1.0;
    const char *enc = method_getTypeEncoding(m);
    if (enc && enc[0] == 'f') {
        return (double)((float (*)(id, SEL))objc_msgSend)(node, sel);
    }
    return ((double (*)(id, SEL))objc_msgSend)(node, sel);
}

static NSString *cmf_enc(Class cls, const char *selName) {
    Method m = class_getInstanceMethod(cls, NSSelectorFromString([NSString stringWithUTF8String:selName]));
    if (!m) return @"missing";
    const char *e = method_getTypeEncoding(m);
    return e ? [NSString stringWithUTF8String:e] : @"?";
}

static void (*orig_renderAtTime)(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) = NULL;
static void cmf_renderAtTime(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) {
    Class avtCls = NSClassFromString(@"AVTRenderer");
    if (avtCls && ![self isKindOfClass:avtCls]) {
        if (orig_renderAtTime) orig_renderAtTime(self, _cmd, time, viewport, cmdBuf, passDesc);
        return;
    }
    static int rCount = 0;
    static CFAbsoluteTime lastLog = 0;
    static BOOL dumpedMeta = NO;
    rCount++;
    int cur = rCount;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL shouldLog = (cur <= 2) || ((now - lastLog) > 3.0);
    if (shouldLog) lastLog = now;

    if (!dumpedMeta) {
        dumpedMeta = YES;
        Class vfxTx = NSClassFromString(@"VFXTransaction");
        BOOL hasRen = [self respondsToSelector:@selector(hasRenderableObjects)] ? [self hasRenderableObjects] : NO;
        BOOL arM = [self respondsToSelector:@selector(arMode)] ? [self arMode] : NO;
        BOOL warm = [self respondsToSelector:@selector(isWarmingUp)] ? [self isWarmingUp] : NO;
        NSUInteger rMode = [self respondsToSelector:@selector(renderMode)] ? [self renderMode] : 99;
        id world = [self respondsToSelector:@selector(world)] ? [self world] : nil;

        id av = [self respondsToSelector:@selector(avatar)] ? [self avatar] : nil;
        id avNode = (av && [av respondsToSelector:@selector(avatarNode)]) ? [av avatarNode] : nil;
        double avOp = cmf_readOpacity(avNode);

        NSString *encOrig = cmf_enc([self class], "renderAtTime:viewport:commandBuffer:passDescriptor:");
        NSString *encCek = cmf_enc([self class], "_cek_renderAtTime:enableAntialiasing:viewport:commandBuffer:passDescriptor:");
        NSString *encVfx = cmf_enc([self class], "renderWithViewport:commandBuffer:passDescriptor:");

        cmf_diag([NSString stringWithFormat:@"VFX world=%@ hasRen=%d ar=%d warm=%d rMode=%lu op=%.2f vfxFlush=%d",
                  world ? NSStringFromClass([world class]) : @"nil",
                  hasRen ? 1 : 0, arM ? 1 : 0, warm ? 1 : 0, (unsigned long)rMode, avOp,
                  (vfxTx && [vfxTx respondsToSelector:@selector(flush)]) ? 1 : 0]);
        cmf_diag([NSString stringWithFormat:@"ENC orig=%@ cek=%@ vfx=%@", encOrig, encCek, encVfx]);
    }

    if (shouldLog && cmdBuf && [cmdBuf respondsToSelector:@selector(addCompletedHandler:)]) {
        [cmdBuf addCompletedHandler:^(id buf) {
            NSUInteger st = [buf respondsToSelector:@selector(status)] ? [buf status] : 0;
            NSError *err = [buf respondsToSelector:@selector(error)] ? [buf error] : nil;
            if (err || st != 4) {
                cmf_diag([NSString stringWithFormat:@"mtl#%d st=%lu err=%@", cur, (unsigned long)st, err ? err.localizedDescription : @"none"]);
            }
        }];
    }

    Class vfxTx = NSClassFromString(@"VFXTransaction");
    int mode = gRenderTryMode;
    if (mode == 1) {
        if (vfxTx && [vfxTx respondsToSelector:@selector(flush)]) [vfxTx flush];
        if ([self respondsToSelector:@selector(updateAtTime:)]) [self updateAtTime:time];
        if ([self respondsToSelector:@selector(renderWithViewport:commandBuffer:passDescriptor:)]) {
            [self renderWithViewport:viewport commandBuffer:cmdBuf passDescriptor:passDesc];
            return;
        }
    } else if (mode == 2) {
        if (vfxTx && [vfxTx respondsToSelector:@selector(flush)]) [vfxTx flush];
        if ([self respondsToSelector:@selector(updateAtTime:)]) [self updateAtTime:time];
        if ([self respondsToSelector:@selector(setAvt_antialiasingMode:)]) [self setAvt_antialiasingMode:0];
    } else if (mode == 3) {
        if (vfxTx && [vfxTx respondsToSelector:@selector(flush)]) [vfxTx flush];
        if ([self respondsToSelector:@selector(updateAtTime:)]) [self updateAtTime:time];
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

    typedef uint64_t (*FnVer)(void);
    FnVer pVer = (FnVer)dlsym(RTLD_DEFAULT, "AVTAvatarKitVersionNumber");
    uint64_t ver = pVer ? pVer() : 0;

    cmf_diag([NSString stringWithFormat:@"CMF hooks=%d/10 miss=[%@] avkVer=%llu",
              ok, [miss componentsJoinedByString:@","], (unsigned long long)ver]);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}
