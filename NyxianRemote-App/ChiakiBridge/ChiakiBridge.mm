#import "ChiakiBridge.h"

@implementation ChiakiBridge
- (NSString *)engineStatus {
    return @"Chiaki-ng runtime not linked: iOS core archive set is incomplete";
}
@end

extern "C" const char *nyxian_chiaki_engine_status(void) {
    return "Chiaki-ng runtime not linked: iOS core archive set is incomplete";
}
