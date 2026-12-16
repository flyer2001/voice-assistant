#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOBluetooth/IOBluetooth.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPM.h>
#import "lid-policy.h"

static NSString *const HeadsetName = @"OpenComm2 by Shokz_II";
static const char Version[] = "1.0.0";

static LidState lidState(io_service_t root) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(
        root, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0));
    if (![value isKindOfClass:NSNumber.class]) {
        return LidUnknown;
    }
    return [value boolValue] ? LidClosed : LidOpen;
}

static BOOL noExternalDisplay(void) {
    CGDirectDisplayID displays[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, displays, &count) != kCGErrorSuccess || count >= 32) {
        return NO;
    }
    for (uint32_t index = 0; index < count; index++) {
        if (!CGDisplayIsBuiltin(displays[index])) {
            return NO;
        }
    }
    return YES;
}

static void report(const char *message) {
    puts(message);
    fflush(stdout);
}

static IOBluetoothDevice *pairedHeadset(void) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/system_profiler"];
    task.arguments = @[@"SPBluetoothDataType", @"-json", @"-timeout", @"5"];
    NSPipe *output = [NSPipe pipe];
    task.standardOutput = output;
    if (![task launchAndReturnError:nil]) {
        return nil;
    }
    NSData *data = [output.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0) {
        return nil;
    }
    NSDictionary *profile = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSMutableSet<NSString *> *addresses = [NSMutableSet set];
    for (NSDictionary *controller in profile[@"SPBluetoothDataType"]) {
        for (NSString *state in @[@"device_connected", @"device_not_connected"]) {
            for (NSDictionary *entry in controller[state]) {
                NSString *address = entry[HeadsetName][@"device_address"];
                if (address) {
                    [addresses addObject:address];
                }
            }
        }
    }
    return addresses.count == 1
        ? [IOBluetoothDevice deviceWithAddressString:addresses.anyObject] : nil;
}

@interface LidMonitor : NSObject
@property (nonatomic) io_service_t root;
@property (nonatomic, strong) IOBluetoothDevice *headset;
@property (nonatomic) LidState lastLid;
@property (nonatomic) LidPolicy policy;
@property (nonatomic, strong) NSTimer *watch;
- (void)check;
@end

@implementation LidMonitor
- (void)check {
    LidState lid = lidState(self.root);
    BOOL undocked = noExternalDisplay();
    BOOL lidChanged = lid != self.lastLid;
    if (lidChanged) {
        report(lid == LidUnknown ? "lid unknown" : lid == LidClosed ? "lid closed" : "lid open");
    }
    self.lastLid = lid;
    LidPolicy previous = self.policy;
    self.policy = nextPolicy(previous, lid, undocked);
    if (self.policy != DisconnectWhileClosed) {
        [self.watch invalidate];
        self.watch = nil;
        if (lid == LidClosed && (lidChanged || previous != self.policy)) {
            report(undocked ? "waiting for lid to open" : "paused for external display");
        }
        return;
    }
    if (!self.watch) {
        __weak LidMonitor *monitor = self;
        // A reconnect can happen without a new lid event while the Mac is awake.
        self.watch = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            [monitor check];
        }];
    }
    if (!self.headset.isConnected) {
        return;
    }
    IOReturn result = [self.headset closeConnection];
    if (result == kIOReturnSuccess) {
        report("Shokz disconnected");
    } else {
        fprintf(stderr, "Shokz disconnect failed (%#x)\n", (unsigned)result);
    }
}
@end

static void lidEvent(void *context, io_service_t service, natural_t type, void *argument) {
    if (type == kIOPMMessageClamshellStateChange) {
        [(__bridge LidMonitor *)context check];
    }
}

static void displayEvent(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *context) {
    if ((flags & kCGDisplayBeginConfigurationFlag) == 0) {
        LidMonitor *monitor = (__bridge LidMonitor *)context;
        dispatch_async(dispatch_get_main_queue(), ^{
            [monitor check];
        });
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--version") == 0) {
            report(Version);
            return 0;
        }
        BOOL status = argc == 2 && strcmp(argv[1], "--status") == 0;
        NSInteger seconds = argc == 3 && strcmp(argv[1], "--trial") == 0
            ? [@(argv[2]) integerValue] : 0;
        if (!status && argc != 1 && (seconds < 1 || seconds > 28800)) {
            fprintf(stderr, "usage: shokz-lid [--version | --status | --trial SECONDS]\n");
            return 2;
        }

        io_service_t root = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
        IOBluetoothDevice *headset = pairedHeadset();
        if (root == IO_OBJECT_NULL || !headset) {
            fprintf(stderr, "%s unavailable\n", root == IO_OBJECT_NULL ? "power service" : "unique Shokz pair");
            return 2;
        }
        if (status) {
            LidState lid = lidState(root);
            report(lid == LidUnknown ? "lid unknown" : lid == LidClosed ? "lid closed" : "lid open");
            report(noExternalDisplay() ? "no external display" : "external display or unknown");
            report(headset.isConnected ? "Shokz connected" : "Shokz disconnected");
            IOObjectRelease(root);
            return lid != LidUnknown ? 0 : 2;
        }

        LidMonitor *monitor = [LidMonitor new];
        monitor.root = root;
        monitor.headset = headset;
        IONotificationPortRef notifications = IONotificationPortCreate(kIOMainPortDefault);
        io_object_t subscription = IO_OBJECT_NULL;
        if (!notifications || IOServiceAddInterestNotification(
                notifications, root, kIOGeneralInterest, lidEvent,
                (__bridge void *)monitor, &subscription) != KERN_SUCCESS) {
            fprintf(stderr, "cannot subscribe to clamshell changes\n");
            return 2;
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(notifications),
                           kCFRunLoopDefaultMode);
        if (CGDisplayRegisterReconfigurationCallback(displayEvent, (__bridge void *)monitor) != kCGErrorSuccess) {
            fprintf(stderr, "cannot subscribe to display changes\n");
            IOObjectRelease(subscription);
            IONotificationPortDestroy(notifications);
            IOObjectRelease(root);
            return 2;
        }
        NSTimer *stop = nil;
        if (seconds > 0) {
            stop = [NSTimer scheduledTimerWithTimeInterval:seconds repeats:NO block:^(NSTimer *timer) {
                CFRunLoopStop(CFRunLoopGetCurrent());
            }];
        }
        [monitor check];
        report("monitor ready");
        CFRunLoopRun();
        [stop invalidate];
        [monitor.watch invalidate];
        CGDisplayRemoveReconfigurationCallback(displayEvent, (__bridge void *)monitor);
        IOObjectRelease(subscription);
        IONotificationPortDestroy(notifications);
        IOObjectRelease(root);
    }
    return 0;
}
