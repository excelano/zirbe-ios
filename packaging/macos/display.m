// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A Retina display for the Mac screenshots, on a machine whose own screen is
// too small: it prints the display's origin and stays until it is stopped.
// CGVirtualDisplay is in CoreGraphics but in no public header.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(copy) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI;
@property(retain) NSArray *modes;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

int main(void) {
    @autoreleasepool {
        const unsigned int width = 1920, height = 1200;
        CGVirtualDisplayDescriptor *descriptor = [CGVirtualDisplayDescriptor new];
        descriptor.queue = dispatch_get_main_queue();
        descriptor.name = @"Screenshots";
        descriptor.maxPixelsWide = width * 2;
        descriptor.maxPixelsHigh = height * 2;
        descriptor.sizeInMillimeters = CGSizeMake(600, 375);
        descriptor.productID = 1;
        descriptor.vendorID = 1;
        descriptor.serialNum = 1;
        CGVirtualDisplay *display = [[CGVirtualDisplay alloc] initWithDescriptor:descriptor];
        CGVirtualDisplaySettings *settings = [CGVirtualDisplaySettings new];
        settings.hiDPI = 1;
        settings.modes = @[ [[CGVirtualDisplayMode alloc] initWithWidth:width height:height refreshRate:60] ];
        if (display == nil || ![display applySettings:settings]) {
            fprintf(stderr, "no virtual display could be made\n");
            return 1;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            CGRect bounds = CGDisplayBounds(display.displayID);
            CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display.displayID);
            fprintf(stderr, "%.0fx%.0f, %zu pixels wide\n", bounds.size.width, bounds.size.height, CGDisplayModeGetPixelWidth(mode));
            CGDisplayModeRelease(mode);
            printf("%.0f %.0f\n", bounds.origin.x, bounds.origin.y);
            fflush(stdout);
        });
        dispatch_main();
    }
}
