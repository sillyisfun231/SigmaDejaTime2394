#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>

typedef struct {
    double x, y, width, height;
} CMFRect;

typedef struct {
    double width, height;
} CMFSize;
// We never go out of style!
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
@end

static BOOL gUseARMode = YES;
static double gFocalLength = 21.0;
static BOOL gDropdownOpen = NO;
static __weak id gLastRenderer = nil;
static NSString *gCurrentEffectID = nil;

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

static void cmf_updateUIOnMain(void);

static void cmf_diag(NSString *msg) {
    if (!msg) return;
    os_log_info(cmf_log(), "%{public}@", msg);
    @synchronized (cmf_allLines()) {
        NSMutableArray *all = cmf_allLines();
        [all addObject:msg];
        while (all.count > 100) [all removeObjectAtIndex:0];
    }
}

#pragma mark - Per-character presets (27 calibrated defaults + live NSUserDefaults overrides)

static NSDictionary<NSString *, NSNumber *> *cmf_defaultFocalLengths(void) {
    static NSDictionary<NSString *, NSNumber *> *table;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            @"mouse":       @22.0,
            @"octopus":     @23.0,
            @"cow":         @20.0,
            @"giraffe":     @21.0,
            @"shark":       @22.0,
            @"owl":         @24.0,
            @"bull":        @22.0,
            @"ox":          @22.0,
            @"monkey":      @20.0,
            @"robot":       @21.0,
            @"cat":         @19.0,
            @"dog":         @20.0,
            @"alien":       @20.0,
            @"fox":         @20.0,
            @"poop":        @24.0,
            @"pile_of_poo": @24.0,
            @"pig":         @19.0,
            @"panda":       @20.0,
            @"rabbit":      @21.0,
            @"chicken":     @20.0,
            @"unicorn":     @21.0,
            @"lion":        @20.0,
            @"dragon":      @21.0,
            @"skull":       @19.0,
            @"bear":        @22.0,
            @"tiger":       @21.0,
            @"koala":       @20.0,
            @"dinosaur":    @22.0,
            @"trex":        @22.0,
            @"ghost":       @22.0
        };
    });
    return table;
}

static void cmf_savePresetForCurrent(void) {
    if (gCurrentEffectID.length == 0) return;
    NSString *key = [NSString stringWithFormat:@"CMF_v2_%@", gCurrentEffectID.lowercaseString];
    NSDictionary *val = @{ @"ar": @(gUseARMode), @"fl": @(gFocalLength) };
    [[NSUserDefaults standardUserDefaults] setObject:val forKey:key];
}

static void cmf_loadPresetForEffect(NSString *effectID) {
    if (effectID.length == 0) return;
    gCurrentEffectID = [effectID copy];
    NSString *lc = effectID.lowercaseString;
    NSString *key = [NSString stringWithFormat:@"CMF_v2_%@", lc];
    NSDictionary *saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:key];
    if (saved) {
        gUseARMode = saved[@"ar"] ? [saved[@"ar"] boolValue] : YES;
        double fl = saved[@"fl"] ? [saved[@"fl"] doubleValue] : 21.0;
        gFocalLength = (fl >= 10.0 && fl <= 60.0) ? fl : 21.0;
    } else {
        gUseARMode = YES;
        NSNumber *def = cmf_defaultFocalLengths()[lc];
        gFocalLength = def ? def.doubleValue : 21.0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        cmf_updateUIOnMain();
    });
}

#pragma mark - Top-center split pill & dropdown UI

static const double kDropdownValues[14] = {
    16.0, 18.0, 19.0, 20.0, 21.0, 22.0, 23.0,
    24.0, 25.0, 26.0, 28.0, 30.0, 33.0, 36.0
};

@interface CMFDbgPill : NSObject
- (void)handleModeTap:(id)sender;
- (void)handleMinusTap:(id)sender;
- (void)handlePlusTap:(id)sender;
- (void)handleDropdownToggle:(id)sender;
- (void)handleDropdownPick:(id)sender;
- (void)handleDbgTap:(id)sender;
@end

@implementation CMFDbgPill
- (void)handleModeTap:(id)sender {
    gUseARMode = !gUseARMode;
    cmf_savePresetForCurrent();
    cmf_diag([NSString stringWithFormat:@"%@ -> %@ %.0fmm", gCurrentEffectID ?: @"?", gUseARMode ? @"AR" : @"CM", gFocalLength]);
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleMinusTap:(id)sender {
    if (gFocalLength > 10.0) gFocalLength -= 1.0;
    cmf_savePresetForCurrent();
    cmf_diag([NSString stringWithFormat:@"%@ -> %@ %.0fmm", gCurrentEffectID ?: @"?", gUseARMode ? @"AR" : @"CM", gFocalLength]);
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handlePlusTap:(id)sender {
    if (gFocalLength < 60.0) gFocalLength += 1.0;
    cmf_savePresetForCurrent();
    cmf_diag([NSString stringWithFormat:@"%@ -> %@ %.0fmm", gCurrentEffectID ?: @"?", gUseARMode ? @"AR" : @"CM", gFocalLength]);
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleDropdownToggle:(id)sender {
    gDropdownOpen = !gDropdownOpen;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleDropdownPick:(id)sender {
    id view = ((id (*)(id, SEL))objc_msgSend)(sender, NSSelectorFromString(@"view"));
    NSInteger tag = view ? ((NSInteger (*)(id, SEL))objc_msgSend)(view, NSSelectorFromString(@"tag")) : 0;
    NSInteger idx = tag - 0xC12000;
    if (idx >= 0 && idx < 14) {
        gFocalLength = kDropdownValues[idx];
        cmf_savePresetForCurrent();
        cmf_diag([NSString stringWithFormat:@"%@ -> %@ %.0fmm", gCurrentEffectID ?: @"?", gUseARMode ? @"AR" : @"CM", gFocalLength]);
    }
    gDropdownOpen = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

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

static id cmf_makeLabel(double x, double y, double w, double h, NSInteger tag, NSString *title, double fontSize, id bgColor, SEL action) {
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
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setBackgroundColor:"), bgColor);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setTextColor:"),
        ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor")));
    id font = ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"boldSystemFontOfSize:"), fontSize);
    if (font) ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setFont:"), font);

    SEL layerSel = NSSelectorFromString(@"layer");
    if ([lbl respondsToSelector:layerSel]) {
        id layer = ((id (*)(id, SEL))objc_msgSend)(lbl, layerSel);
        if (layer) {
            ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setCornerRadius:"), 8.0);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, NSSelectorFromString(@"setMasksToBounds:"), YES);
        }
    }
    if (action && tapCls) {
        id tap = [tapCls new];
        ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_pillTarget(), action);
        ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"addGestureRecognizer:"), tap);
    }
    return lbl;
}

static void cmf_updateUIOnMain(void) {
    id win = cmf_findKeyWindow();
    if (!win) return;

    Class viewCls = NSClassFromString(@"UIView");
    Class colorCls = NSClassFromString(@"UIColor");
    if (!viewCls || !colorCls) return;

    const NSInteger kBarTag = 0xC119F0;
    const NSInteger kModeTag = 0xC119F1;
    const NSInteger kValTag  = 0xC119F2;
    const NSInteger kDropTag = 0xC119F5;

    CMFRect winBounds = ((CMFRect (*)(id, SEL))objc_msgSend)(win, NSSelectorFromString(@"bounds"));
    double barW = 248.0;
    double barH = 38.0;
    double barX = (winBounds.width > barW + 20.0) ? ((winBounds.width - barW) * 0.5) : 60.0;
    double barY = 54.0;

    id bar = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), kBarTag);
    if (!bar) {
        bar = [viewCls new];
        CMFRect bf = { barX, barY, barW, barH };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(bar, NSSelectorFromString(@"setFrame:"), bf);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(bar, NSSelectorFromString(@"setTag:"), kBarTag);

        id bgDark = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.08, 0.78);
        id bgBlue = ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.14, 0.45, 0.90, 0.88);
        id bgMid  = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.18, 0.82);

        id modeBtn  = cmf_makeLabel(0.0,   0.0, 52.0, barH, kModeTag, @"AR",    14.0, bgBlue, @selector(handleModeTap:));
        id minusBtn = cmf_makeLabel(56.0,  0.0, 32.0, barH, 0xC119E1, @"-",     18.0, bgMid,  @selector(handleMinusTap:));
        id valBtn   = cmf_makeLabel(90.0,  0.0, 74.0, barH, kValTag,  @"21 v",  14.0, bgDark, @selector(handleDropdownToggle:));
        id plusBtn  = cmf_makeLabel(166.0, 0.0, 32.0, barH, 0xC119E2, @"+",     18.0, bgMid,  @selector(handlePlusTap:));
        id dbgBtn   = cmf_makeLabel(202.0, 0.0, 46.0, barH, 0xC119E3, @"DBG",   12.0, bgDark, @selector(handleDbgTap:));

        if (modeBtn)  ((void (*)(id, SEL, id))objc_msgSend)(bar, NSSelectorFromString(@"addSubview:"), modeBtn);
        if (minusBtn) ((void (*)(id, SEL, id))objc_msgSend)(bar, NSSelectorFromString(@"addSubview:"), minusBtn);
        if (valBtn)   ((void (*)(id, SEL, id))objc_msgSend)(bar, NSSelectorFromString(@"addSubview:"), valBtn);
        if (plusBtn)  ((void (*)(id, SEL, id))objc_msgSend)(bar, NSSelectorFromString(@"addSubview:"), plusBtn);
        if (dbgBtn)   ((void (*)(id, SEL, id))objc_msgSend)(bar, NSSelectorFromString(@"addSubview:"), dbgBtn);

        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), bar);
    }

    id modeBtn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(bar, NSSelectorFromString(@"viewWithTag:"), kModeTag);
    id valBtn  = ((id (*)(id, SEL, NSInteger))objc_msgSend)(bar, NSSelectorFromString(@"viewWithTag:"), kValTag);
    if (modeBtn) {
        ((void (*)(id, SEL, id))objc_msgSend)(modeBtn, NSSelectorFromString(@"setText:"), gUseARMode ? @"AR" : @"CM");
        id bgMode = gUseARMode
            ? ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.14, 0.45, 0.90, 0.88)
            : ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.55, 0.30, 0.85, 0.88);
        ((void (*)(id, SEL, id))objc_msgSend)(modeBtn, NSSelectorFromString(@"setBackgroundColor:"), bgMode);
    }
    if (valBtn) {
        NSString *vt = [NSString stringWithFormat:@"%.0fmm %@", gFocalLength, gDropdownOpen ? @"^" : @"v"];
        ((void (*)(id, SEL, id))objc_msgSend)(valBtn, NSSelectorFromString(@"setText:"), vt);
    }
    ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), bar);

    id drop = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), kDropTag);
    if (!drop && gDropdownOpen) {
        double dropW = 160.0;
        double rowH = 36.0;
        double dropH = 7.0 * rowH + 12.0;
        double dropX = barX + 56.0;
        double dropY = barY + barH + 6.0;

        drop = [viewCls new];
        CMFRect df = { dropX, dropY, dropW, dropH };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(drop, NSSelectorFromString(@"setFrame:"), df);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(drop, NSSelectorFromString(@"setTag:"), kDropTag);
        ((void (*)(id, SEL, id))objc_msgSend)(drop, NSSelectorFromString(@"setBackgroundColor:"),
            ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.08, 0.92));

        SEL layerSel = NSSelectorFromString(@"layer");
        if ([drop respondsToSelector:layerSel]) {
            id layer = ((id (*)(id, SEL))objc_msgSend)(drop, layerSel);
            if (layer) {
                ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setCornerRadius:"), 10.0);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, NSSelectorFromString(@"setMasksToBounds:"), YES);
            }
        }

        id itemBg = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.22, 0.85);
        for (int i = 0; i < 14; i++) {
            int col = i / 7;
            int row = i % 7;
            double ix = 6.0 + col * 75.0;
            double iy = 6.0 + row * rowH;
            NSString *title = [NSString stringWithFormat:@"%.0fmm", kDropdownValues[i]];
            id item = cmf_makeLabel(ix, iy, 71.0, rowH - 4.0, 0xC12000 + i, title, 14.0, itemBg, @selector(handleDropdownPick:));
            if (item) ((void (*)(id, SEL, id))objc_msgSend)(drop, NSSelectorFromString(@"addSubview:"), item);
        }
        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), drop);
    }

    if (drop) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(drop, NSSelectorFromString(@"setHidden:"), !gDropdownOpen);
        if (gDropdownOpen) {
            ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), drop);
        }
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

static IMP orig_setFocalLength = NULL;
static BOOL gSetFLFloat = NO;
static _Thread_local BOOL gBlockClipsSetFL = NO;

static void cmf_applyFocalLength(id cam, double val) {
    if (!cam || !orig_setFocalLength || val < 1.0) return;
    if (gSetFLFloat) ((void (*)(id, SEL, float))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), (float)val);
    else ((void (*)(id, SEL, double))orig_setFocalLength)(cam, NSSelectorFromString(@"setFocalLength:"), val);
}

static void cmf_setFocalLength_d(id self, SEL _cmd, double val) {
    if (gBlockClipsSetFL || val < 1.0) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, double))orig_setFocalLength)(self, _cmd, val);
}

static void cmf_setFocalLength_f(id self, SEL _cmd, float val) {
    if (gBlockClipsSetFL || val < 1.0f) return;
    if (orig_setFocalLength) ((void (*)(id, SEL, float))orig_setFocalLength)(self, _cmd, val);
}

static double (*orig_focalLengthForFrame)(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) = NULL;
static double cmf_focalLengthForFrame(id self, SEL _cmd, id frame, CMFSize size, NSInteger ifOri) {
    double result = gFocalLength;
    id r = gLastRenderer ?: ([self respondsToSelector:@selector(renderer)] ? [self renderer] : nil);
    id pov = (r && [r respondsToSelector:@selector(pointOfView)]) ? [r pointOfView] : nil;
    id vfxCam = (pov && [pov respondsToSelector:@selector(camera)]) ? [pov camera] : nil;
    if (vfxCam) {
        cmf_applyFocalLength(vfxCam, result);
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
        orig_setArMode(self, _cmd, gUseARMode);
    }
}

static BOOL (*orig_setupHeadPose)(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) = NULL;
static BOOL cmf_setupHeadPose(id self, SEL _cmd, id frame, id renderer, NSInteger capOri, NSInteger ifOri, BOOL isInit) {
    if (renderer) {
        gLastRenderer = renderer;
        static BOOL lastAR = YES;
        static BOOL haveLastAR = NO;
        if (!haveLastAR || lastAR != gUseARMode) {
            haveLastAR = YES;
            lastAR = gUseARMode;
            if ([renderer respondsToSelector:@selector(setArMode:)]) {
                [renderer setArMode:gUseARMode];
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
    if (puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")]) {
        cmf_loadPresetForEffect([puppet effectID]);
    }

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
            [renderer setArMode:gUseARMode];
        }
        if ([renderer respondsToSelector:@selector(setEnableDepthMask:withFlippedDepth:)]) {
            [renderer setEnableDepthMask:NO withFlippedDepth:NO];
        }
    }
    return renderer;
}

#pragma mark - Audio Session Silent-Mode Fix

static NSString *cmf_avConst(const char *sym, NSString *fallback) {
    void **ptr = (void **)dlsym(RTLD_DEFAULT, sym);
    if (ptr && *ptr) return (__bridge NSString *)(*ptr);
    return fallback;
}

static BOOL cmf_isQuietCategory(NSString *cat) {
    if (!cat) return YES;
    NSString *amb = cmf_avConst("AVAudioSessionCategoryAmbient", @"AVAudioSessionCategoryAmbient");
    NSString *solo = cmf_avConst("AVAudioSessionCategorySoloAmbient", @"AVAudioSessionCategorySoloAmbient");
    return [cat isEqualToString:amb] || [cat isEqualToString:solo];
}

static NSString *cmf_nonQuietCategory(NSString *cat) {
    if (!cmf_isQuietCategory(cat)) return cat;
    return cmf_avConst("AVAudioSessionCategoryPlayback", @"AVAudioSessionCategoryPlayback");
}

static void cmf_ensureAudibleAudioSession(NSString *reason, BOOL activate) {
    Class sessCls = NSClassFromString(@"AVAudioSession");
    if (!sessCls) return;
    id sess = ((id (*)(id, SEL))objc_msgSend)(sessCls, NSSelectorFromString(@"sharedInstance"));
    if (!sess) return;

    NSString *curCat = ((id (*)(id, SEL))objc_msgSend)(sess, NSSelectorFromString(@"category"));
    NSUInteger curOpts = ((NSUInteger (*)(id, SEL))objc_msgSend)(sess, NSSelectorFromString(@"categoryOptions"));
    NSString *playbackCat = cmf_avConst("AVAudioSessionCategoryPlayback", @"AVAudioSessionCategoryPlayback");
    NSString *playAndRecCat = cmf_avConst("AVAudioSessionCategoryPlayAndRecord", @"AVAudioSessionCategoryPlayAndRecord");

    if (cmf_isQuietCategory(curCat)) {
        NSError * __autoreleasing err = nil;
        SEL sel = NSSelectorFromString(@"setCategory:withOptions:error:");
        BOOL ok = ((BOOL (*)(id, SEL, id, NSUInteger, NSError * __autoreleasing *))objc_msgSend)(sess, sel, playbackCat, (NSUInteger)0, &err);
        cmf_diag([NSString stringWithFormat:@"AUD[%@] %@->Playback ok=%d err=%@", reason, curCat ?: @"nil", ok, err.localizedDescription ?: @"none"]);
    } else if ([curCat isEqualToString:playAndRecCat] && (curOpts & 0x8) == 0) {
        // Ensure DefaultToSpeaker (0x8) so PlayAndRecord routes audio to loudspeaker instead of earpiece.
        NSError * __autoreleasing err = nil;
        SEL sel = NSSelectorFromString(@"setCategory:withOptions:error:");
        BOOL ok = ((BOOL (*)(id, SEL, id, NSUInteger, NSError * __autoreleasing *))objc_msgSend)(sess, sel, playAndRecCat, (curOpts | 0x8), &err);
        cmf_diag([NSString stringWithFormat:@"AUD[%@] PlayAndRecord+Spk ok=%d err=%@", reason, ok, err.localizedDescription ?: @"none"]);
    }

    if (activate) {
        NSError * __autoreleasing actErr = nil;
        SEL actSel = NSSelectorFromString(@"setActive:error:");
        BOOL actOk = ((BOOL (*)(id, SEL, BOOL, NSError * __autoreleasing *))objc_msgSend)(sess, actSel, YES, &actErr);
        if (!actOk) {
            cmf_diag([NSString stringWithFormat:@"AUD[%@] setActive err=%@", reason, actErr.localizedDescription ?: @"fail"]);
        }
    }
}

static BOOL (*orig_setCatErr)(id, SEL, id, NSError * __autoreleasing *) = NULL;
static BOOL cmf_setCatErr(id self, SEL _cmd, id cat, NSError * __autoreleasing *err) {
    NSString *fixed = cmf_nonQuietCategory(cat);
    if (fixed != cat && orig_setCatErr) {
        cmf_diag([NSString stringWithFormat:@"AUD hook setCat %@->%@", cat, fixed]);
    }
    return orig_setCatErr ? orig_setCatErr(self, _cmd, fixed, err) : NO;
}

static BOOL (*orig_setCatOptsErr)(id, SEL, id, NSUInteger, NSError * __autoreleasing *) = NULL;
static BOOL cmf_setCatOptsErr(id self, SEL _cmd, id cat, NSUInteger opts, NSError * __autoreleasing *err) {
    NSString *fixed = cmf_nonQuietCategory(cat);
    NSString *playAndRecCat = cmf_avConst("AVAudioSessionCategoryPlayAndRecord", @"AVAudioSessionCategoryPlayAndRecord");
    if ([fixed isEqualToString:playAndRecCat] && (opts & 0x8) == 0) {
        opts |= 0x8;
    }
    return orig_setCatOptsErr ? orig_setCatOptsErr(self, _cmd, fixed, opts, err) : NO;
}

static BOOL (*orig_setCatModeOptsErr)(id, SEL, id, id, NSUInteger, NSError * __autoreleasing *) = NULL;
static BOOL cmf_setCatModeOptsErr(id self, SEL _cmd, id cat, id mode, NSUInteger opts, NSError * __autoreleasing *err) {
    NSString *fixed = cmf_nonQuietCategory(cat);
    NSString *playAndRecCat = cmf_avConst("AVAudioSessionCategoryPlayAndRecord", @"AVAudioSessionCategoryPlayAndRecord");
    if ([fixed isEqualToString:playAndRecCat] && (opts & 0x8) == 0) {
        opts |= 0x8;
    }
    return orig_setCatModeOptsErr ? orig_setCatModeOptsErr(self, _cmd, fixed, mode, opts, err) : NO;
}

static BOOL (*orig_setCatModePolicyOptsErr)(id, SEL, id, id, NSUInteger, NSUInteger, NSError * __autoreleasing *) = NULL;
static BOOL cmf_setCatModePolicyOptsErr(id self, SEL _cmd, id cat, id mode, NSUInteger policy, NSUInteger opts, NSError * __autoreleasing *err) {
    NSString *fixed = cmf_nonQuietCategory(cat);
    NSString *playAndRecCat = cmf_avConst("AVAudioSessionCategoryPlayAndRecord", @"AVAudioSessionCategoryPlayAndRecord");
    if ([fixed isEqualToString:playAndRecCat] && (opts & 0x8) == 0) {
        opts |= 0x8;
    }
    return orig_setCatModePolicyOptsErr ? orig_setCatModePolicyOptsErr(self, _cmd, fixed, mode, policy, opts, err) : NO;
}

static void cmf_unmutePickerPlayer(id pickerVC) {
    SEL playerSel = NSSelectorFromString(@"player");
    if (pickerVC && [pickerVC respondsToSelector:playerSel]) {
        id p = ((id (*)(id, SEL))objc_msgSend)(pickerVC, playerSel);
        SEL isMutedSel = NSSelectorFromString(@"isMuted");
        SEL setMutedSel = NSSelectorFromString(@"setMuted:");
        if (p && [p respondsToSelector:isMutedSel] && [p respondsToSelector:setMutedSel]) {
            if (((BOOL (*)(id, SEL))objc_msgSend)(p, isMutedSel)) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(p, setMutedSel, NO);
            }
        }
    }
}

static void (*orig_musicPlayPreview)(id, SEL) = NULL;
static void cmf_musicPlayPreview(id self, SEL _cmd) {
    cmf_ensureAudibleAudioSession(@"playPreview", YES);
    cmf_unmutePickerPlayer(self);
    if (orig_musicPlayPreview) orig_musicPlayPreview(self, _cmd);
}

static void (*orig_musicPreviewItem)(id, SEL, id, double) = NULL;
static void cmf_musicPreviewItem(id self, SEL _cmd, id item, double gain) {
    cmf_ensureAudibleAudioSession(@"previewItem", YES);
    cmf_unmutePickerPlayer(self);
    if (orig_musicPreviewItem) orig_musicPreviewItem(self, _cmd, item, gain);
}

static void (*orig_flexPreviewSong)(id, SEL, id) = NULL;
static void cmf_flexPreviewSong(id self, SEL _cmd, id song) {
    cmf_ensureAudibleAudioSession(@"flexPreview", YES);
    cmf_unmutePickerPlayer(self);
    if (orig_flexPreviewSong) orig_flexPreviewSong(self, _cmd, song);
}

static void (*orig_projPlayerPlay)(id, SEL) = NULL;
static void cmf_projPlayerPlay(id self, SEL _cmd) {
    cmf_ensureAudibleAudioSession(@"projPlay", YES);
    if (orig_projPlayerPlay) orig_projPlayerPlay(self, _cmd);
}

static void (*orig_clipPlayerPlay)(id, SEL) = NULL;
static void cmf_clipPlayerPlay(id self, SEL _cmd) {
    cmf_ensureAudibleAudioSession(@"clipPlay", YES);
    if (orig_clipPlayerPlay) orig_clipPlayerPlay(self, _cmd);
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

    cmf_replaceInstanceMethod("AVAudioSession",
                              "setCategory:error:",
                              (IMP)cmf_setCatErr,
                              (IMP *)&orig_setCatErr);
    cmf_replaceInstanceMethod("AVAudioSession",
                              "setCategory:withOptions:error:",
                              (IMP)cmf_setCatOptsErr,
                              (IMP *)&orig_setCatOptsErr);
    cmf_replaceInstanceMethod("AVAudioSession",
                              "setCategory:mode:options:error:",
                              (IMP)cmf_setCatModeOptsErr,
                              (IMP *)&orig_setCatModeOptsErr);
    cmf_replaceInstanceMethod("AVAudioSession",
                              "setCategory:mode:routeSharingPolicy:options:error:",
                              (IMP)cmf_setCatModePolicyOptsErr,
                              (IMP *)&orig_setCatModePolicyOptsErr);
    cmf_replaceInstanceMethod("JTMusicPickerViewController",
                              "_playPreview",
                              (IMP)cmf_musicPlayPreview,
                              (IMP *)&orig_musicPlayPreview);
    cmf_replaceInstanceMethod("JTMusicPickerViewController",
                              "_previewUsingPlayerItem:gain:",
                              (IMP)cmf_musicPreviewItem,
                              (IMP *)&orig_musicPreviewItem);
    cmf_replaceInstanceMethod("JTFlexMusicPickerViewController",
                              "_previewSong:",
                              (IMP)cmf_flexPreviewSong,
                              (IMP *)&orig_flexPreviewSong);
    cmf_replaceInstanceMethod("JTProjectPlayerViewController",
                              "play",
                              (IMP)cmf_projPlayerPlay,
                              (IMP *)&orig_projPlayerPlay);
    cmf_replaceInstanceMethod("JTClipPlayerViewController",
                              "play",
                              (IMP)cmf_clipPlayerPlay,
                              (IMP *)&orig_clipPlayerPlay);

    [[NSNotificationCenter defaultCenter] addObserverForName:@"UIApplicationDidBecomeActiveNotification"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        cmf_ensureAudibleAudioSession(@"active", NO);
    }];

    cmf_diag(@"CMF initialized (27-char presets + SplitPill + SilentAudioFix)");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        cmf_ensureAudibleAudioSession(@"init", NO);
        cmf_updateUIOnMain();
    });
}
