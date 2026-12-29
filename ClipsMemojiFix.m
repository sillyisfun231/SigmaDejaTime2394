#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

typedef struct {
    double x, y, width, height;
} CMFRect;

typedef struct {
    double width, height;
} CMFSize;

typedef float __attribute__((ext_vector_type(3))) CMFSimd3;
typedef struct {
    CMFSimd3 columns[3];
} CMFMat3;

@interface NSObject (ClipsMemojiFixPrivate)
+ (id)localConfigurationWithStoreLocation:(id)location environment:(id)environment;
+ (id)defaultEnvironment;
+ (id)animojiNamed:(NSString *)name;
+ (id)renderer;
- (NSString *)effectID;
- (id)avatar;
- (void)setAvatar:(id)avatar;
- (void)setFaceTracker:(id)faceTracker;
- (void)setEnableDepthMask:(BOOL)enable withFlippedDepth:(BOOL)flipped;
- (void)setArMode:(BOOL)arMode;
- (void)_implementCEKWorkaroundIfNeeded;
- (id)camera;
- (id)pointOfView;
- (id)renderer;
- (CMFMat3)intrinsics;
- (CMFSize)imageResolution;
@end

// 0 = AR (arMode=YES + real ARFrame focalLength)
// 1 = CM (arMode=NO  + real ARFrame focalLength)
// 2 = 33 (arMode=NO  + default 33.33mm)
static int gAlignMode = 0;
static __weak id gLastRenderer = nil;

static os_log_t cmf_log(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.clipsmemojifix", "tweak");
    });
    return log;
}

static NSMutableArray<NSString *> *cmf_allLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ lines = [NSMutableArray array]; });
    return lines;
}

static void cmf_updatePillsOnMain(void);

static void cmf_diag(NSString *msg) {
    if (!msg) return;
    os_log_info(cmf_log(), "%{public}@", msg);
    @synchronized (cmf_allLines()) {
        NSMutableArray *all = cmf_allLines();
        [all addObject:msg];
        while (all.count > 100) [all removeObjectAtIndex:0];
    }
}

@interface CMFDbgPill : NSObject
- (void)handleDbgTap:(id)sender;
- (void)handleModTap:(id)sender;
@end

@implementation CMFDbgPill
- (void)handleDbgTap:(id)sender {
    NSString *full = nil;
    @synchronized (cmf_allLines()) {
        full = [cmf_allLines() componentsJoinedByString:@"\n"];
    }
    Class pbCls = NSClassFromString(@"UIPasteboard");
    if (pbCls && full) {
        id pb = ((id (*)(id, SEL))objc_msgSend)(pbCls, NSSelectorFromString(@"generalPasteboard"));
        if (pb) ((void (*)(id, SEL, id))objc_msgSend)(pb, NSSelectorFromString(@"setString:"), full);
    }
}

- (void)handleModTap:(id)sender {
    gAlignMode = (gAlignMode + 1) % 3;
    id r = gLastRenderer;
    cmf_diag([NSString stringWithFormat:@"Switched mode=%d", gAlignMode]);
    dispatch_async(dispatch_get_main_queue(), ^{
        cmf_updatePillsOnMain();
    });
    (void)r;
}
@end

static CMFDbgPill *cmf_pillTarget(void) {
    static CMFDbgPill *t;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ t = [CMFDbgPill new]; });
    return t;
}

static id cmf_findKeyWindow(void) {
    Class uiAppCls = NSClassFromString(@"UIApplication");
    if (!uiAppCls) return nil;
    id app = ((id (*)(id, SEL))objc_msgSend)(uiAppCls, NSSelectorFromString(@"sharedApplication"));
    id win = nil;
    if ([app respondsToSelector:NSSelectorFromString(@"connectedScenes")]) {
        for (id s in ((id (*)(id, SEL))objc_msgSend)(app, NSSelectorFromString(@"connectedScenes"))) {
            if (![s respondsToSelector:NSSelectorFromString(@"windows")]) continue;
            for (id w in ((id (*)(id, SEL))objc_msgSend)(s, NSSelectorFromString(@"windows"))) {
                if ([w respondsToSelector:NSSelectorFromString(@"isKeyWindow")] &&
                    ((BOOL (*)(id, SEL))objc_msgSend)(w, NSSelectorFromString(@"isKeyWindow"))) {
                    return w;
                }
                if (!win) win = w;
            }
        }
    }
    return win;
}

static id cmf_makePill(double x, double y, double w, double h, NSInteger tag, NSString *title, SEL action) {
    Class labelCls = NSClassFromString(@"UILabel");
    Class colorCls = NSClassFromString(@"UIColor");
    Class fontCls = NSClassFromString(@"UIFont");
    Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
    if (!labelCls || !colorCls || !fontCls) return nil;

    CMFRect f = { x, y, w, h };
    id lbl = [labelCls new];
    ((void (*)(id, SEL, CMFRect))objc_msgSend)(lbl, NSSelectorFromString(@"setFrame:"), f);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTag:"), tag);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTextAlignment:"), 1);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(lbl, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setText:"), title);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setBackgroundColor:"),
        ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.45));
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setTextColor:"),
        ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor")));
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setFont:"),
        ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"systemFontOfSize:"), 9.0));
    if (tapCls) {
        id tap = [tapCls new];
        ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_pillTarget(), action);
        ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"addGestureRecognizer:"), tap);
    }
    return lbl;
}

static void cmf_updatePillsOnMain(void) {
    id win = cmf_findKeyWindow();
    if (!win) return;

    CMFRect winBounds = ((CMFRect (*)(id, SEL))objc_msgSend)(win, NSSelectorFromString(@"bounds"));
    double centerX = (winBounds.width > 120.0) ? (winBounds.width * 0.5) : 180.0;

    id dbg = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), 0xC119F1);
    if (!dbg) {
        dbg = cmf_makePill(centerX - 43.0, 56.0, 36.0, 18.0, 0xC119F1, @"DBG", @selector(handleDbgTap:));
        if (dbg) ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), dbg);
    }

    id mod = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), 0xC119F4);
    if (!mod) {
        mod = cmf_makePill(centerX - 3.0, 56.0, 46.0, 18.0, 0xC119F4, @"AR", @selector(handleModTap:));
        if (mod) ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), mod);
    }
    if (mod) {
        NSString *t = (gAlignMode == 0) ? @"M:AR" : ((gAlignMode == 1) ? @"M:CM" : @"M:33");
        ((void (*)(id, SEL, id))objc_msgSend)(mod, NSSelectorFromString(@"setText:"), t);
    }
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

#pragma mark - AvatarPersistence (eliminates 10s XPC hang / watchdog crash)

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
        return [cfgCls localConfigurationWithStoreLocation:cmf_localStoreURL() environment:env];
    }
    return nil;
}

static NSURL *cmf_storeLocationClass(id self, SEL _cmd, id domainID, id environment) {
    return cmf_localStoreURL();
}

static NSURL *cmf_storeLocationInstance(id self, SEL _cmd) {
    return cmf_localStoreURL();
}

#pragma mark - iOS 27 VFX / VFXCamera alignment & scale fixes

static double cmf_readNumberProp(id obj, const char *selName) {
    if (!obj) return 0.0;
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    Method m = class_getInstanceMethod([obj class], sel);
    if (!m) return 0.0;
    const char *enc = method_getTypeEncoding(m);
    if (enc && enc[0] == 'f') {
        return (double)((float (*)(id, SEL))objc_msgSend)(obj, sel);
    }
    return ((double (*)(id, SEL))objc_msgSend)(obj, sel);
}

static IMP orig_setFocalLength = NULL;
static BOOL gSetFLFloat = NO;
static _Thread_local BOOL gBlockClipsSetFL = NO;

static void cmf_applyFocalLength(id cam, double val) {
    if (!cam || !orig_setFocalLength || val < 1.0) return;
    if (gSetFLFloat) ((void (*)(id, SEL, float))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), (float)val);
    else ((void (*)(id, SEL, double))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), val);
}

static void cmf_setFocalLength_d(id self, SEL _cmd, double val) {
    if (gBlockClipsSetFL || gAlignMode == 2 || val < 1.0) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, double))orig_setFocalLength)(self, _cmd, val);
}

static void cmf_setFocalLength_f(id self, SEL _cmd, float val) {
    if (gBlockClipsSetFL || gAlignMode == 2 || val < 1.0f) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, float))orig_setFocalLength)(self, _cmd, val);
}

static double (*orig_focalLengthForFrame)(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) = NULL;
static double cmf_focalLengthForFrame(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) {
    if (gAlignMode == 2) {
        return 33.331;
    }

    double result = 24.0;
    id r = gLastRenderer ?: ([self respondsToSelector:@selector(renderer)] ? [self renderer] : nil);
    id pov = (r && [r respondsToSelector:@selector(pointOfView)]) ? [r pointOfView] : nil;
    id vfxCam = (pov && [pov respondsToSelector:@selector(camera)]) ? [pov camera] : nil;

    // Recompute focalLength directly from ARFrame.camera.intrinsics and write it with the right ABI (float vs double).
    if (frame && [frame respondsToSelector:@selector(camera)]) {
        id arCam = [frame camera];
        if (arCam && [arCam respondsToSelector:@selector(intrinsics)] && [arCam respondsToSelector:@selector(imageResolution)]) {
            CMFMat3 intr = [arCam intrinsics];
            CMFSize res = [arCam imageResolution];
            double fx = (double)intr.columns[0][0];
            double fy = (double)intr.columns[1][1];
            double fpx = (fy > 1.0) ? fy : fx;

            double sensorH = cmf_readNumberProp(vfxCam, "sensorHeight");
            if (sensorH < 1.0 || sensorH > 100.0) sensorH = 24.0;

            if (fpx > 10.0 && res.width > 10.0 && res.height > 10.0 && size.width > 10.0 && size.height > 10.0) {
                BOOL wantPortrait = (size.height >= size.width);
                BOOL resLandscape = (res.width > res.height);
                double rotW = (wantPortrait && resLandscape) ? res.height : res.width;
                double rotH = (wantPortrait && resLandscape) ? res.width : res.height;
                double scaleX = size.width / rotW;
                double scaleY = size.height / rotH;
                double fillScale = (scaleX > scaleY) ? scaleX : scaleY;
                double workingF = fpx * fillScale;
                double computed = sensorH * (workingF / size.height);
                if (computed >= 8.0 && computed <= 80.0) {
                    result = computed;
                }
            }
        }
    }

    if (vfxCam) {
        cmf_applyFocalLength(vfxCam, result);
        static int logs = 0;
        if (logs < 4) {
            logs++;
            cmf_diag([NSString stringWithFormat:@"APPLIED fl=%.2f->%.2f fov=%.2f mode=%d cam=%@",
                      result, cmf_readNumberProp(vfxCam, "focalLength"),
                      cmf_readNumberProp(vfxCam, "fieldOfView"), gAlignMode, [vfxCam description]]);
        }
    }
    return result;
}

static void (*orig_setEnableDepthMask)(id self, SEL _cmd, BOOL enable, BOOL flipped) = NULL;
static void cmf_setEnableDepthMask(id self, SEL _cmd, BOOL enable, BOOL flipped) {
    if (orig_setEnableDepthMask) {
        orig_setEnableDepthMask(self, _cmd, NO, NO);
    }
}

static void (*orig_setArMode)(id self, SEL _cmd, BOOL arMode) = NULL;
static void cmf_setArMode(id self, SEL _cmd, BOOL arMode) {
    if (orig_setArMode) {
        orig_setArMode(self, _cmd, (gAlignMode == 0));
    }
}

static BOOL (*orig_setupHeadPose)(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) = NULL;
static BOOL cmf_setupHeadPose(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) {
    if (renderer) {
        gLastRenderer = renderer;
        static int lastMode = -1;
        if (lastMode != gAlignMode) {
            lastMode = gAlignMode;
            if ([renderer respondsToSelector:@selector(setArMode:)]) {
                [renderer setArMode:(gAlignMode == 0)];
            }
            if (gAlignMode == 2) {
                id pov = [renderer respondsToSelector:@selector(pointOfView)] ? [renderer pointOfView] : nil;
                id cam = (pov && [pov respondsToSelector:@selector(camera)]) ? [pov camera] : nil;
                cmf_applyFocalLength(cam, 33.331);
            }
        }
    }
    gBlockClipsSetFL = YES;
    BOOL ok = orig_setupHeadPose ? orig_setupHeadPose(self, _cmd, frame, renderer, capOri, ifOri, isInit) : NO;
    gBlockClipsSetFL = NO;
    return ok;
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;
static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    id renderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;

    SEL getAvatarSel = NSSelectorFromString(@"avatar");
    id avatar = (renderer && [renderer respondsToSelector:getAvatarSel]) ? [renderer avatar] : nil;
    if (!avatar && puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")]) {
        NSString *effectID = [puppet effectID];
        Class animojiCls = NSClassFromString(@"AVTAnimoji");
        if (effectID.length > 0 && animojiCls && [animojiCls respondsToSelector:@selector(animojiNamed:)]) {
            avatar = [animojiCls animojiNamed:effectID] ?: [animojiCls animojiNamed:effectID.lowercaseString];
            if (avatar) {
                if (!renderer) {
                    Class rendererCls = NSClassFromString(@"AVTRenderer");
                    Class trackerCls = NSClassFromString(@"AVTFaceTracker");
                    if (rendererCls && [rendererCls respondsToSelector:@selector(renderer)]) {
                        renderer = [rendererCls renderer];
                        if (renderer && trackerCls && [renderer respondsToSelector:@selector(setFaceTracker:)]) {
                            [renderer setFaceTracker:[[trackerCls alloc] init]];
                        }
                    }
                }
                if (renderer && [renderer respondsToSelector:@selector(setAvatar:)]) {
                    [renderer setAvatar:avatar];
                }
            }
        }
    }

    if (renderer) {
        gLastRenderer = renderer;
        if ([renderer respondsToSelector:@selector(_implementCEKWorkaroundIfNeeded)]) {
            [renderer _implementCEKWorkaroundIfNeeded];
        }
        if ([renderer respondsToSelector:@selector(setArMode:)]) {
            [renderer setArMode:(gAlignMode == 0)];
        }
        if ([renderer respondsToSelector:@selector(setEnableDepthMask:withFlippedDepth:)]) {
            [renderer setEnableDepthMask:NO withFlippedDepth:NO];
        }
    }
    return renderer;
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

    cmf_replaceClassMethod("AVTCoreDataCloudKitMirroringConfiguration",
                           "cloudKitMirroringEnabled",
                           (IMP)cmf_cloudKitMirroringEnabled);
    cmf_replaceClassMethod("AVTCoreDataPersistentStoreConfiguration",
                           "remoteConfigurationWithDaemonClient:environment:",
                           (IMP)cmf_localConfiguration);
    cmf_replaceClassMethod("AVTArchiverBasedStoreBackend",
                           "storeLocationForDomainIdentifier:environment:",
                           (IMP)cmf_storeLocationClass);
    cmf_replaceInstanceMethod("AVTUIEnvironment", "storeLocation", (IMP)cmf_storeLocationInstance, NULL);
    cmf_replaceInstanceMethod("AVTUIEnvironment", "imageStoreLocation", (IMP)cmf_storeLocationInstance, NULL);

    cmf_replaceInstanceMethod("AVTRenderer",
                              "setEnableDepthMask:withFlippedDepth:",
                              (IMP)cmf_setEnableDepthMask,
                              (IMP *)&orig_setEnableDepthMask);
    cmf_replaceInstanceMethod("AVTRenderer",
                              "setArMode:",
                              (IMP)cmf_setArMode,
                              (IMP *)&orig_setArMode);
    cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer",
                              "createNewRendererForPuppet:",
                              (IMP)cmf_createNewRendererForPuppet,
                              (IMP *)&orig_createNewRendererForPuppet);
    cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer",
                              "setupHeadPoseAndBlendShapesForFrame:forRenderer:captureOrientation:interfaceOrientation:isInitialSetup:",
                              (IMP)cmf_setupHeadPose,
                              (IMP *)&orig_setupHeadPose);
    cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer",
                              "JFX_focalLengthForFrame:workingSize:interfaceOrientation:",
                              (IMP)cmf_focalLengthForFrame,
                              (IMP *)&orig_focalLengthForFrame);

    Class vfxCamCls = NSClassFromString(@"VFXCamera");
    if (vfxCamCls) {
        Method mfl = class_getInstanceMethod(vfxCamCls, NSSelectorFromString(@"setFocalLength:"));
        const char *enc = mfl ? method_getTypeEncoding(mfl) : "";
        if (enc && strchr(enc, 'f') && !strchr(enc, 'd')) {
            gSetFLFloat = YES;
            cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_f, &orig_setFocalLength);
        } else {
            gSetFLFloat = NO;
            cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_d, &orig_setFocalLength);
        }
    }

    cmf_diag(@"CMF initialized (AR+IntrinsicsFL)");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_updatePillsOnMain();
    });
}
