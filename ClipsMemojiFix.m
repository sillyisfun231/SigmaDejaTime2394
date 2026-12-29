#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

// Pure C rect matching ARM64 CGRect ABI (4 doubles) so we only need -framework Foundation
typedef struct {
    double x;
    double y;
    double width;
    double height;
} CMFRect;

// Safe dynamic declarations for Apple private frameworks
@interface NSObject (ClipsMemojiFixPrivate)
+ (id)localConfigurationWithStoreLocation:(id)location environment:(id)environment;
+ (id)defaultEnvironment;
+ (id)animojiNamed:(NSString *)name;
+ (NSArray *)animojiNames;
+ (id)renderer;
- (NSString *)effectID;
- (NSData *)dataRepresentation;
- (id)avatar;
- (void)setAvatar:(id)avatar;
- (void)setFaceTracker:(id)faceTracker;
- (void)setEnableDepthMask:(BOOL)enable withFlippedDepth:(BOOL)flipped;
@end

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

static void cmf_updateBannerOnMain(void);

@interface CMFBannerTapTarget : NSObject
- (void)handleTap:(id)sender;
@end

@implementation CMFBannerTapTarget
- (void)handleTap:(id)sender {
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
@end

static CMFBannerTapTarget *cmf_tapTarget(void) {
    static CMFBannerTapTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        target = [CMFBannerTapTarget new];
    });
    return target;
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

static void cmf_updateBannerOnMain(void) {
    id window = cmf_findKeyWindow();
    if (!window) return;

    const NSInteger kTag = 0xC119F1;
    id label = ((id (*)(id, SEL, NSInteger))objc_msgSend)(window, NSSelectorFromString(@"viewWithTag:"), kTag);
    if (!label) {
        Class labelCls = NSClassFromString(@"UILabel");
        Class colorCls = NSClassFromString(@"UIColor");
        Class fontCls = NSClassFromString(@"UIFont");
        if (!labelCls || !colorCls || !fontCls) return;

        CMFRect winBounds = ((CMFRect (*)(id, SEL))objc_msgSend)(window, NSSelectorFromString(@"bounds"));
        double w = (winBounds.width > 100.0) ? (winBounds.width - 16.0) : 360.0;
        CMFRect frame = { 8.0, 56.0, w, 68.0 };

        label = [labelCls new];
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(label, NSSelectorFromString(@"setFrame:"), frame);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(label, NSSelectorFromString(@"setTag:"), kTag);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(label, NSSelectorFromString(@"setNumberOfLines:"), 5);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(label, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);

        Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
        if (tapCls) {
            id tap = [tapCls new];
            ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_tapTarget(), @selector(handleTap:));
            ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"addGestureRecognizer:"), tap);
        }

        id bg = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.78);
        id fg = ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor"));
        id font = ((id (*)(id, SEL, double, double))objc_msgSend)(fontCls, NSSelectorFromString(@"monospacedSystemFontOfSize:weight:"), 9.5, 0.0);
        if (!font) {
            font = ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"systemFontOfSize:"), 9.5);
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

        ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"addSubview:"), label);
    }

    NSString *text = nil;
    @synchronized (cmf_recentLines()) {
        text = [cmf_recentLines() componentsJoinedByString:@"\n"];
    }
    ((void (*)(id, SEL, id))objc_msgSend)(label, NSSelectorFromString(@"setText:"), text ?: @"");
    ((void (*)(id, SEL, id))objc_msgSend)(window, NSSelectorFromString(@"bringSubviewToFront:"), label);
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

    // Append to Documents/ClipsMemojiFix.log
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
    cmf_diag(@"store->local FAILED (no localConfiguration selector)");
    return nil;
}

static NSURL *cmf_storeLocationClass(id self, SEL _cmd, id domainID, id environment) {
    return cmf_localStoreURL();
}

static NSURL *cmf_storeLocationInstance(id self, SEL _cmd) {
    return cmf_localStoreURL();
}

static id cmf_loadBuiltinAnimoji(NSString *effectID) {
    if (effectID.length == 0) {
        return nil;
    }
    Class animojiCls = NSClassFromString(@"AVTAnimoji");
    SEL animojiNamedSel = NSSelectorFromString(@"animojiNamed:");
    if (!animojiCls || ![animojiCls respondsToSelector:animojiNamedSel]) {
        cmf_diag([NSString stringWithFormat:@"no AVTAnimoji/animojiNamed: id=%@", effectID]);
        return nil;
    }

    id animoji = [animojiCls animojiNamed:effectID];
    if (!animoji) {
        animoji = [animojiCls animojiNamed:effectID.lowercaseString];
    }
    if (!animoji && [effectID containsString:@"."]) {
        NSString *tail = effectID.pathExtension;
        if (tail.length > 0) {
            animoji = [animojiCls animojiNamed:tail.lowercaseString];
        }
    }
    return animoji;
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;

static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    NSString *effectID = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")])
        ? [puppet effectID]
        : nil;
    NSUInteger dataLen = (puppet && [puppet respondsToSelector:NSSelectorFromString(@"dataRepresentation")])
        ? [[puppet dataRepresentation] length]
        : 0;

    id origRenderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;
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
            if ([freshRenderer respondsToSelector:setAvatarSel]) {
                [freshRenderer setAvatar:animoji];
            }
            if (trackerCls && [freshRenderer respondsToSelector:setTrackerSel]) {
                id tracker = [[trackerCls alloc] init];
                [freshRenderer setFaceTracker:tracker];
            }
            if ([freshRenderer respondsToSelector:setDepthSel]) {
                [freshRenderer setEnableDepthMask:YES withFlippedDepth:YES];
            }
            id checkAv = ([freshRenderer respondsToSelector:getAvatarSel]) ? [freshRenderer avatar] : nil;
            cmf_diag([NSString stringWithFormat:@"NEW id=%@ av=%@ set=%@", effectID, NSStringFromClass([animoji class]), checkAv ? @"OK" : @"NIL"]);
            return freshRenderer;
        }
    }

    if (origRenderer && [origRenderer respondsToSelector:setAvatarSel]) {
        [origRenderer setAvatar:animoji];
    }
    cmf_diag([NSString stringWithFormat:@"FALLBACK id=%@ av=%@ orig=%@", effectID, NSStringFromClass([animoji class]), origRenderer ? @"OK" : @"NIL"]);
    return origRenderer;
}

static BOOL (*orig_setupHeadPose)(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) = NULL;
static BOOL cmf_setupHeadPose(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) {
    BOOL ok = orig_setupHeadPose ? orig_setupHeadPose(self, _cmd, frame, renderer, capOri, ifOri, isInit) : NO;
    static CFAbsoluteTime lastLog = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (isInit || !ok || (now - lastLog) > 2.0) {
        lastLog = now;
        id av = (renderer && [renderer respondsToSelector:NSSelectorFromString(@"avatar")]) ? [renderer avatar] : nil;
        cmf_diag([NSString stringWithFormat:@"pose=%@ init=%d frame=%@ av=%@",
                  ok ? @"YES" : @"NO", isInit ? 1 : 0, frame ? @"Y" : @"N", av ? NSStringFromClass([av class]) : @"nil"]);
    }
    return ok;
}

typedef struct {
    int64_t value;
    int32_t timescale;
    uint32_t flags;
    int64_t epoch;
} CMFTime;

static void (*orig_renderAnimoji)(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) = NULL;
static void cmf_renderAnimoji(id self, SEL _cmd, id renderer, CMFTime pts, id frame, id depthData, id completion) {
    static int count = 0;
    static CFAbsoluteTime lastLog = 0;
    count++;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (count == 1 || (now - lastLog) > 2.0) {
        lastLog = now;
        id av = (renderer && [renderer respondsToSelector:NSSelectorFromString(@"avatar")]) ? [renderer avatar] : nil;
        cmf_diag([NSString stringWithFormat:@"render #%d depth=%@ av=%@",
                  count, depthData ? @"Y" : @"N", av ? NSStringFromClass([av class]) : @"nil"]);
    }
    if (orig_renderAnimoji) {
        orig_renderAnimoji(self, _cmd, renderer, pts, frame, depthData, completion);
    }
}

#pragma mark - Helpers

static BOOL cmf_replaceClassMethod(const char *className, const char *selName, IMP newImp) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:className]);
    if (!cls) {
        os_log_error(cmf_log(), "Class not found: %{public}s", className);
        return NO;
    }
    Method m = class_getClassMethod(cls, NSSelectorFromString([NSString stringWithUTF8String:selName]));
    if (!m) {
        os_log_error(cmf_log(), "Class method not found: +[%{public}s %{public}s]", className, selName);
        return NO;
    }
    method_setImplementation(m, newImp);
    return YES;
}

static BOOL cmf_replaceInstanceMethod(const char *className, const char *selName, IMP newImp, IMP *origOut) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:className]);
    if (!cls) {
        os_log_error(cmf_log(), "Class not found: %{public}s", className);
        return NO;
    }
    Method m = class_getInstanceMethod(cls, NSSelectorFromString([NSString stringWithUTF8String:selName]));
    if (!m) {
        os_log_error(cmf_log(), "Instance method not found: -[%{public}s %{public}s]", className, selName);
        return NO;
    }
    IMP prev = method_setImplementation(m, newImp);
    if (origOut) {
        *origOut = prev;
    }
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

    Class animojiCls = NSClassFromString(@"AVTAnimoji");
    NSString *namesInfo = @"noClass";
    if (animojiCls && [animojiCls respondsToSelector:NSSelectorFromString(@"animojiNames")]) {
        NSArray *names = [animojiCls animojiNames];
        NSArray *sample = (names.count > 3) ? [names subarrayWithRange:NSMakeRange(0, 3)] : names;
        namesInfo = [NSString stringWithFormat:@"%lu(%@)", (unsigned long)names.count, [sample componentsJoinedByString:@","]];
    } else if (animojiCls) {
        namesInfo = @"noSel";
    }

    cmf_diag([NSString stringWithFormat:@"CMF hooks=%d/8 miss=[%@] names=%@",
              ok, [miss componentsJoinedByString:@","], namesInfo]);

    // Retry showing the banner once UIKit finishes creating the window
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_updateBannerOnMain();
    });
}
