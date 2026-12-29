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
static int gFixMode = 0; // 0=base, 1=CEK+arMode=NO, 2=animojiNamed+avatarDidChange, 3=depthAttachment
static BOOL gWantSnap = YES;
static __weak id gLastRenderer = nil;
static NSString *gLastEffectID = nil;
static id gPreviewImage = nil;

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
    gFixMode = (gFixMode + 1) % 4;
    gWantSnap = YES;
    id r = gLastRenderer;
    if (gFixMode == 1 && r) {
        if ([r respondsToSelector:@selector(_implementCEKWorkaroundIfNeeded)]) {
            [r _implementCEKWorkaroundIfNeeded];
        }
        if ([r respondsToSelector:@selector(setArMode:)]) {
            [r setArMode:NO];
        }
    } else if (gFixMode == 2 && r && gLastEffectID.length > 0) {
        Class animojiCls = NSClassFromString(@"AVTAnimoji");
        if (animojiCls && [animojiCls respondsToSelector:@selector(animojiNamed:)]) {
            id av = [animojiCls animojiNamed:gLastEffectID];
            if (av && [r respondsToSelector:@selector(setAvatar:)]) {
                [r setAvatar:av];
                if ([r respondsToSelector:@selector(avatarDidChange)]) {
                    [r avatarDidChange];
                }
            }
        }
    } else if (gFixMode == 0 && r) {
        gDisableDepthMask = !gDisableDepthMask;
        if ([r respondsToSelector:@selector(setArMode:)]) [r setArMode:YES];
        if ([r respondsToSelector:@selector(setEnableDepthMask:withFlippedDepth:)]) {
            [r setEnableDepthMask:!gDisableDepthMask withFlippedDepth:!gDisableDepthMask];
        }
    }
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
    const NSInteger kImgTag = 0xC119F3;
    id label = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kTag);
    id btn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kBtnTag);
    id imgView = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kImgTag);

    if (!label) {
        Class labelCls = NSClassFromString(@"UILabel");
        Class imgViewCls = NSClassFromString(@"UIImageView");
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

        if (imgViewCls) {
            CMFRect imgFrame = { 8.0, 134.0, 90.0, 120.0 };
            imgView = [imgViewCls new];
            ((void (*)(id, SEL, CMFRect))objc_msgSend)(imgView, NSSelectorFromString(@"setFrame:"), imgFrame);
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(imgView, NSSelectorFromString(@"setTag:"), kImgTag);
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(imgView, NSSelectorFromString(@"setContentMode:"), 1);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(imgView, NSSelectorFromString(@"setUserInteractionEnabled:"), NO);
            id imgBg = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.35);
            ((void (*)(id, SEL, id))objc_msgSend)(imgView, NSSelectorFromString(@"setBackgroundColor:"), imgBg);
            ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"addSubview:"), imgView);
        }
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
    if (imgView && gPreviewImage) {
        ((void (*)(id, SEL, id))objc_msgSend)(imgView, NSSelectorFromString(@"setImage:"), gPreviewImage);
        ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"bringSubviewToFront:"), imgView);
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

static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    NSString *effectID = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")])
        ? [puppet effectID] : nil;
    if (effectID) gLastEffectID = [effectID copy];
    gWantSnap = YES;

    id origRenderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;
    if (origRenderer) gLastRenderer = origRenderer;

    SEL getAvatarSel = NSSelectorFromString(@"avatar");
    id origAvatar = (origRenderer && [origRenderer respondsToSelector:getAvatarSel]) ? [origRenderer avatar] : nil;
    cmf_diag([NSString stringWithFormat:@"create id=%@ origAv=%@", effectID, origAvatar ? NSStringFromClass([origAvatar class]) : @"nil"]);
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
        BOOL dm = (renderer && [renderer respondsToSelector:NSSelectorFromString(@"enableDepthMask")])
            ? ((BOOL (*)(id, SEL))objc_msgSend)(renderer, NSSelectorFromString(@"enableDepthMask")) : NO;
        BOOL hr = (renderer && [renderer respondsToSelector:@selector(hasRenderableObjects)])
            ? [renderer hasRenderableObjects] : NO;
        BOOL ar = (renderer && [renderer respondsToSelector:@selector(arMode)])
            ? [renderer arMode] : NO;
        cmf_diag([NSString stringWithFormat:@"rnd#%d f=%d dm=%d hr=%d ar=%d %@", curCount, gFixMode, dm ? 1 : 0, hr ? 1 : 0, ar ? 1 : 0, pxInfo]);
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

static void (*orig_renderAtTime)(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) = NULL;
static void cmf_renderAtTime(id self, SEL _cmd, double time, CMFRect viewport, id cmdBuf, id passDesc) {
    Class avtCls = NSClassFromString(@"AVTRenderer");
    if (avtCls && ![self isKindOfClass:avtCls]) {
        if (orig_renderAtTime) orig_renderAtTime(self, _cmd, time, viewport, cmdBuf, passDesc);
        return;
    }

    static int rCount = 0;
    rCount++;
    int cur = rCount;

    if (gWantSnap && cur >= 3) {
        gWantSnap = NO;
        if ([self respondsToSelector:@selector(snapshotImageWithSize:)]) {
            CMFSize sz = { 120.0, 160.0 };
            id img = [self snapshotImageWithSize:sz];
            typedef NSData *(*FnPNG)(id);
            FnPNG pPNG = (FnPNG)dlsym(RTLD_DEFAULT, "UIImagePNGRepresentation");
            NSData *png = (img && pPNG) ? pPNG(img) : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                gPreviewImage = img;
                cmf_updateBannerOnMain();
            });
            cmf_diag([NSString stringWithFormat:@"SNAP img=%@ png=%luB", img ? @"OK" : @"nil", (unsigned long)png.length]);
        }
    }

    if (gFixMode == 3 && cmdBuf && passDesc) {
        id dev = [cmdBuf respondsToSelector:@selector(device)] ? [cmdBuf device] : nil;
        id dTex = cmf_depthTextureForDevice(dev, (NSUInteger)viewport.width, (NSUInteger)viewport.height);
        id da = [passDesc respondsToSelector:@selector(depthAttachment)] ? [passDesc depthAttachment] : nil;
        if (dTex && da) {
            [da setTexture:dTex];
            [da setLoadAction:2];
            [da setStoreAction:0];
            [da setClearDepth:1.0];
        }
    }

    if (cmdBuf && [cmdBuf respondsToSelector:@selector(addCompletedHandler:)] && (cur <= 2 || gFixMode == 3)) {
        static int errLogs = 0;
        if (errLogs < 8) {
            errLogs++;
            [cmdBuf addCompletedHandler:^(id buf) {
                NSUInteger st = [buf respondsToSelector:@selector(status)] ? [buf status] : 0;
                NSError *err = [buf respondsToSelector:@selector(error)] ? [buf error] : nil;
                if (err || st != 4) {
                    cmf_diag([NSString stringWithFormat:@"mtl#%d st=%lu err=%@", cur, (unsigned long)st, err ? err.localizedDescription : @"none"]);
                }
            }];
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

    cmf_diag([NSString stringWithFormat:@"CMF hooks=%d/10 miss=[%@]", ok, [miss componentsJoinedByString:@","]]);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}
