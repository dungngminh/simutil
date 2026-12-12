// simutil-duohid: runs inside an iPhone Duo simulator (`simctl spawn`) and
// turns stdin lines into HID events backboardd treats as built-in hardware.
//
//   hinge <degrees>                          hinge angle, 0 closed .. 180 flat
//   orientation <portrait|landscape-left|landscape-right>  how the device is held
//   touch <outer|inner> <down|move|up> <x> <y>  x, y normalized to the panel's
//                                            native (portrait) orientation
//
// Prints `orient <outer|inner> <degrees>` whenever a panel's UI rotation
// changes, so the host can turn the captured framebuffer upright.
//
// Both kinds of event go through HIDVirtualEventService (HID.framework), the
// same virtual services Xcode's Device Hub publishes from dtuhidd: a vendor
// page 0xff61 / usage 0x5b service for the hinge, and one digitizer service
// per panel bound to it by `displayUUID`. The legacy SimulatorKit HID path
// does not reach the Duo's panels.

#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <mach/mach_time.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef double IOHIDFloat;
extern IOHIDEventRef IOHIDEventCreateVendorDefinedEvent(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                                        uint32_t, const uint8_t *, CFIndex, uint32_t);
extern IOHIDEventRef IOHIDEventCreateDigitizerEvent(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                                    uint32_t, uint32_t, uint32_t, IOHIDFloat,
                                                    IOHIDFloat, IOHIDFloat, IOHIDFloat, IOHIDFloat,
                                                    Boolean, Boolean, uint32_t);
extern IOHIDEventRef IOHIDEventCreateDigitizerFingerEvent(CFAllocatorRef, uint64_t, uint32_t,
                                                          uint32_t, uint32_t, IOHIDFloat,
                                                          IOHIDFloat, IOHIDFloat, IOHIDFloat,
                                                          IOHIDFloat, Boolean, Boolean, uint32_t);
extern void IOHIDEventAppendEvent(IOHIDEventRef, IOHIDEventRef, uint32_t);
extern void IOHIDEventSetIntegerValue(IOHIDEventRef, uint32_t, CFIndex);
extern void IOHIDEventSetFloatValue(IOHIDEventRef, uint32_t, IOHIDFloat);
extern CFDataRef IOCFSerialize(CFTypeRef, CFOptionFlags);

// Digitizer event fields: (kIOHIDEventTypeDigitizer << 16) | field.
#define DIGITIZER_FIELD(f) ((11 << 16) | (f))
#define FIELD_MAJOR_RADIUS DIGITIZER_FIELD(20)
#define FIELD_MINOR_RADIUS DIGITIZER_FIELD(21)
#define FIELD_DISPLAY_INTEGRATED DIGITIZER_FIELD(25)

/// Delegate answering backboardd's property queries for one virtual service.
@interface SDService : NSObject
@property(strong) NSDictionary *props;
@property(strong) id service;
@end

@implementation SDService
- (id)propertyForKey:(NSString *)key forService:(id)service {
  return self.props[key];
}
- (BOOL)setProperty:(id)value forKey:(NSString *)key forService:(id)service {
  return NO;
}
- (id)copyEventMatching:(NSDictionary *)attributes forService:(id)service {
  return nil;
}
- (BOOL)setOutputEvent:(id)event forService:(id)service {
  return NO;
}
- (void)notification:(NSInteger)type withProperty:(NSDictionary *)property forService:(id)service {
}
@end

static SDService *makeService(NSDictionary *props) {
  SDService *d = [SDService new];
  d.props = props;
  d.service = [NSClassFromString(@"HIDVirtualEventService") new];
  [d.service setValue:d forKey:@"delegate"];
  ((void (*)(id, SEL, id))objc_msgSend)(d.service, NSSelectorFromString(@"setDispatchQueue:"),
                                        dispatch_get_main_queue());
  ((void (*)(id, SEL))objc_msgSend)(d.service, NSSelectorFromString(@"activate"));
  return d;
}

static void dispatchEvent(SDService *s, IOHIDEventRef event) {
  if (!s || !event) return;
  ((void (*)(id, SEL, id))objc_msgSend)(s.service, NSSelectorFromString(@"dispatchEvent:"),
                                        (__bridge id)event);
  CFRelease(event);
}

/// The in-simulator display of a panel: `LCD` is the outer one, `LCD-1`
/// the inner (folding) one.
static id display(NSString *panel) {
  NSString *name = [panel isEqualToString:@"outer"] ? @"LCD" : @"LCD-1";
  for (id d in [NSClassFromString(@"CADisplay") valueForKey:@"displays"]) {
    if ([[d valueForKey:@"name"] isEqualToString:name]) return d;
  }
  return nil;
}

static SDService *hingeService;
static NSMutableDictionary<NSString *, SDService *> *touchServices;

static void hinge(double degrees) {
  NSDictionary *payload =
      @{@"source" : @"hinge-slider-control", @"type" : @"range", @"value" : @(llround(degrees))};
  CFDataRef data = IOCFSerialize((__bridge CFTypeRef)payload, 0);
  dispatchEvent(hingeService, IOHIDEventCreateVendorDefinedEvent(
                                  kCFAllocatorDefault, mach_absolute_time(), 0xff61, 0x5b, 0,
                                  CFDataGetBytePtr(data), CFDataGetLength(data), 0));
  CFRelease(data);
}

/// Holds the device [value] (`devicectl device orientation` does not reach
/// a Duo): Device Hub's orientation picker, read by locationd from the
/// same vendor service as the hinge.
static void orientation(NSString *value) {
  NSDictionary *payload =
      @{@"source" : @"orientation-picker-control", @"type" : @"enum", @"value" : value};
  CFDataRef data = IOCFSerialize((__bridge CFTypeRef)payload, 0);
  dispatchEvent(hingeService, IOHIDEventCreateVendorDefinedEvent(
                                  kCFAllocatorDefault, mach_absolute_time(), 0xff61, 0x5b, 0,
                                  CFDataGetBytePtr(data), CFDataGetLength(data), 0));
  CFRelease(data);
}

static void touch(NSString *panel, NSString *phase, double x, double y) {
  SDService *s = touchServices[panel];
  BOOL down = [phase isEqualToString:@"down"], up = [phase isEqualToString:@"up"];
  uint32_t mask = down || up ? 3 : 4;  // range | touch changed, or position
  BOOL on = !up;
  uint64_t t = mach_absolute_time();
  IOHIDEventRef hand = IOHIDEventCreateDigitizerEvent(kCFAllocatorDefault, t, 3 /* hand */, 0, 0,
                                                      mask, 0, x, y, 0, 0, 0, on, on, 0);
  IOHIDEventSetIntegerValue(hand, FIELD_DISPLAY_INTEGRATED, 1);
  IOHIDEventRef finger = IOHIDEventCreateDigitizerFingerEvent(
      kCFAllocatorDefault, t, 1, 2, mask, x, y, 0, on ? 1 : 0, 0, on, on, 0);
  IOHIDEventSetFloatValue(finger, FIELD_MAJOR_RADIUS, 0.04);
  IOHIDEventSetFloatValue(finger, FIELD_MINOR_RADIUS, 0.04);
  IOHIDEventAppendEvent(hand, finger, 0);
  CFRelease(finger);
  dispatchEvent(s, hand);
}

/// Reports each panel's UI rotation (`rot90` -> 90) when it changes.
static void reportOrientation(NSMutableDictionary *last) {
  for (NSString *panel in @[ @"outer", @"inner" ]) {
    NSString *rot = [[display(panel) valueForKey:@"currentOrientation"] description];
    if (!rot || [rot isEqualToString:last[panel]]) continue;
    last[panel] = rot;
    printf("orient %s %d\n", panel.UTF8String, [[rot stringByReplacingOccurrencesOfString:@"rot"
                                                                              withString:@""] intValue]);
    fflush(stdout);
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    dlopen("/System/Library/PrivateFrameworks/HID.framework/HID", RTLD_NOW);
    dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW);
    hingeService = makeService(@{
      @"PrimaryUsagePage" : @0xff61,
      @"PrimaryUsage" : @0x5b,
      @"DeviceUsagePairs" : @[ @{@"DeviceUsagePage" : @0xff61, @"DeviceUsage" : @0x5b} ],
      @"Product" : @"simutil hinge",
      @"Built-In" : @YES,
      @"Transport" : @"CoreDevice",
    });
    // Created up front: backboardd opens a service asynchronously, and
    // events sent before it did are dropped.
    touchServices = [NSMutableDictionary new];
    for (NSString *panel in @[ @"outer", @"inner" ]) {
      NSString *uuid = [display(panel) valueForKey:@"uniqueId"];
      if (!uuid) continue;
      touchServices[panel] = makeService(@{
        @"PrimaryUsagePage" : @13,
        @"PrimaryUsage" : @4,
        @"DeviceUsagePairs" : @[ @{@"DeviceUsagePage" : @13, @"DeviceUsage" : @4} ],
        @"Product" : [NSString stringWithFormat:@"simutil touchscreen(%@)", uuid],
        @"Built-In" : @YES,
        @"DisplayIntegrated" : @YES,
        @"Transport" : @"CoreDevice",
        @"displayUUID" : uuid,
      });
    }

    NSMutableDictionary *orientations = [NSMutableDictionary new];
    dispatch_source_t timer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
      reportOrientation(orientations);
    });
    dispatch_resume(timer);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
      char line[256];
      while (fgets(line, sizeof line, stdin)) {
        NSArray<NSString *> *w = [[@(line) stringByTrimmingCharactersInSet:
                                               NSCharacterSet.whitespaceAndNewlineCharacterSet]
            componentsSeparatedByString:@" "];
        dispatch_async(dispatch_get_main_queue(), ^{
          if ([w[0] isEqualToString:@"hinge"] && w.count == 2) {
            hinge(w[1].doubleValue);
          } else if ([w[0] isEqualToString:@"orientation"] && w.count == 2) {
            orientation(w[1]);
          } else if ([w[0] isEqualToString:@"touch"] && w.count == 5) {
            touch(w[1], w[2], w[3].doubleValue, w[4].doubleValue);
          }
        });
      }
      // The host closed stdin (stream stopped): the services go with us.
      exit(0);
    });
    dispatch_main();
  }
}
