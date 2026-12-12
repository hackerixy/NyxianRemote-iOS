#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

@interface ChiakiBridge : NSObject
- (NSString *)engineStatus;
@end

#ifdef __cplusplus
extern "C" {
#endif
const char *nyxian_chiaki_engine_status(void);
const char *nyxian_pair_ps5(const char *ip, const char *base64_account_id, const char *registration_pin);
void nyxian_reset_psn_pair_status(void);
const char *nyxian_pair_ps5_via_psn(void);
const char *nyxian_psn_pair_status(void);
const char *nyxian_start_local_stream(const char *base64_account_id, const char *hardware_id, uint32_t height, uint32_t fps, uint32_t bitrate_kbps, uint32_t audio_buffer_ms, uint8_t audio_enabled, uint8_t reconnect, uint8_t over_internet);
const char *nyxian_stream_status(void);
const char *nyxian_stream_statistics(void);
void nyxian_stop_stream(void);
UIImage * _Nullable nyxian_copy_latest_frame_image(void);
void nyxian_send_controller_state(uint32_t buttons, uint8_t l2, uint8_t r2, int16_t left_x, int16_t left_y, int16_t right_x, int16_t right_y);
void nyxian_send_controller_state_for_seat(uint8_t seat, uint32_t buttons, uint8_t l2, uint8_t r2, int16_t left_x, int16_t left_y, int16_t right_x, int16_t right_y);
const char *nyxian_add_player_seat(const char *account_id_decimal);
const char *nyxian_enter_seat_passcode(uint8_t seat, const char *passcode);
int nyxian_is_player2_seat_ready(void);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
