#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

extern const uint32_t DPVirtualDisplayVendorID;

/// Runtime-guarded wrapper around macOS private `CGVirtualDisplay` APIs so DingPin can create
/// aspect-matched portrait or landscape remote stage displays without link-time private symbol imports.
@interface DPVirtualDisplayHandle : NSObject

+ (BOOL)isSupported;

- (nullable instancetype)initWithName:(NSString *)name
                         logicalWidth:(NSUInteger)logicalWidth
                        logicalHeight:(NSUInteger)logicalHeight
                                hiDPI:(BOOL)hiDPI
                                queue:(dispatch_queue_t)queue NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) uint32_t displayID;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
