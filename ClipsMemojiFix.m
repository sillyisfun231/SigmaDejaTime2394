#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>

// Safe dynamic declarations for Apple private frameworks
@interface NSObject (ClipsMemojiFixPrivate)
+ (id)localConfigurationWithStoreLocation:(id)location environment:(id)environment;
+ (id)defaultEnvironment;
+ (id)animojiNamed:(NSString *)name;
- (NSString *)effectID;
- (id)avatar;
- (void)setAvatar:(id)avatar;
@end

static os_log_t cmf_log(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.clipsmemojifix", "tweak");
    });
    return log;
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
        os_log_info(cmf_log(), "Redirected AvatarPersistence store to local Documents/MemojiStore (cfg=%{public}@)", cfg);
        return cfg;
    }
    return nil;
}

static NSURL *cmf_storeLocationClass(id self, SEL _cmd, id domainID, id environment) {
    return cmf_localStoreURL();
}

static NSURL *cmf_storeLocationInstance(id self, SEL _cmd) {
    return cmf_localStoreURL();
}

static id (*orig_createNewRendererForPuppet)(id self, SEL _cmd, id puppet) = NULL;

static id cmf_createNewRendererForPuppet(id self, SEL _cmd, id puppet) {
    id renderer = orig_createNewRendererForPuppet ? orig_createNewRendererForPuppet(self, _cmd, puppet) : nil;
    if (!renderer) {
        return nil;
    }

    SEL getAvatarSel = NSSelectorFromString(@"avatar");
    SEL setAvatarSel = NSSelectorFromString(@"setAvatar:");
    id currentAvatar = ([renderer respondsToSelector:getAvatarSel]) ? [renderer avatar] : nil;

    if (!currentAvatar && puppet && [puppet respondsToSelector:NSSelectorFromString(@"effectID")]) {
        NSString *effectID = [puppet effectID];
        Class animojiCls = NSClassFromString(@"AVTAnimoji");
        SEL animojiNamedSel = NSSelectorFromString(@"animojiNamed:");
        if (effectID.length > 0 && animojiCls && [animojiCls respondsToSelector:animojiNamedSel]) {
            id animoji = [animojiCls animojiNamed:effectID];
            if (!animoji) {
                animoji = [animojiCls animojiNamed:effectID.lowercaseString];
            }
            if (animoji && [renderer respondsToSelector:setAvatarSel]) {
                [renderer setAvatar:animoji];
                os_log_info(cmf_log(), "Loaded built-in AVTAnimoji for effectID=%{public}@", effectID);
            } else {
                os_log_error(cmf_log(), "AVTAnimoji animojiNamed: returned nil for effectID=%{public}@", effectID);
            }
        } else {
            os_log_error(cmf_log(), "Missing AVTAnimoji/animojiNamed: or empty effectID=%{public}@", effectID);
        }
    }
    return renderer;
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
    os_log_info(cmf_log(), "Hooked +[%{public}s %{public}s]", className, selName);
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
    os_log_info(cmf_log(), "Hooked -[%{public}s %{public}s]", className, selName);
    return YES;
}

__attribute__((constructor))
static void ClipsMemojiFixInit(void) {
    // Ensure private frameworks are loaded before looking up classes
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarKit.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarPersistence.framework"] load];
    [[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/AvatarUI.framework"] load];

    os_log_info(cmf_log(), "ClipsMemojiFix loaded");

    // 1. Disable CloudKit mirroring for AvatarPersistence
    cmf_replaceClassMethod("AVTCoreDataCloudKitMirroringConfiguration",
                           "cloudKitMirroringEnabled",
                           (IMP)cmf_cloudKitMirroringEnabled);

    // 2. Replace remote XPC avatard store with local sandbox CoreData store
    //    (prevents the 10-second NSXPCStore sleep() freeze & 0x8BADF00D watchdog crash)
    cmf_replaceClassMethod("AVTCoreDataPersistentStoreConfiguration",
                           "remoteConfigurationWithDaemonClient:environment:",
                           (IMP)cmf_localConfiguration);

    // 3. Redirect store locations to Documents/MemojiStore inside the app sandbox
    cmf_replaceClassMethod("AVTArchiverBasedStoreBackend",
                           "storeLocationForDomainIdentifier:environment:",
                           (IMP)cmf_storeLocationClass);
    cmf_replaceInstanceMethod("AVTUIEnvironment", "storeLocation", (IMP)cmf_storeLocationInstance, NULL);
    cmf_replaceInstanceMethod("AVTUIEnvironment", "imageStoreLocation", (IMP)cmf_storeLocationInstance, NULL);

    // 4. Fallback inside Clips's renderer to load built-in Animojis directly via +[AVTAnimoji animojiNamed:]
    cmf_replaceInstanceMethod("JFXAnimojiEffectRenderer",
                              "createNewRendererForPuppet:",
                              (IMP)cmf_createNewRendererForPuppet,
                              (IMP *)&orig_createNewRendererForPuppet);
}
