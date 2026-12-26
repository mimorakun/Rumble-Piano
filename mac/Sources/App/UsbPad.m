#import "UsbPad.h"
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>

static id Property(io_service_t s, NSString *key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(s, (__bridge CFStringRef)key, kCFAllocatorDefault, 0));
}
static int Number(io_service_t s, NSString *key) {
    id v = Property(s, key);
    return [v isKindOfClass:NSNumber.class] ? [v intValue] : -1;
}
static NSString *ClassName(io_service_t s) {
    io_name_t name = "";
    IOObjectGetClass(s, name);
    return @(name);
}
static void EachChild(io_service_t s, void (^body)(io_service_t child, BOOL *stop)) {
    io_iterator_t it = 0;
    if (IORegistryEntryGetChildIterator(s, kIOServicePlane, &it) != KERN_SUCCESS) return;
    BOOL stop = NO;
    for (io_service_t c; !stop && (c = IOIteratorNext(it)); IOObjectRelease(c)) body(c, &stop);
    IOObjectRelease(it);
}
static void EachDevice(void (^body)(io_service_t device)) {
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(MACH_PORT_NULL, IOServiceMatching("IOUSBHostDevice"), &it) != KERN_SUCCESS) return;
    for (io_service_t d; (d = IOIteratorNext(it)); IOObjectRelease(d)) body(d);
    IOObjectRelease(it);
}

/// Class FF, subclass 47, protocol D0 is how these pads describe themselves.
static BOOL IsGip(io_service_t s, NSString *prefix) {
    return Number(s, [prefix stringByAppendingString:@"Class"]) == 0xFF
        && Number(s, [prefix stringByAppendingString:@"SubClass"]) == 0x47
        && Number(s, [prefix stringByAppendingString:@"Protocol"]) == 0xD0;
}
static BOOL IsInterface(io_service_t s) { return IOObjectConformsTo(s, "IOUSBHostInterface"); }
static BOOL IsClient(io_service_t s) { return IOObjectConformsTo(s, "IOUserClient"); }

static BOOL IsGipPad(io_service_t device) {
    __block BOOL found = IsGip(device, @"bDevice");
    if (!found) EachChild(device, ^(io_service_t c, BOOL *stop) {
        if (IsInterface(c) && IsGip(c, @"bInterface")) { found = YES; *stop = YES; }
    });
    return found;
}
/// True when a macOS driver (such as the one for Microsoft's own pads) is using it.
static BOOL HasDriver(io_service_t device) {
    __block BOOL found = NO;
    EachChild(device, ^(io_service_t c, BOOL *stop) {
        if (IsInterface(c)) {
            if (IsGip(c, @"bInterface")) EachChild(c, ^(io_service_t d, BOOL *stop2) { if (!IsClient(d)) found = YES; });
        } else if ([ClassName(c) containsString:@"Xbox"]) found = YES;
    });
    return found;
}

@implementation UsbPadInfo
- (instancetype)initWithDevice:(io_service_t)d {
    if ((self = [super init])) {
        IORegistryEntryGetRegistryEntryID(d, &_registryID);
        _vendorID = (uint16_t)Number(d, @"idVendor");
        _productID = (uint16_t)Number(d, @"idProduct");
        id name = Property(d, @"USB Product Name") ?: Property(d, @"kUSBProductString");
        _name = [name isKindOfClass:NSString.class] && [name length] ? name : @"Xbox対応パッド";
    }
    return self;
}
@end

@implementation UsbPadPort {
    IOUSBHostDevice *_device;
    IOUSBHostInterface *_interface;
    IOUSBHostPipe *_in, *_out;
    NSUInteger _inSize;
}

+ (NSArray<UsbPadInfo *> *)availablePads {
    NSMutableArray *result = [NSMutableArray array];
    EachDevice(^(io_service_t d) {
        if (IsGipPad(d) && !HasDriver(d)) [result addObject:[[UsbPadInfo alloc] initWithDevice:d]];
    });
    return result;
}

+ (NSString *)report {
    NSMutableString *s = [NSMutableString string];
    EachDevice(^(io_service_t d) {
        UsbPadInfo *i = [[UsbPadInfo alloc] initWithDevice:d];
        id name = Property(d, @"USB Product Name") ?: @"(名前なし)";
        [s appendFormat:@"- %04x:%04x %@ class %02x/%02x/%02x 構成 %d%@\n", i.vendorID, i.productID, name,
            Number(d, @"bDeviceClass") & 255, Number(d, @"bDeviceSubClass") & 255, Number(d, @"bDeviceProtocol") & 255,
            Number(d, @"kUSBCurrentConfiguration"), IsGipPad(d) ? (HasDriver(d) ? @" [Xbox方式・macOSが使用中]" : @" [Xbox方式]") : @""];
        EachChild(d, ^(io_service_t c, BOOL *stop) {
            NSMutableArray *users = [NSMutableArray array];
            EachChild(c, ^(io_service_t u, BOOL *stop2) { [users addObject:ClassName(u)]; });
            [s appendFormat:@"    %@", ClassName(c)];
            if (IsInterface(c)) [s appendFormat:@" %d %02x/%02x/%02x", Number(c, @"bInterfaceNumber"), Number(c, @"bInterfaceClass") & 255,
                Number(c, @"bInterfaceSubClass") & 255, Number(c, @"bInterfaceProtocol") & 255];
            [s appendFormat:@"%@\n", users.count ? [@" ← " stringByAppendingString:[users componentsJoinedByString:@", "]] : @""];
        });
    });
    return s.length ? s : @"USB機器が見つかりません\n";
}

static io_service_t CopyGipInterface(io_service_t device) {
    __block io_service_t found = 0;
    EachChild(device, ^(io_service_t c, BOOL *stop) {
        if (IsInterface(c) && IsGip(c, @"bInterface") && Number(c, @"bInterfaceNumber") == 0) {
            IOObjectRetain(c); found = c; *stop = YES;
        }
    });
    return found;
}

static NSError *Failure(NSString *text, NSError *cause) {
    if (cause) text = [text stringByAppendingFormat:@"（%@ 0x%08lx）", cause.localizedDescription, (long)cause.code & 0xffffffff];
    return [NSError errorWithDomain:@"RumblePiano.USB" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
}

- (instancetype)initWithRegistryID:(uint64_t)registryID error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSError *cause = nil;
    io_service_t device = IOServiceGetMatchingService(MACH_PORT_NULL, IORegistryEntryIDMatching(registryID));
    if (!device) { if (error) *error = Failure(@"USBパッドが見つかりません", nil); return nil; }
    io_service_t interface = CopyGipInterface(device);
    if (!interface) {
        // No driver matched, so nobody has configured the pad yet.
        _device = [[IOUSBHostDevice alloc] initWithIOService:device options:IOUSBHostObjectInitOptionsNone queue:nil error:&cause interestHandler:nil];
        const IOUSBConfigurationDescriptor *c = _device ? [_device configurationDescriptorWithIndex:0 error:&cause] : NULL;
        if (!c || ![_device configureWithValue:c->bConfigurationValue matchInterfaces:NO error:&cause]) {
            IOObjectRelease(device);
            [self cancel];
            if (error) *error = Failure(@"USBパッドを準備できません", cause);
            return nil;
        }
        for (int i = 0; i < 50 && !(interface = CopyGipInterface(device)); i++) usleep(20000);
    }
    IOObjectRelease(device);
    if (interface) {
        _interface = [[IOUSBHostInterface alloc] initWithIOService:interface options:IOUSBHostObjectInitOptionsNone queue:nil error:&cause interestHandler:nil];
        IOObjectRelease(interface);
    }
    if (_interface) {
        const IOUSBConfigurationDescriptor *c = _interface.configurationDescriptor;
        const IOUSBInterfaceDescriptor *d = _interface.interfaceDescriptor;
        const IOUSBDescriptorHeader *at = (const IOUSBDescriptorHeader *)d;
        const IOUSBEndpointDescriptor *e;
        while ((e = IOUSBGetNextEndpointDescriptor(c, d, at))) {
            at = (const IOUSBDescriptorHeader *)e;
            if ((e->bmAttributes & 3) != 3) continue; // interrupt endpoints only
            IOUSBHostPipe *pipe = [_interface copyPipeWithAddress:e->bEndpointAddress error:&cause];
            if (e->bEndpointAddress & 0x80) { if (!_in) { _in = pipe; _inSize = MAX(64, OSSwapLittleToHostInt16(e->wMaxPacketSize) & 0x7ff); } }
            else if (!_out) _out = pipe;
        }
    }
    if (!_in || !_out) {
        [self cancel];
        if (error) *error = Failure(@"USBパッドを開けません。ほかのアプリが使っている可能性があります", cause);
        return nil;
    }
    return self;
}

// Interrupt transfers take no timeout; cancel ends them.
- (BOOL)writePacket:(NSData *)data error:(NSError **)error {
    NSUInteger n = 0;
    return [_out sendIORequestWithData:[data mutableCopy] bytesTransferred:&n completionTimeout:0 error:error];
}

- (NSData *)readPacketAndReturnError:(NSError **)error {
    NSMutableData *data = [NSMutableData dataWithLength:_inSize];
    NSUInteger n = 0;
    if (![_in sendIORequestWithData:data bytesTransferred:&n completionTimeout:0 error:error]) return nil;
    data.length = MIN(n, data.length);
    return data;
}

- (void)cancel {
    [_in abortWithError:nil];
    [_out abortWithError:nil];
    [_interface destroy];
    [_device destroy];
}
@end
