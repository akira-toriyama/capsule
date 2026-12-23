// capsule-display — a second display for the clone, for what an app draws or
// places on more than one. `tart` gives a VM one display.
//
// usage: capsule-display <width> <height> <x> <y>
//
// The display is <width>x<height> pixels at 1x, with its top left corner at
// <x>,<y> in CG global points (origin at the top left of the main display, Y
// grows down). macOS only takes a place that touches another display. Prints
// `ready <x> <y> <width> <height>` with the place that it got, and holds the
// display until it is killed.
//
// `CGVirtualDisplay` is private API of CoreGraphics. Never run this on the
// host: it rearranges the displays of whoever sits there.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(strong) dispatch_queue_t queue;
@property(copy) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(copy) NSArray<CGVirtualDisplayMode *> *modes;
@property unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly) CGDirectDisplayID displayID;
@end

static int die(int code, NSString *problem) {
    fprintf(stderr, "capsule-display: %s\n", problem.UTF8String);
    return code;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 5) return die(2, @"usage: capsule-display <width> <height> <x> <y>");
        unsigned int width = atoi(argv[1]), height = atoi(argv[2]);
        int x = atoi(argv[3]), y = atoi(argv[4]);

        CGVirtualDisplayDescriptor *descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        descriptor.queue = dispatch_get_main_queue();
        descriptor.name = @"capsule";
        descriptor.maxPixelsWide = width;
        descriptor.maxPixelsHigh = height;
        descriptor.sizeInMillimeters = CGSizeMake(width * 25.4 / 96, height * 25.4 / 96);
        descriptor.vendorID = 0xCA95;
        descriptor.productID = 1;
        descriptor.serialNum = 1;
        CGVirtualDisplay *display =
            [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
        CGVirtualDisplaySettings *settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        settings.hiDPI = 0;
        settings.modes = @[ [[NSClassFromString(@"CGVirtualDisplayMode") alloc]
            initWithWidth:width height:height refreshRate:60] ];
        if (!display || ![display applySettings:settings]) return die(1, @"macOS made no display");

        // The window server takes a moment to list a new display, and moves only
        // one that it lists.
        CGRect wanted = CGRectMake(x, y, width, height), bounds = CGRectNull;
        for (int i = 0; i < 100; i++) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            if (!CGDisplayIsActive(display.displayID)) continue;
            bounds = CGDisplayBounds(display.displayID);
            if (CGRectEqualToRect(bounds, wanted)) break;
            CGDisplayConfigRef config;
            if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) continue;
            CGConfigureDisplayOrigin(config, display.displayID, x, y);
            CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        }
        if (CGRectIsNull(bounds)) return die(1, @"the display never became active");
        printf("ready %.0f %.0f %.0f %.0f\n", bounds.origin.x, bounds.origin.y,
               bounds.size.width, bounds.size.height);
        fflush(stdout);
        dispatch_main();
    }
}
