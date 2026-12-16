#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPM.h>

static NSString *const HeadsetName = @"OpenComm2 by Shokz_II";

static NSNumber *lidClosed(io_service_t root) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(
        root, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0));
    return [value isKindOfClass:NSNumber.class] ? value : nil;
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
@property (nonatomic, strong) NSNumber *lastLid;
- (void)check;
@end

@implementation LidMonitor
- (void)check {
    NSNumber *closed = lidClosed(self.root);
    if (![closed isEqual:self.lastLid] && (closed || self.lastLid)) {
        report(!closed ? "lid unknown" : closed.boolValue ? "lid closed" : "lid open");
    }
    self.lastLid = closed;
    if (!closed.boolValue || !self.headset.isConnected) {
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

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL status = argc == 2 && strcmp(argv[1], "--status") == 0;
        NSInteger seconds = argc == 3 && strcmp(argv[1], "--trial") == 0
            ? [@(argv[2]) integerValue] : 0;
        if (!status && argc != 1 && (seconds < 1 || seconds > 28800)) {
            fprintf(stderr, "usage: shokz-lid [--status | --trial SECONDS]\n");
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
            NSNumber *closed = lidClosed(root);
            report(!closed ? "lid unknown" : closed.boolValue ? "lid closed" : "lid open");
            report(headset.isConnected ? "Shokz connected" : "Shokz disconnected");
            IOObjectRelease(root);
            return closed ? 0 : 2;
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
        // While awake, remove a later reconnection even without a new lid event.
        NSTimer *watch = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            [monitor check];
        }];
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
        [watch invalidate];
        IOObjectRelease(subscription);
        IONotificationPortDestroy(notifications);
        IOObjectRelease(root);
    }
    return 0;
}
