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
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:val forKey:key];
    [ud synchronize];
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
        if (gDropdownOpen) gModalNeedsRebuild = YES;
        cmf_updateUIOnMain();
    });
}

#pragma mark - Centered Debug Pill & Modal Menu UI

static BOOL gDebugModalOpen = NO;
static NSInteger gDebugPage = 0; // 0 = root menu, 1 = Memoji
static BOOL gModalNeedsRebuild = YES;
static BOOL gCopiedFlash = NO;
static BOOL gResetFlash = NO;

static const double kDropdownValues[14] = {
    16.0, 18.0, 19.0, 20.0, 21.0, 22.0, 23.0,
    24.0, 25.0, 26.0, 28.0, 30.0, 33.0, 36.0
};

@interface CMFDbgPill : NSObject
- (void)handleOpenDebugTap:(id)sender;
- (void)handleCloseModalTap:(id)sender;
- (void)handleOpenMemojiPageTap:(id)sender;
- (void)handleBackTap:(id)sender;
- (void)handleModeTap:(id)sender;
- (void)handleMinusTap:(id)sender;
- (void)handlePlusTap:(id)sender;
- (void)handleDropdownToggle:(id)sender;
- (void)handleDropdownPick:(id)sender;
- (void)handleCopyDebugTap:(id)sender;
- (void)handleResetTap:(id)sender;
@end

@implementation CMFDbgPill
- (void)handleOpenDebugTap:(id)sender {
    gDebugModalOpen = !gDebugModalOpen;
    if (gDebugModalOpen) {
        gDebugPage = 0;
        gDropdownOpen = NO;
        gModalNeedsRebuild = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleCloseModalTap:(id)sender {
    gDebugModalOpen = NO;
    gDropdownOpen = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleOpenMemojiPageTap:(id)sender {
    gDebugPage = 1;
    gDropdownOpen = NO;
    gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleBackTap:(id)sender {
    gDebugPage = 0;
    gDropdownOpen = NO;
    gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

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
    if (gDropdownOpen) gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handlePlusTap:(id)sender {
    if (gFocalLength < 60.0) gFocalLength += 1.0;
    cmf_savePresetForCurrent();
    cmf_diag([NSString stringWithFormat:@"%@ -> %@ %.0fmm", gCurrentEffectID ?: @"?", gUseARMode ? @"AR" : @"CM", gFocalLength]);
    if (gDropdownOpen) gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleDropdownToggle:(id)sender {
    gDropdownOpen = !gDropdownOpen;
    gModalNeedsRebuild = YES;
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
    gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
}

- (void)handleCopyDebugTap:(id)sender {
    NSString *full = nil;
    @synchronized (cmf_allLines()) {
        full = [cmf_allLines() componentsJoinedByString:@"\n"];
    }
    Class pbCls = NSClassFromString(@"UIPasteboard");
    if (pbCls && full) {
        id pb = ((id (*)(id, SEL))objc_msgSend)(pbCls, NSSelectorFromString(@"generalPasteboard"));
        if (pb) ((void (*)(id, SEL, id))objc_msgSend)(pb, NSSelectorFromString(@"setString:"), full);
    }
    gCopiedFlash = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gCopiedFlash = NO;
        cmf_updateUIOnMain();
    });
}

- (void)handleResetTap:(id)sender {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *all = [ud dictionaryRepresentation];
    for (NSString *k in all.allKeys) {
        if ([k hasPrefix:@"CMF_v2_"]) {
            [ud removeObjectForKey:k];
        }
    }
    [ud synchronize];

    gUseARMode = YES;
    if (gCurrentEffectID.length > 0) {
        NSNumber *def = cmf_defaultFocalLengths()[gCurrentEffectID.lowercaseString];
        gFocalLength = def ? def.doubleValue : 21.0;
    } else {
        gFocalLength = 21.0;
    }
    id r = gLastRenderer;
    if (r && [r respondsToSelector:@selector(setArMode:)]) {
        [r setArMode:YES];
    }
    cmf_diag(@"CMF reset all Memoji presets to optimal defaults");

    gResetFlash = YES;
    if (gDropdownOpen) gModalNeedsRebuild = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ cmf_updateUIOnMain(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gResetFlash = NO;
        cmf_updateUIOnMain();
    });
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

static void cmf_styleLayer(id view, double radius, double borderWidth, double borderAlpha) {
    SEL layerSel = NSSelectorFromString(@"layer");
    if (!view || ![view respondsToSelector:layerSel]) return;
    id layer = ((id (*)(id, SEL))objc_msgSend)(view, layerSel);
    if (!layer) return;
    ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setCornerRadius:"), radius);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, NSSelectorFromString(@"setMasksToBounds:"), YES);
    if (borderWidth > 0.0) {
        Class colorCls = NSClassFromString(@"UIColor");
        id bc = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 1.0, borderAlpha);
        void *cg = bc ? ((void *(*)(id, SEL))objc_msgSend)(bc, NSSelectorFromString(@"CGColor")) : NULL;
        ((void (*)(id, SEL, double))objc_msgSend)(layer, NSSelectorFromString(@"setBorderWidth:"), borderWidth);
        if (cg) ((void (*)(id, SEL, void *))objc_msgSend)(layer, NSSelectorFromString(@"setBorderColor:"), cg);
    }
}

static id cmf_makeLabel(double x, double y, double w, double h, NSInteger tag, NSString *title, double fontSize, NSInteger align, double radius, id bgColor, id textColor, SEL action) {
    Class labelCls = NSClassFromString(@"UILabel");
    Class colorCls = NSClassFromString(@"UIColor");
    Class fontCls = NSClassFromString(@"UIFont");
    Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
    if (!labelCls || !colorCls || !fontCls) return nil;

    CMFRect f = { x, y, w, h };
    id lbl = [labelCls new];
    ((void (*)(id, SEL, CMFRect))objc_msgSend)(lbl, NSSelectorFromString(@"setFrame:"), f);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTag:"), tag);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(lbl, NSSelectorFromString(@"setTextAlignment:"), align);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(lbl, NSSelectorFromString(@"setUserInteractionEnabled:"), YES);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setText:"), title);
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setBackgroundColor:"), bgColor);
    id tc = textColor ?: ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor"));
    ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setTextColor:"), tc);
    id font = ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"boldSystemFontOfSize:"), fontSize);
    if (font) ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"setFont:"), font);
    cmf_styleLayer(lbl, radius, 0.0, 0.0);
    if (action && tapCls) {
        id tap = [tapCls new];
        ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_pillTarget(), action);
        ((void (*)(id, SEL, id))objc_msgSend)(lbl, NSSelectorFromString(@"addGestureRecognizer:"), tap);
    }
    return lbl;
}

static id cmf_makeCopyInfoButton(double x, double y, double w, double h, NSInteger tag, id bgColor, SEL action) {
    Class btnCls = NSClassFromString(@"UIButton");
    Class colorCls = NSClassFromString(@"UIColor");
    Class fontCls = NSClassFromString(@"UIFont");
    Class imgCls = NSClassFromString(@"UIImage");
    if (!btnCls || !colorCls || !fontCls) return nil;

    id btn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(btnCls, NSSelectorFromString(@"buttonWithType:"), 1);
    CMFRect f = { x, y, w, h };
    ((void (*)(id, SEL, CMFRect))objc_msgSend)(btn, NSSelectorFromString(@"setFrame:"), f);
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTag:"), tag);
    ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setBackgroundColor:"), bgColor);
    id white = ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"whiteColor"));
    ((void (*)(id, SEL, id))objc_msgSend)(btn, NSSelectorFromString(@"setTintColor:"), white);
    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTitleColor:forState:"), white, 0);

    id img = (imgCls && [imgCls respondsToSelector:NSSelectorFromString(@"systemImageNamed:")])
        ? ((id (*)(id, SEL, id))objc_msgSend)(imgCls, NSSelectorFromString(@"systemImageNamed:"), @"doc.on.doc")
        : nil;
    if (img) {
        ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(btn, NSSelectorFromString(@"setImage:forState:"), img, 0);
    }
    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(btn, NSSelectorFromString(@"setTitle:forState:"), @" Debug Info", 0);

    id tl = ((id (*)(id, SEL))objc_msgSend)(btn, NSSelectorFromString(@"titleLabel"));
    id font = ((id (*)(id, SEL, double))objc_msgSend)(fontCls, NSSelectorFromString(@"boldSystemFontOfSize:"), 15.0);
    if (tl && font) ((void (*)(id, SEL, id))objc_msgSend)(tl, NSSelectorFromString(@"setFont:"), font);

    cmf_styleLayer(btn, 10.0, 0.0, 0.0);
    ((void (*)(id, SEL, id, SEL, NSUInteger))objc_msgSend)(btn, NSSelectorFromString(@"addTarget:action:forControlEvents:"), cmf_pillTarget(), action, (NSUInteger)64);
    return btn;
}

static void cmf_updateUIOnMain(void) {
    id win = cmf_findKeyWindow();
    if (!win) return;

    Class viewCls = NSClassFromString(@"UIView");
    Class colorCls = NSClassFromString(@"UIColor");
    Class tapCls = NSClassFromString(@"UITapGestureRecognizer");
    if (!viewCls || !colorCls) return;

    const NSInteger kBarTag       = 0xC119F0;
    const NSInteger kBackdropTag  = 0xC119E8;
    const NSInteger kModalTag     = 0xC119E9;
    const NSInteger kTitleTag     = 0xC119EA;
    const NSInteger kModeTag      = 0xC119F1;
    const NSInteger kValTag       = 0xC119F2;
    const NSInteger kCopyBtnTag   = 0xC119F3;
    const NSInteger kResetBtnTag  = 0xC119F4;
    const NSInteger kMemojiSubTag = 0xC119F6;

    CMFRect winBounds = ((CMFRect (*)(id, SEL))objc_msgSend)(win, NSSelectorFromString(@"bounds"));

    // Top-center single "Debug" pill (~25% smaller than previous 38pt height -> 28pt height)
    double btnW = 68.0;
    double btnH = 28.0;
    double btnX = (winBounds.width - btnW) * 0.5;
    double btnY = 54.0;

    id debugPill = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), kBarTag);
    if (!debugPill) {
        id pillBg = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.08, 0.72);
        debugPill = cmf_makeLabel(btnX, btnY, btnW, btnH, kBarTag, @"Debug", 11.5, 1, 14.0, pillBg, nil, @selector(handleOpenDebugTap:));
        if (debugPill) {
            cmf_styleLayer(debugPill, 14.0, 1.0, 0.18);
            ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), debugPill);
        }
    } else {
        CMFRect pf = { btnX, btnY, btnW, btnH };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(debugPill, NSSelectorFromString(@"setFrame:"), pf);
    }
    if (debugPill) {
        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), debugPill);
    }

    // Center modal box
    id backdrop = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), kBackdropTag);
    id modal    = ((id (*)(id, SEL, NSInteger))objc_msgSend)(win, NSSelectorFromString(@"viewWithTag:"), kModalTag);

    if (!gDebugModalOpen) {
        if (backdrop) ((void (*)(id, SEL, BOOL))objc_msgSend)(backdrop, NSSelectorFromString(@"setHidden:"), YES);
        if (modal)    ((void (*)(id, SEL, BOOL))objc_msgSend)(modal, NSSelectorFromString(@"setHidden:"), YES);
        return;
    }

    if (!backdrop) {
        backdrop = [viewCls new];
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(backdrop, NSSelectorFromString(@"setFrame:"), winBounds);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(backdrop, NSSelectorFromString(@"setTag:"), kBackdropTag);
        ((void (*)(id, SEL, id))objc_msgSend)(backdrop, NSSelectorFromString(@"setBackgroundColor:"),
            ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.0, 0.45));
        if (tapCls) {
            id tap = [tapCls new];
            ((void (*)(id, SEL, id, SEL))objc_msgSend)(tap, NSSelectorFromString(@"addTarget:action:"), cmf_pillTarget(), @selector(handleCloseModalTap:));
            ((void (*)(id, SEL, id))objc_msgSend)(backdrop, NSSelectorFromString(@"addGestureRecognizer:"), tap);
        }
        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), backdrop);
    } else {
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(backdrop, NSSelectorFromString(@"setFrame:"), winBounds);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(backdrop, NSSelectorFromString(@"setHidden:"), NO);
    }

    double cardW = (winBounds.width > 346.0) ? 310.0 : (winBounds.width - 36.0);
    double gridH = (gDebugPage == 1 && gDropdownOpen) ? 84.0 : 0.0;
    double cardH = (gDebugPage == 0) ? 122.0 : (226.0 + gridH);
    double cardX = (winBounds.width - cardW) * 0.5;
    double cardY = (winBounds.height - cardH) * 0.5;

    if (modal && gModalNeedsRebuild) {
        ((void (*)(id, SEL))objc_msgSend)(modal, NSSelectorFromString(@"removeFromSuperview"));
        modal = nil;
    }

    if (!modal) {
        gModalNeedsRebuild = NO;
        modal = [viewCls new];
        CMFRect mf = { cardX, cardY, cardW, cardH };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(modal, NSSelectorFromString(@"setFrame:"), mf);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"setTag:"), kModalTag);
        ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"setBackgroundColor:"),
            ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.11, 0.11, 0.13, 0.96));
        cmf_styleLayer(modal, 18.0, 1.0, 0.16);

        id clearBg   = ((id (*)(id, SEL))objc_msgSend)(colorCls, NSSelectorFromString(@"clearColor"));
        id divBg     = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 1.0, 0.12);
        id rowBg     = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.22, 0.85);
        id ctrlBg    = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.25, 0.90);
        id chipBg    = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.20, 0.88);
        id blueBg    = ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.14, 0.45, 0.90, 0.92);
        id redBg     = ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.86, 0.20, 0.20, 0.95);
        id accentTxt = ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.40, 0.68, 1.0, 1.0);
        id closeBg   = ((id (*)(id, SEL, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithWhite:alpha:"), 0.26, 0.85);

        if (gDebugPage == 1) {
            id backBtn = cmf_makeLabel(10.0, 10.0, 62.0, 28.0, 0xC119EB, @"‹ Back", 14.0, 1, 8.0, clearBg, accentTxt, @selector(handleBackTap:));
            if (backBtn) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), backBtn);
        }
        NSString *titleStr = (gDebugPage == 0) ? @"Debug" : @"Memoji";
        id titleLbl = cmf_makeLabel(72.0, 10.0, cardW - 144.0, 28.0, kTitleTag, titleStr, 16.0, 1, 0.0, clearBg, nil, NULL);
        id closeBtn = cmf_makeLabel(cardW - 38.0, 10.0, 28.0, 28.0, 0xC119EC, @"✕", 14.0, 1, 14.0, closeBg, nil, @selector(handleCloseModalTap:));

        id div = [viewCls new];
        CMFRect divf = { 0.0, 48.0, cardW, 1.0 };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(div, NSSelectorFromString(@"setFrame:"), divf);
        ((void (*)(id, SEL, id))objc_msgSend)(div, NSSelectorFromString(@"setBackgroundColor:"), divBg);

        if (titleLbl) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), titleLbl);
        if (closeBtn) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), closeBtn);
        ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), div);

        double innerX = 14.0;
        double innerW = cardW - 28.0;

        if (gDebugPage == 0) {
            id memRow = cmf_makeLabel(innerX, 60.0, innerW, 46.0, kMemojiSubTag, @"Memoji  ›", 15.0, 1, 12.0, rowBg, nil, @selector(handleOpenMemojiPageTap:));
            if (memRow) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), memRow);
        } else {
            double r1Y = 60.0;
            double r1H = 44.0;
            double modeW = 54.0;
            double pmW = 44.0;
            double gap = 6.0;
            double valW = innerW - modeW - pmW - pmW - (gap * 3.0);

            id modeBtn  = cmf_makeLabel(innerX, r1Y, modeW, r1H, kModeTag, @"AR", 14.0, 1, 10.0, blueBg, nil, @selector(handleModeTap:));
            id minusBtn = cmf_makeLabel(innerX + modeW + gap, r1Y, pmW, r1H, 0xC119E1, @"-", 20.0, 1, 10.0, ctrlBg, nil, @selector(handleMinusTap:));
            id valBtn   = cmf_makeLabel(innerX + modeW + gap + pmW + gap, r1Y, valW, r1H, kValTag, @"21mm ▾", 14.0, 1, 10.0, rowBg, nil, @selector(handleDropdownToggle:));
            id plusBtn  = cmf_makeLabel(innerX + modeW + gap + pmW + gap + valW + gap, r1Y, pmW, r1H, 0xC119E2, @"+", 20.0, 1, 10.0, ctrlBg, nil, @selector(handlePlusTap:));

            if (modeBtn)  ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), modeBtn);
            if (minusBtn) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), minusBtn);
            if (valBtn)   ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), valBtn);
            if (plusBtn)  ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), plusBtn);

            if (gDropdownOpen) {
                double gY = r1Y + r1H + 8.0;
                double cGap = 4.0;
                double cW = (innerW - cGap * 6.0) / 7.0;
                double cH = 34.0;
                for (int i = 0; i < 14; i++) {
                    int col = i % 7;
                    int row = i / 7;
                    double cx = innerX + col * (cW + cGap);
                    double cy = gY + row * (cH + 4.0);
                    double diff = gFocalLength - kDropdownValues[i];
                    BOOL sel = (diff > -0.25 && diff < 0.25);
                    NSString *ct = [NSString stringWithFormat:@"%.0f", kDropdownValues[i]];
                    id chip = cmf_makeLabel(cx, cy, cW, cH, 0xC12000 + i, ct, 12.5, 1, 8.0, sel ? blueBg : chipBg, nil, @selector(handleDropdownPick:));
                    if (chip) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), chip);
                }
            }

            double r2Y = r1Y + r1H + 10.0 + gridH;
            id copyBtn = cmf_makeCopyInfoButton(innerX, r2Y, innerW, 44.0, kCopyBtnTag, rowBg, @selector(handleCopyDebugTap:));
            if (copyBtn) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), copyBtn);

            double r3Y = r2Y + 54.0;
            id resetBtn = cmf_makeLabel(innerX, r3Y, innerW, 44.0, kResetBtnTag, @"Reset", 15.0, 1, 10.0, redBg, nil, @selector(handleResetTap:));
            if (resetBtn) ((void (*)(id, SEL, id))objc_msgSend)(modal, NSSelectorFromString(@"addSubview:"), resetBtn);
        }

        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"addSubview:"), modal);
    } else {
        CMFRect mf = { cardX, cardY, cardW, cardH };
        ((void (*)(id, SEL, CMFRect))objc_msgSend)(modal, NSSelectorFromString(@"setFrame:"), mf);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(modal, NSSelectorFromString(@"setHidden:"), NO);
    }

    if (gDebugPage == 1) {
        id titleLbl = ((id (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"viewWithTag:"), kTitleTag);
        if (titleLbl) {
            NSString *t = (gCurrentEffectID.length > 0)
                ? [NSString stringWithFormat:@"Memoji (%@)", gCurrentEffectID]
                : @"Memoji";
            ((void (*)(id, SEL, id))objc_msgSend)(titleLbl, NSSelectorFromString(@"setText:"), t);
        }
        id modeBtn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"viewWithTag:"), kModeTag);
        if (modeBtn) {
            ((void (*)(id, SEL, id))objc_msgSend)(modeBtn, NSSelectorFromString(@"setText:"), gUseARMode ? @"AR" : @"CM");
            id bgMode = gUseARMode
                ? ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.14, 0.45, 0.90, 0.92)
                : ((id (*)(id, SEL, double, double, double, double))objc_msgSend)(colorCls, NSSelectorFromString(@"colorWithRed:green:blue:alpha:"), 0.55, 0.30, 0.85, 0.92);
            ((void (*)(id, SEL, id))objc_msgSend)(modeBtn, NSSelectorFromString(@"setBackgroundColor:"), bgMode);
        }
        id valBtn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"viewWithTag:"), kValTag);
        if (valBtn) {
            NSString *vt = [NSString stringWithFormat:@"%.0fmm %@", gFocalLength, gDropdownOpen ? @"▴" : @"▾"];
            ((void (*)(id, SEL, id))objc_msgSend)(valBtn, NSSelectorFromString(@"setText:"), vt);
        }
        id copyBtn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"viewWithTag:"), kCopyBtnTag);
        if (copyBtn) {
            ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(copyBtn, NSSelectorFromString(@"setTitle:forState:"), gCopiedFlash ? @" Copied!" : @" Debug Info", 0);
        }
        id resetBtn = ((id (*)(id, SEL, NSInteger))objc_msgSend)(modal, NSSelectorFromString(@"viewWithTag:"), kResetBtnTag);
        if (resetBtn) {
            ((void (*)(id, SEL, id))objc_msgSend)(resetBtn, NSSelectorFromString(@"setText:"), gResetFlash ? @"Reset to Defaults ✓" : @"Reset");
        }
    }

    ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), backdrop);
    ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), modal);
    if (debugPill) {
        ((void (*)(id, SEL, id))objc_msgSend)(win, NSSelectorFromString(@"bringSubviewToFront:"), debugPill);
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
