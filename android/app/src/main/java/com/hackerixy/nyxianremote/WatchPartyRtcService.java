package com.hackerixy.nyxianremote;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONObject;
import org.webrtc.*;

import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

import io.socket.client.IO;
import io.socket.client.Socket;

/**
 * Direct WebRTC video and controller transport used alongside the room's
 * low-bandwidth JPEG fallback. The host supplies captured Remote Play frames.
 */
final class WatchPartyRtcService {
    interface Listener {
        void onState(String state);
        void onRemoteTrack(VideoTrack track);
        void onControlMessage(JSONObject message);
    }

    private final Context context;
    private final Listener listener;
    private final boolean host;
    private final AtomicBoolean closed = new AtomicBoolean(false);
    private final List<IceCandidate> pendingIce = new ArrayList<>();
    private EglBase egl;
    private PeerConnectionFactory factory;
    private PeerConnection peer;
    private VideoSource videoSource;
    private VideoTrack localTrack;
    private volatile VideoTrack remoteTrack;
    private SurfaceViewRenderer attachedRenderer;
    private DataChannel controlChannel;
    private Socket socket;
    private String roomId;
    private boolean makingOffer;
    private boolean joinedRoom;
    private boolean viewerPresent;
    private volatile boolean peerConnected;
    private final Handler signalingHandler = new Handler(Looper.getMainLooper());

    WatchPartyRtcService(Context context, String roomId, String token, boolean host, Listener listener) {
        this.context = context.getApplicationContext();
        this.roomId = roomId;
        this.host = host;
        this.listener = listener;
        initialize(token);
    }

    private void state(String value) {
        if (!closed.get() && listener != null) listener.onState(value);
    }

    private void initialize(String token) {
        try {
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions
                    .builder(context).createInitializationOptions());
            egl = EglBase.create();
            factory = PeerConnectionFactory.builder()
                    .setVideoEncoderFactory(new DefaultVideoEncoderFactory(egl.getEglBaseContext(), true, true))
                    .setVideoDecoderFactory(new DefaultVideoDecoderFactory(egl.getEglBaseContext()))
                    .createPeerConnectionFactory();

            IO.Options options = IO.Options.builder()
                    .setForceNew(true)
                    .setReconnection(true)
                    .setReconnectionAttempts(Integer.MAX_VALUE)
                    .setExtraHeaders(Collections.singletonMap("Authorization",
                            Collections.singletonList("Bearer " + token)))
                    .build();
            socket = IO.socket("https://watchusparty-api.onrender.com", options);
            registerSignaling();
            socket.connect();
            state("Connecting to Watch Party signaling…");
        } catch (Exception error) {
            state("WebRTC setup failed: " + error.getMessage());
        }
    }

    private void registerSignaling() {
        socket.on(Socket.EVENT_CONNECT, args -> {
            state("Connected to signaling");
            JSONObject payload = new JSONObject();
            try { payload.put("partyId", roomId); } catch (Exception ignored) {}
            AtomicBoolean ackResolved = new AtomicBoolean(false);
            Runnable ackTimeout = () -> {
                if (ackResolved.compareAndSet(false, true))
                    state("Joining the Watch Party signaling room timed out. Check the network and retry.");
            };
            signalingHandler.postDelayed(ackTimeout, 8000);
            socket.emit("party:join", new Object[]{payload}, ack -> {
                if (!ackResolved.compareAndSet(false, true)) return;
                signalingHandler.removeCallbacks(ackTimeout);
                boolean ok = ack != null && ack.length > 0 && ack[0] instanceof JSONObject
                        && ((JSONObject) ack[0]).optBoolean("ok", false);
                if (!ok) { state("Could not join live signal room. The invite may have expired."); return; }
                joinedRoom = true;
                if (host) {
                    preparePeer();
                    if (viewerPresent) makeOffer();
                    else state("Signaling ready — waiting for viewer…");
                }
            });
        });
        socket.on("party:state", args -> {
            if (!host || args == null || args.length == 0 || !(args[0] instanceof JSONObject)) return;
            JSONObject value = (JSONObject) args[0];
            if (value.optInt("activeCount", 0) >= 2) {
                viewerPresent = true;
                preparePeer();
                if (joinedRoom) makeOffer();
                else state("Viewer joined — waiting for signaling room confirmation…");
            } else {
                viewerPresent = false;
                state("Signaling ready — waiting for viewer…");
            }
        });
        socket.on("rtc:offer", args -> {
            if (host || args == null || args.length == 0 || !(args[0] instanceof JSONObject)) return;
            JSONObject payload = (JSONObject) args[0];
            if (!isCurrentRoom(payload)) return;
            receiveOffer(payload.optString("sdp", ""));
        });
        socket.on("rtc:answer", args -> {
            if (!host || peer == null || args == null || args.length == 0
                    || !(args[0] instanceof JSONObject)) return;
            JSONObject payload = (JSONObject) args[0];
            if (!isCurrentRoom(payload)) return;
            String sdp = payload.optString("sdp", "");
            if (sdp.isEmpty()) { state("Viewer sent an empty WebRTC answer."); return; }
            peer.setRemoteDescription(new SdpObserverAdapter() {
                @Override public void onSetSuccess() { flushIce(); state("Negotiating secure video…"); }
                @Override public void onSetFailure(String error) { state("Could not apply viewer answer: " + error); }
            }, new SessionDescription(SessionDescription.Type.ANSWER, sdp));
        });
        socket.on("rtc:ice", args -> {
            if (args == null || args.length == 0 || !(args[0] instanceof JSONObject)) return;
            JSONObject payload = (JSONObject) args[0];
            if (!isCurrentRoom(payload)) return;
            JSONObject value = payload.optJSONObject("candidate");
            if (value == null) return;
            String candidateText = value.optString("candidate", "");
            if (candidateText.isEmpty()) return;
            IceCandidate candidate = new IceCandidate(value.optString("sdpMid", null),
                    value.optInt("sdpMLineIndex", 0), candidateText);
            addIce(candidate);
        });
        socket.on("rtc:hangup", args -> {
            resetPeer();
            viewerPresent = false;
            state("Viewer disconnected");
        });
        socket.on("server:error", args -> {
            String message = args != null && args.length > 0 && args[0] instanceof JSONObject
                    ? ((JSONObject) args[0]).optString("message", "Signaling rejected") : "Signaling rejected";
            state(message);
        });
        socket.on(Socket.EVENT_DISCONNECT, args -> {
            joinedRoom = false;
            viewerPresent = false;
            resetPeer();
            state("Signaling disconnected — reconnecting and rebuilding the peer connection…");
        });
        socket.on(Socket.EVENT_CONNECT_ERROR, args -> {
            String detail = args != null && args.length > 0 ? String.valueOf(args[0]) : "network unavailable";
            state("Signaling connection error: " + detail);
        });
    }

    private void publishRemoteTrack(VideoTrack track) {
        if (track == null || closed.get()) return;
        // Store the track before notifying the Activity. ICE can deliver a
        // track before the Activity has assigned this service to watchPartyRtc;
        // keeping it here lets attachCurrentTrack recover that callback race.
        remoteTrack = track;
        if (listener != null) listener.onRemoteTrack(track);
    }

    private boolean isCurrentRoom(JSONObject payload) {
        String eventRoom = payload.optString("partyId", roomId);
        return roomId != null && roomId.equals(eventRoom);
    }
    private synchronized void preparePeer() {
        if (peer != null || factory == null || closed.get()) return;
        PeerConnection.RTCConfiguration config = new PeerConnection.RTCConfiguration(Arrays.asList(
                PeerConnection.IceServer.builder("stun:stun.l.google.com:19302").createIceServer(),
                PeerConnection.IceServer.builder("stun:stun1.l.google.com:19302").createIceServer(),
                PeerConnection.IceServer.builder("stun:stun.cloudflare.com:3478").createIceServer()));
        config.sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN;
        peer = factory.createPeerConnection(config, new PeerConnection.Observer() {
            @Override public void onSignalingChange(PeerConnection.SignalingState state) {}
            @Override public void onIceConnectionChange(PeerConnection.IceConnectionState state) {
                peerConnected = state == PeerConnection.IceConnectionState.CONNECTED
                        || state == PeerConnection.IceConnectionState.COMPLETED;
                if (peerConnected) state("WebRTC video connected");
                else if (state == PeerConnection.IceConnectionState.DISCONNECTED)
                    state("WebRTC connection disconnected; JPEG relay fallback is active while recovery is attempted");
                else if (state == PeerConnection.IceConnectionState.FAILED)
                    state("WebRTC connection failed; JPEG relay fallback remains available");
            }
            @Override public void onStandardizedIceConnectionChange(PeerConnection.IceConnectionState state) {}
            @Override public void onConnectionChange(PeerConnection.PeerConnectionState state) {}
            @Override public void onIceConnectionReceivingChange(boolean receiving) {}
            @Override public void onIceGatheringChange(PeerConnection.IceGatheringState state) {}
            @Override public void onIceCandidate(IceCandidate candidate) {
                JSONObject item = new JSONObject();
                JSONObject value = new JSONObject();
                try {
                    value.put("candidate", candidate.sdp);
                    value.put("sdpMid", candidate.sdpMid);
                    value.put("sdpMLineIndex", candidate.sdpMLineIndex);
                    item.put("partyId", roomId);
                    item.put("candidate", value);
                    if (socket != null && socket.connected()) socket.emit("rtc:ice", item);
                } catch (Exception ignored) {}
            }
            @Override public void onIceCandidatesRemoved(IceCandidate[] candidates) {}
            @Override public void onAddStream(MediaStream stream) {
                if (!stream.videoTracks.isEmpty()) publishRemoteTrack(stream.videoTracks.get(0));
            }
            @Override public void onRemoveStream(MediaStream stream) { remoteTrack = null; peerConnected = false; }
            @Override public void onDataChannel(DataChannel channel) { attachChannel(channel); }
            @Override public void onRenegotiationNeeded() {}
            @Override public void onAddTrack(RtpReceiver receiver, MediaStream[] streams) {
                if (receiver.track() instanceof VideoTrack)
                    publishRemoteTrack((VideoTrack) receiver.track());
            }
            @Override public void onTrack(RtpTransceiver transceiver) {
                if (transceiver.getReceiver().track() instanceof VideoTrack)
                    publishRemoteTrack((VideoTrack) transceiver.getReceiver().track());
            }
        });
        if (peer == null) { state("Could not create WebRTC connection"); return; }
        if (host) {
            DataChannel.Init init = new DataChannel.Init();
            init.ordered = true;
            controlChannel = peer.createDataChannel("nyxian-controller", init);
            attachChannel(controlChannel);
            videoSource = factory.createVideoSource(false);
            localTrack = factory.createVideoTrack("nyxian-screen", videoSource);
            peer.addTrack(localTrack, Collections.singletonList("nyxian-watch-party"));
        }
    }

    private void attachChannel(DataChannel channel) {
        controlChannel = channel;
        channel.registerObserver(new DataChannel.Observer() {
            @Override public void onBufferedAmountChange(long previousAmount) {}
            @Override public void onStateChange() { state(channel.state() == DataChannel.State.OPEN
                    ? "Secure controller channel ready" : "Waiting for controller channel…"); }
            @Override public void onMessage(DataChannel.Buffer buffer) {
                if (buffer.binary || listener == null) return;
                ByteBuffer data = buffer.data;
                byte[] bytes = new byte[data.remaining()];
                data.get(bytes);
                try { listener.onControlMessage(new JSONObject(new String(bytes, java.nio.charset.StandardCharsets.UTF_8))); }
                catch (Exception ignored) {}
            }
        });
    }

    private void makeOffer() {
        if (!host || peer == null || makingOffer || peer.signalingState() != PeerConnection.SignalingState.STABLE) return;
        makingOffer = true;
        peer.createOffer(new SdpObserverAdapter() {
            @Override public void onCreateSuccess(SessionDescription offer) {
                peer.setLocalDescription(new SdpObserverAdapter() {
                    @Override public void onSetSuccess() {
                        makingOffer = false;
                        JSONObject payload = new JSONObject();
                        try { payload.put("partyId", roomId); payload.put("sdp", offer.description); socket.emit("rtc:offer", payload); }
                        catch (Exception ignored) {}
                        state("Waiting for viewer…");
                    }
                    @Override public void onSetFailure(String error) { makingOffer = false; state("Could not set local offer: " + error); }
                }, offer);
            }
            @Override public void onCreateFailure(String error) { makingOffer = false; state("Could not create offer: " + error); }
        }, new MediaConstraints());
    }

    private void receiveOffer(String sdp) {
        preparePeer();
        if (peer == null || sdp.isEmpty()) return;
        peer.setRemoteDescription(new SdpObserverAdapter() {
            @Override public void onSetSuccess() {
                flushIce();
                peer.createAnswer(new SdpObserverAdapter() {
                    @Override public void onCreateSuccess(SessionDescription answer) {
                        peer.setLocalDescription(new SdpObserverAdapter() {
                            @Override public void onSetSuccess() {
                                JSONObject payload = new JSONObject();
                                try { payload.put("partyId", roomId); payload.put("sdp", answer.description); socket.emit("rtc:answer", payload); }
                                catch (Exception ignored) {}
                                state("Connecting to host video…");
                            }
                            @Override public void onSetFailure(String error) { state("Could not set answer: " + error); }
                        }, answer);
                    }
                    @Override public void onCreateFailure(String error) { state("Could not create answer: " + error); }
                }, new MediaConstraints());
            }
            @Override public void onSetFailure(String error) { state("Could not apply host offer: " + error); }
        }, new SessionDescription(SessionDescription.Type.OFFER, sdp));
    }

    private synchronized void addIce(IceCandidate candidate) {
        if (peer == null || peer.getRemoteDescription() == null) pendingIce.add(candidate);
        else peer.addIceCandidate(candidate);
    }

    private synchronized void flushIce() {
        if (peer == null || peer.getRemoteDescription() == null) return;
        for (IceCandidate candidate : pendingIce) peer.addIceCandidate(candidate);
        pendingIce.clear();
    }

    synchronized void pushFrame(Bitmap bitmap) {
        if (!host || bitmap == null || videoSource == null || closed.get()) return;
        int width = Math.min(1280, bitmap.getWidth());
        int height = Math.min(720, bitmap.getHeight());
        width &= ~1; height &= ~1;
        if (width < 2 || height < 2) return;
        Bitmap scaled = bitmap.getWidth() == width && bitmap.getHeight() == height
                ? bitmap : Bitmap.createScaledBitmap(bitmap, width, height, true);
        int[] pixels = new int[width * height];
        scaled.getPixels(pixels, 0, width, 0, 0, width, height);
        JavaI420Buffer buffer = JavaI420Buffer.allocate(width, height);
        ByteBuffer y = buffer.getDataY(), u = buffer.getDataU(), v = buffer.getDataV();
        int strideY = buffer.getStrideY(), strideU = buffer.getStrideU(), strideV = buffer.getStrideV();
        for (int row=0; row<height; row++) for (int col=0; col<width; col++) {
            int color=pixels[row*width+col], red=Color.red(color), green=Color.green(color), blue=Color.blue(color);
            y.put(row*strideY+col,(byte)Math.max(0,Math.min(255,((66*red+129*green+25*blue+128)>>8)+16)));
        }
        for (int row=0; row<height; row+=2) for (int col=0; col<width; col+=2) {
            int r=0,g=0,b=0;
            for(int dy=0;dy<2;dy++)for(int dx=0;dx<2;dx++){int color=pixels[(row+dy)*width+col+dx];r+=Color.red(color);g+=Color.green(color);b+=Color.blue(color);}
            r>>=2;g>>=2;b>>=2;int index=(row/2);
            u.put(index*strideU+col/2,(byte)Math.max(0,Math.min(255,((-38*r-74*g+112*b+128)>>8)+128)));
            v.put(index*strideV+col/2,(byte)Math.max(0,Math.min(255,((112*r-94*g-18*b+128)>>8)+128)));
        }
        VideoFrame frame = new VideoFrame(buffer, 0, System.nanoTime());
        videoSource.getCapturerObserver().onFrameCaptured(frame);
        frame.release();
        if (scaled != bitmap) scaled.recycle();
    }

    boolean isControlChannelOpen() {
        return !closed.get() && controlChannel != null
                && controlChannel.state() == DataChannel.State.OPEN;
    }

    boolean isConnected() {
        return !closed.get() && peerConnected && (host || remoteTrack != null);
    }

    void sendControl(JSONObject message) {
        if (!isControlChannelOpen()) return;
        byte[] bytes = message.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
        controlChannel.send(new DataChannel.Buffer(ByteBuffer.wrap(bytes), false));
    }

    void attachRenderer(SurfaceViewRenderer renderer) {
        if (renderer == null || egl == null || closed.get()) return;
        renderer.init(egl.getEglBaseContext(), null);
        renderer.setEnableHardwareScaler(true);
        renderer.setMirror(false);
    }

    synchronized void renderTrack(VideoTrack track, SurfaceViewRenderer renderer) {
        if (track == null || renderer == null) return;
        if (attachedRenderer == renderer && remoteTrack == track) return;
        if (remoteTrack != null && attachedRenderer != null) remoteTrack.removeSink(attachedRenderer);
        remoteTrack = track;
        attachedRenderer = renderer;
        track.addSink(renderer);
    }

    void attachCurrentTrack(SurfaceViewRenderer renderer) {
        if (remoteTrack != null && renderer != null) renderTrack(remoteTrack, renderer);
    }

    synchronized void detachRenderer(SurfaceViewRenderer renderer) {
        if (renderer == null || attachedRenderer != renderer) return;
        if (remoteTrack != null) remoteTrack.removeSink(renderer);
        attachedRenderer = null;
    }

    private synchronized void resetPeer() {
        if (attachedRenderer != null && remoteTrack != null) {
            remoteTrack.removeSink(attachedRenderer);
        }
        attachedRenderer = null;
        if (controlChannel != null) {
            try { controlChannel.unregisterObserver(); } catch (Exception ignored) {}
            try { controlChannel.close(); } catch (Exception ignored) {}
            try { controlChannel.dispose(); } catch (Exception ignored) {}
        }
        controlChannel = null;
        if (peer != null) {
            try { peer.close(); } catch (Exception ignored) {}
            try { peer.dispose(); } catch (Exception ignored) {}
        }
        peer = null;
        if (remoteTrack != null) {
            try { remoteTrack.dispose(); } catch (Exception ignored) {}
        }
        remoteTrack = null;
        if (localTrack != null) {
            try { localTrack.dispose(); } catch (Exception ignored) {}
        }
        localTrack = null;
        if (videoSource != null) {
            try { videoSource.dispose(); } catch (Exception ignored) {}
        }
        videoSource = null;
        pendingIce.clear();
        makingOffer = false;
        peerConnected = false;
        joinedRoom = false;
        viewerPresent = false;
    }

    void disconnect() {
        signalingHandler.removeCallbacksAndMessages(null);
        if (!closed.compareAndSet(false, true)) return;
        try {
            if (socket != null && roomId != null) {
                JSONObject payload = new JSONObject(); payload.put("partyId", roomId); socket.emit("rtc:hangup", payload);
            }
        } catch (Exception ignored) {}
        resetPeer();
        if (socket != null) { socket.disconnect(); socket.close(); }
        if (factory != null) factory.dispose();
        if (egl != null) egl.release();
        pendingIce.clear();
    }

    private abstract static class SdpObserverAdapter implements SdpObserver {
        @Override public void onCreateSuccess(SessionDescription description) {}
        @Override public void onSetSuccess() {}
        @Override public void onCreateFailure(String error) {}
        @Override public void onSetFailure(String error) {}
    }
}
