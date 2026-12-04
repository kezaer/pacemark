#import "Display.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

@interface NSObject (VirtualDisplay)
- (instancetype)initWithDescriptor:(id)descriptor;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)hz;
- (BOOL)applySettings:(id)settings;
- (CGDirectDisplayID)displayID;
@end

// Keep one monitor identity across QA sessions so ColorSync reuses its profile.
static const uint32_t qaSerial = 0x504d51;
static const uint32_t qaProduct = 0x5141;
static const uint32_t qaVendor = 0xf0f0;

// Releasing the reference disconnects the display from WindowServer.
static id retainedDisplay;
bool isQADisplay(CGDirectDisplayID display) {
    return CGDisplayVendorNumber(display) == qaVendor &&
           CGDisplayModelNumber(display) == qaProduct &&
           CGDisplaySerialNumber(display) == qaSerial;
}

void destroyQADisplay(void) {
    retainedDisplay = nil;
}

CGDirectDisplayID createQADisplay(int scale, bool *unavailable) {
    *unavailable = false;
    @try {
        id descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        if (!descriptor) {
            *unavailable = true;
            return 0;
        }
        [descriptor setValue:@"Pacemark QA Fixture" forKey:@"name"];
        [descriptor setValue:@3024 forKey:@"maxPixelsWide"];
        [descriptor setValue:@1964 forKey:@"maxPixelsHigh"];
        [descriptor setValue:@(qaSerial) forKey:@"serialNum"];
        [descriptor setValue:@(qaSerial) forKey:@"serialNumber"];
        [descriptor setValue:@(qaProduct) forKey:@"productID"];
        [descriptor setValue:@(qaVendor) forKey:@"vendorID"];
        [descriptor setValue:[NSValue valueWithSize:NSMakeSize(345, 224)] forKey:@"sizeInMillimeters"];
        [descriptor setValue:dispatch_get_main_queue() forKey:@"queue"];
        retainedDisplay = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        if (!retainedDisplay) {
            *unavailable = true;
            return 0;
        }
        id mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:1512 height:982 refreshRate:60];
        id settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        [settings setValue:@(scale == 2) forKey:@"hiDPI"];
        [settings setValue:@[mode] forKey:@"modes"];
        if (![retainedDisplay applySettings:settings]) {
            *unavailable = true;
            return 0;
        }
        return [retainedDisplay displayID];
    } @catch (NSException *exception) {
        NSLog(@"QA display unavailable: %@", exception.reason);
        *unavailable = true;
        return 0;
    }
}
pid_t qaResponsiblePID(void) {
    pid_t (*responsible)(pid_t) = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    return responsible ? responsible(getpid()) : getpid();
}
