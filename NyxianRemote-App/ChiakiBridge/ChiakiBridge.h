#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ChiakiBridge : NSObject
- (NSString *)engineStatus;
@end

#ifdef __cplusplus
extern "C" {
#endif
const char *nyxian_chiaki_engine_status(void);
const char *nyxian_pair_ps5(const char *ip, const char *base64_account_id, const char *registration_pin);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
