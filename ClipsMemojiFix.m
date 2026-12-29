#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

typedef struct {
    double x, y, width, height;
} CMFRect;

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
@end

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
- (void)handleTap:(id)sender;
@end

@implementation CMFDbgPill
- (void)handleTap:(id)sender {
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
@end

static CMFDbgPill *cmf_pillTarget(void) {
    static CMFDbgPill *t;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ t = [CMFDbgPill new]; });
    return t;
}

static void cmf_installDbgPill(void) {
    Class uiAppCls = NSClassFromString(@"UIApplication");
    Class labelCls = NSClassFromString(@"UILabel");
    Class colorCls = NSClassFromString(@"UIColor");
    Class fontCls = NSClassFromString(@"UIFont");
    Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
    if (!uiAppCls || !labelCls || !colorCls || !fontCls) return;

    id app = ((id (*)(id, SEL))objc_msgSend)(uiAppCls, NSSelectorFromString(@"sharedApplication"));
    id win = nil;
    if ([app respondsToSelector:NSSelectorFromString(@"connectedScenes")]) {
        for (id s in ((id (*)(id, SEL))objc_msgSend)(app, NSSelectorFromString(@"connectedScenes"))) {
            if (![s respondsToSelector:NSSelectorFromString(@"windows")]) continue;
            for (id w in ((id (*)(id, SEL))objc_msgSend)(s, NSSelectorFromString(@"windows"))) {
                if ([w respondsToSelector:NSSelectorFromString(@"isKeyWindow")] &&
                    ((BOOL (*)(id, SEL))objc_msgSend)(w, NSSelectorFromString(@"isKeyWindow"))) {
                    win = w; break;
                }
                if (!win) win = w;
            }
            if (win) break;
        }
    }
    if (!win || ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), 0xC119F1)) return;

    CMFRect f = { 8.0, 56.0, 38.0, 18.0 };
    id lbl = [labelCls new];
    ((void (*)(id, SEL, CMFRect))objc_msgSend)(lbl, NSSelectorFromString(@"setFrame:"), f);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTag:"), 0xC119F1);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTextAlignment:"), 1);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(lbl, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setText:"), @"DBG");
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setBackgroundColor:"),
        ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.45));
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setTextColor:"),
        ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor")));
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setFont:"),
        ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"systemFontOfSize:"), 9.0));
    if (tapCls) {
        id tap = [tapCls new];
        ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_pillTarget(), @selector(handleTap:));
        ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"addGestureRecognizer:"), tap);
    }
    ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), lbl);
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

#pragma mark - iOS 27 VFX / VFXCamera fixes

static IMP orig_setFocalLength = NULL;

// On iOS 27, VFXCamera.sensorHeight returns float while Clips reads double (~0.0),
// causing Clips to pass focalLength=0.0 (fov=179.99 deg) and shrink the avatar to nothing.
// Ignore invalid focal lengths (< 1.0) so VFXCamera keeps its working default (33.33mm / 39.6 deg).
static void cmf_setFocalLength_d(id self, SEL _cmd, double val) {
    if (val < 1.0) return;
    if (orig_setFocalLength) {
        ((void (*)(id, SEL, double))orig_setFocalLength)(self, _cmd, val);
    }
}

static void cmf_setFocalLength_f(id self, SEL _cmd, float val) {
    if (val < 1.0f) return;
    if (orig_setFocalLength) {
        ((void (*)(id, SEL, float))orig_setFocalLength)(self, _cmd, val);
    }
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
        orig_setArMode(self, _cmd, NO);
    }
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;
static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    id renderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;

    // Fallback to +[AVTAnimoji animojiNamed:] if the avatar didn't load via dataRepresentation.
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
        if ([renderer respondsToSelector:@selector(_implementCEKWorkaroundIfNeeded)]) {
            [renderer _implementCEKWorkaroundIfNeeded];
        }
        if ([renderer respondsToSelector:@selector(setArMode:)]) {
            [renderer setArMode:NO];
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

    Class vfxCamCls = NSClassFromString(@"VFXCamera");
    if (vfxCamCls) {
        Method mfl = class_getInstanceMethod(vfxCamCls, NSSelectorFromString(@"setFocalLength:"));
        const char *enc = mfl ? method_getTypeEncoding(mfl) : "";
        if (enc && strchr(enc, 'f') && !strchr(enc, 'd')) {
            cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_f, &orig_setFocalLength);
        } else {
            cmf_replaceInstanceMethod("VFXCamera", "setFocalLength:", (IMP)cmf_setFocalLength_d, &orig_setFocalLength);
        }
    }

    os_log_info(cmf_log(), "ClipsMemojiFix initialized");
    cmf_diag(@"CMF initialized (clean+dbg)");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_installDbgPill();
    });
}
