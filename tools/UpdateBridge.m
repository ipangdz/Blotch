#import "../src/UpdateBridge.h"
#import <Sparkle/Sparkle.h>

// Sparkle owns checking, cancellation, signature validation, extraction
// and installation. Only continue straight to relaunch after an explicit
// Install choice for this update. "Later" never grants that consent.
@interface BlotchUpdateDriver : SPUStandardUserDriver
@property BOOL approved;
@end
@implementation BlotchUpdateDriver
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state
                                 reply:(void (^)(SPUUserUpdateChoice))reply {
    self.approved = NO;
    __weak typeof(self) weak = self;
    [super showUpdateFoundWithAppcastItem:item state:state reply:^(SPUUserUpdateChoice choice) {
        weak.approved = choice == SPUUserUpdateChoiceInstall;
        reply(choice);
    }];
}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    if (self.approved) {
        self.approved = NO;
        reply(SPUUserUpdateChoiceInstall);
    } else {
        [super showReadyToInstallAndRelaunch:reply];
    }
}
- (void)dismissUpdateInstallation {
    self.approved = NO;
    [super dismissUpdateInstallation];
}
@end

@interface BlotchUpdates : NSObject <ANUpdateBridge>
@property SPUUpdater *service;
@end
@implementation BlotchUpdates
- (BOOL)start {
    NSBundle *host = NSBundle.mainBundle;
    BlotchUpdateDriver *driver = [[BlotchUpdateDriver alloc] initWithHostBundle:host delegate:nil];
    _service = [[SPUUpdater alloc] initWithHostBundle:host applicationBundle:host userDriver:driver delegate:nil];
    return [_service startUpdater:NULL];
}
- (void)check {
    if (_service.canCheckForUpdates)
        [_service checkForUpdates];
}
- (BOOL)automatic { return _service.automaticallyChecksForUpdates; }
- (void)setAutomatic:(BOOL)enabled { _service.automaticallyChecksForUpdates = enabled; }
@end
