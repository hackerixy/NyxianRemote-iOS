# NyxianRemote Watch Party — WebRTC upgrade

## Current transport

- Gameplay video is captured from the active Chiaki frame buffer in the host app and sent directly to the viewer with WebRTC.
- Video is paced at up to 30 frames per second.
- Socket.IO on WatchUsParty is used only for authenticated room signaling (offer, answer, ICE candidates, and hangup).
- Text chat continues to use the WatchUsParty party chat API.
- WebRTC's microphone audio track provides voice chat between host and viewer.

## Network requirements

The client currently advertises public STUN servers. STUN-only peer connections work on many home/mobile networks but cannot traverse every symmetric NAT or restrictive firewall. A production deployment needs TURN. Configure a trusted TURN provider and add its ICE server credentials to the app's RTC configuration before claiming universal connectivity.

## Audio scope

The current WebRTC audio track is microphone/voice chat. It does not yet inject the PS5 game's decoded audio into the WebRTC stream. Direct game-audio forwarding requires a ReplayKit broadcast extension or a custom WebRTC audio-device integration and must be tested against Chiaki's audio output path.

## Runtime validation still required

Build success is not proof of a successful peer connection. Test on two physical devices on different networks, verify offer/answer and ICE exchange, confirm 30 FPS video stability, voice chat, reconnects, background behavior, and battery/thermal load.
