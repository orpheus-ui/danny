#import <Cocoa/Cocoa.h>
#import <Sparkle/Sparkle.h>

static void report(NSString *message) {
    fprintf(stderr, "%s\n", message.UTF8String);
    fflush(stderr);
}
static void fail(NSError *error) {
    for (NSError *e = error; e != nil; e = e.userInfo[NSUnderlyingErrorKey]) {
        report([NSString stringWithFormat:@"ERROR %@ %ld %@ %@", e.domain, (long)e.code,
                e.localizedDescription, e.localizedFailureReason ?: @""]);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ exit(10); });
}

@interface Driver : NSObject<NSApplicationDelegate, SPUUserDriver, SPUUpdaterDelegate>
@property(nonatomic,strong) SPUUpdater *updater;
@end

@implementation Driver
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.updater = [[SPUUpdater alloc] initWithHostBundle:NSBundle.mainBundle
                                        applicationBundle:NSBundle.mainBundle
                                               userDriver:self
                                                 delegate:self];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) { fail(error); return; }
    if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"SUAutomaticallyUpdate"] boolValue]) {
        report(@"BACKGROUND");
        [self.updater checkForUpdatesInBackground];
    } else {
        [self.updater checkForUpdates];
    }
}
- (BOOL)updater:(SPUUpdater *)updater shouldProceedWithUpdate:(SUAppcastItem *)item updateCheck:(SPUUpdateCheck)check error:(NSError **)error {
    report([NSString stringWithFormat:@"FEED status=%ld version=%@", (long)item.signingValidationStatus, item.versionString]);
    if (item.signingValidationStatus != SPUAppcastSigningValidationStatusSucceeded) {
        *error = [NSError errorWithDomain:@"Probe" code:20 userInfo:@{NSLocalizedDescriptionKey: @"Rejected untrusted feed"}];
        return NO;
    }
    return YES;
}
- (void)updater:(SPUUpdater *)updater didAbortWithError:(NSError *)error { fail(error); }
- (void)updater:(SPUUpdater *)updater didDownloadUpdate:(SUAppcastItem *)item { report(@"DOWNLOADED"); }
- (void)updater:(SPUUpdater *)updater didExtractUpdate:(SUAppcastItem *)item { report(@"EXTRACTED"); }
- (void)updater:(SPUUpdater *)updater willInstallUpdate:(SUAppcastItem *)item { report(@"WILL_INSTALL"); }
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply { report(@"UNEXPECTED_PERMISSION"); exit(20); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel { report(@"CHECK"); }
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    if (item.signingValidationStatus != SPUAppcastSigningValidationStatusSucceeded) { report(@"UNTRUSTED"); exit(21); }
    report(@"ACCEPT");
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { fail(error); }
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack { fail(error); ack(); }
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack { fail(error); ack(); }
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel {}
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { report(@"VALIDATING"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (BOOL)updater:(SPUUpdater *)updater willInstallUpdateOnQuit:(SUAppcastItem *)item immediateInstallationBlock:(void (^)(void))install {
    report(@"AUTO_READY");
    [self waitForIdle:install];
    return YES;
}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    [self waitForIdle:^{ reply(SPUUserUpdateChoiceInstall); }];
}
- (void)waitForIdle:(void (^)(void))install {
    report(@"DEFERRED");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Info.plist"];
        NSString *version = [NSDictionary dictionaryWithContentsOfFile:path][@"CFBundleVersion"];
        if (![version isEqualToString:@"1"]) { report(@"EARLY_REPLACEMENT"); exit(22); }
        report(@"IDLE");
        install();
    });
}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {
    report(@"INSTALLING");
}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { report(@"INSTALLED"); ack(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        if (![bundle.bundleIdentifier hasPrefix:@"org.example.TestDannyUpgrade."]) return 31;
        if ([[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqualToString:@"2"]) {
            NSString *marker = [bundle.bundlePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"relaunched"];
            [@"2" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return 0;
        }
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Driver *driver = [Driver new];
        app.delegate = driver;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ report(@"TIMEOUT"); exit(30); });
        [app run];
        (void)driver;
    }
    return 0;
}
