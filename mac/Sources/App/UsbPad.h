#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A wired Xbox-type pad (GIP) that no macOS driver has taken.
@interface UsbPadInfo : NSObject
@property (nonatomic, readonly) uint64_t registryID;
@property (nonatomic, readonly) uint16_t vendorID, productID;
@property (nonatomic, readonly) NSString *name;
@end

/// Raw USB access from user space through IOUSBHost. Needs no driver or entitlement.
@interface UsbPadPort : NSObject
+ (NSArray<UsbPadInfo *> *)availablePads;
/// USB devices as macOS sees them, for troubleshooting.
+ (NSString *)report;
- (nullable instancetype)initWithRegistryID:(uint64_t)registryID error:(NSError **)error;
- (BOOL)writePacket:(NSData *)data error:(NSError **)error;
- (nullable NSData *)readPacketAndReturnError:(NSError **)error;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
