#import "DPVirtualDisplayBridge.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/NSGeometry.h>
#import <Foundation/NSValue.h>

const uint32_t DPVirtualDisplayVendorID = 0x4450; // "DP"

@protocol DPPrivCGVirtualDisplayMode <NSObject>
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@protocol DPPrivCGVirtualDisplaySettings <NSObject>
@property (nonatomic) unsigned int hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

@protocol DPPrivCGVirtualDisplayDescriptor <NSObject>
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id display, id error);
@end

@protocol DPPrivCGVirtualDisplay <NSObject>
- (nullable instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

@interface DPVirtualDisplayHandle ()
@property (nonatomic, strong, nullable) id<DPPrivCGVirtualDisplay> virtualDisplay;
@property (nonatomic, readwrite) uint32_t displayID;
@end

@implementation DPVirtualDisplayHandle

+ (BOOL)isSupported {
    Class dispCls = NSClassFromString(@"CGVirtualDisplay");
    Class descCls = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class setCls = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeCls = NSClassFromString(@"CGVirtualDisplayMode");
    if (!dispCls || !descCls || !setCls || !modeCls) {
        return NO;
    }
    if (![dispCls instancesRespondToSelector:@selector(initWithDescriptor:)] ||
        ![dispCls instancesRespondToSelector:@selector(applySettings:)] ||
        ![modeCls instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)]) {
        return NO;
    }
    return YES;
}

- (nullable instancetype)initWithName:(NSString *)name
                         logicalWidth:(NSUInteger)logicalWidth
                        logicalHeight:(NSUInteger)logicalHeight
                                hiDPI:(BOOL)hiDPI
                                queue:(dispatch_queue_t)queue {
    self = [super init];
    if (!self) {
        return nil;
    }
    if (![DPVirtualDisplayHandle isSupported]) {
        return nil;
    }

    NSUInteger clampedW = MIN(MAX(logicalWidth, 320), 2560);
    NSUInteger clampedH = MIN(MAX(logicalHeight, 320), 2560);
    NSUInteger scale = hiDPI ? 2 : 1;
    unsigned int pixelW = (unsigned int)MIN(clampedW * scale, 3840);
    unsigned int pixelH = (unsigned int)MIN(clampedH * scale, 3840);

    Class descCls = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class setCls = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeCls = NSClassFromString(@"CGVirtualDisplayMode");
    Class dispCls = NSClassFromString(@"CGVirtualDisplay");

    id<DPPrivCGVirtualDisplayDescriptor> descriptor = (id<DPPrivCGVirtualDisplayDescriptor>)[descCls new];
    if (!descriptor) {
        return nil;
    }
    descriptor.name = name;
    descriptor.maxPixelsWide = pixelW;
    descriptor.maxPixelsHigh = pixelH;
    descriptor.sizeInMillimeters = CGSizeMake((CGFloat)clampedW * 0.20, (CGFloat)clampedH * 0.20);
    descriptor.vendorID = DPVirtualDisplayVendorID;
    descriptor.productID = 0x5354; // "ST"
    descriptor.serialNum = 0x0001;
    descriptor.queue = queue;

    @try {
        NSObject *kvcDesc = (NSObject *)descriptor;
        [kvcDesc setValue:[NSValue valueWithPoint:NSMakePoint(0.3127, 0.3290)] forKey:@"whitePoint"];
        [kvcDesc setValue:[NSValue valueWithPoint:NSMakePoint(0.6400, 0.3300)] forKey:@"redPrimary"];
        [kvcDesc setValue:[NSValue valueWithPoint:NSMakePoint(0.3000, 0.6000)] forKey:@"greenPrimary"];
        [kvcDesc setValue:[NSValue valueWithPoint:NSMakePoint(0.1500, 0.0600)] forKey:@"bluePrimary"];
    } @catch (NSException *ignored) {
        (void)ignored;
    }

    __weak typeof(self) weakSelf = self;
    descriptor.terminationHandler = ^(id display, id error) {
        (void)display;
        (void)error;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            strongSelf.displayID = 0;
        }
    };

    id<DPPrivCGVirtualDisplayMode> mode = [(id<DPPrivCGVirtualDisplayMode>)[modeCls alloc]
        initWithWidth:pixelW
               height:pixelH
          refreshRate:60.0];
    if (!mode) {
        return nil;
    }

    id<DPPrivCGVirtualDisplaySettings> settings = (id<DPPrivCGVirtualDisplaySettings>)[setCls new];
    if (!settings) {
        return nil;
    }
    settings.hiDPI = hiDPI ? 1 : 0;
    settings.modes = @[mode];

    id<DPPrivCGVirtualDisplay> display = [(id<DPPrivCGVirtualDisplay>)[dispCls alloc]
        initWithDescriptor:descriptor];
    if (!display) {
        return nil;
    }

    if (![display applySettings:settings]) {
        return nil;
    }

    uint32_t resolvedID = (uint32_t)[display displayID];
    if (resolvedID == 0) {
        return nil;
    }

    _virtualDisplay = display;
    _displayID = resolvedID;
    return self;
}

- (void)invalidate {
    _virtualDisplay = nil;
    _displayID = 0;
}

- (void)dealloc {
    _virtualDisplay = nil;
}

@end
