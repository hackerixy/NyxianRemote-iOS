package com.hackerixy.nyxianremote;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Color;
import android.graphics.Bitmap;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.ViewGroup;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.inputmethod.InputMethodManager;
import android.content.Context;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ImageView;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import android.widget.Spinner;
import android.widget.ArrayAdapter;
import android.widget.FrameLayout;
import android.os.Handler;
import android.os.Looper;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.UUID;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.WriterException;
import com.google.zxing.qrcode.QRCodeWriter;

public final class MainActivity extends Activity {
    static { System.loadLibrary("nyxian_discovery"); }
    private static native String nativeDiscover();
    static { System.loadLibrary("nyxian_decoder"); }
    private static native String nativeInitialize();
    private native String nativeSignInWithQr(String correlationId);
    private native String nativePairAtHome(String host, String pin);
    private native void nativeSetSurface(Surface surface);
    private native int nativeConfigureDecoder(String mime, int width, int height);
    private native int nativeQueueVideoFrame(byte[] frame, boolean render);
    private native void nativeStopDecoder();
    private native void nativeReleaseSurface();
    private native String nativeStartRemotePlay(Surface surface, int height, int fps, int bitrateKbps);
    private native String nativeStopRemotePlay();
    private native String nativeSessionStatus();
    private native boolean nativeSendControllerState(int seat, int buttons, int leftX, int leftY, int rightX, int rightY, int l2, int r2);
    private native String nativeAddLocalPlayer(String accountId);
    private native String nativeStartWatchParty();
    private native String nativeInviteWatchPartyGuest();
    private native String nativeWatchPartyText();
    private native String nativeStopWatchParty();
    private native String nativeAcceptWatchPartyReply(String reply);
    private native String nativeVerifyWatchPartyGuest(String code);
    private native String nativeGiveWatchPartyGuestSeat(String accountId);
    private native String nativeFindPsnChat(String peerAccountId);
    private native String nativeSendPsnChat(String message);
    private native String nativeReadPsnChat();
    private int controllerButtons = 0;
    private int leftX, leftY, rightX, rightY;
    private boolean twoControllerMode = false;
    private final Map<Integer, Integer> gamepadSeats = new HashMap<>();
    private final Map<Integer, Integer> gamepadButtons = new HashMap<>();
    private final Map<Integer, int[]> gamepadAxes = new HashMap<>();
    private EditText playerTwoAccountInput;
    private Spinner qualityPicker;
    private int nextGamepadSeat = 0;
    private final Handler chatHandler = new Handler(Looper.getMainLooper());
    private final Handler sessionHandler = new Handler(Looper.getMainLooper());
    private Button floatingChatButton;
    private EditText chatPeerInput;
    private EditText chatMessageInput;
    private TextView chatHistory;
    private AlertDialog chatDialog;
    private String lastChatLine = "";

    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private LinearLayout root;
    private TextView status, consoleTitle, consoleDetails, qrDetails, watchPartyDetails;
    private SurfaceView streamSurface;
    private ImageView qrImage;
    private EditText ipInput, pairingPinInput, watchReplyInput, watchCodeInput, watchGuestAccountInput;
    private String savedIp = "";
    private String savedName = "My PlayStation 5";
    private static final int BG = Color.rgb(9, 12, 22);
    private static final int CARD = Color.rgb(22, 27, 43);
    private static final int ACCENT = Color.rgb(70, 120, 255);

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(0);
        var prefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        savedIp = prefs.getString("ip", "");
        savedName = prefs.getString("name", "My PlayStation 5");
        buildUI();
        refreshConsole();
        status.setText(nativeInitialize() + "\n" +
                (SecureStore.selfTest(getApplicationContext())
                    ? "Android Keystore encryption is available."
                    : "WARNING: Android Keystore secure storage is unavailable."));
    }

    private int dp(float value) { return (int)(value * getResources().getDisplayMetrics().density + 0.5f); }
    private TextView text(String value, int size, int color, boolean bold) {
        TextView v = new TextView(this);
        v.setText(value);
        v.setTextSize(size);
        v.setTextColor(color);
        v.setIncludeFontPadding(false);
        if (bold) v.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        return v;
    }
    private LinearLayout column() {
        LinearLayout v = new LinearLayout(this); v.setOrientation(LinearLayout.VERTICAL);
        return v;
    }
    private void pad(View v, int all) { v.setPadding(dp(all), dp(all), dp(all), dp(all)); }
    private void buildUI() {
        ScrollView scroll = new ScrollView(this); scroll.setFillViewport(true);
        root = column(); root.setBackgroundColor(BG); root.setPadding(dp(20), dp(22), dp(20), dp(30));
        scroll.addView(root); setContentView(scroll);

        TextView brand = text("◉  NYXIAN", 19, Color.WHITE, true);
        brand.setLetterSpacing(0.12f); root.addView(brand);
        TextView hero = text("Your games.\nYour screen.", 32, Color.WHITE, true);
        LinearLayout.LayoutParams heroLp = new LinearLayout.LayoutParams(-1, -2); heroLp.topMargin = dp(24);
        root.addView(hero, heroLp);
        TextView tag = text("PLAYSTATION REMOTE PLAY", 11, ACCENT, true); tag.setLetterSpacing(0.18f);
        root.addView(tag);
        TextView subtitle = text("Connect your console and play anywhere.", 13, 0xFF9DA8C0, false);
        root.addView(subtitle, top(8));

        LinearLayout video = card();
        video.addView(text("VIDEO OUTPUT  •  HARDWARE DECODER", 11, 0xFF9DA8C0, true));
        streamSurface = new SurfaceView(this);
        streamSurface.setBackgroundColor(Color.BLACK);
        LinearLayout.LayoutParams surfaceLp = new LinearLayout.LayoutParams(-1, dp(205));
        surfaceLp.topMargin = dp(12);
        video.addView(streamSurface, surfaceLp);
        TextView videoHint = text("Waiting for a Remote Play session", 12, 0xFF9DA8C0, false);
        videoHint.setGravity(Gravity.CENTER);
        video.addView(videoHint, top(8));
        qualityPicker = new Spinner(this);
        ArrayAdapter<String> qualityAdapter = new ArrayAdapter<>(this,
                android.R.layout.simple_spinner_item,
                new String[]{"Balanced • 720p 60 FPS", "High • 1080p 60 FPS", "Data saver • 540p 30 FPS"});
        qualityAdapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        qualityPicker.setAdapter(qualityAdapter);
        video.addView(text("STREAM QUALITY", 11, 0xFF9DA8C0, true), top(12));
        video.addView(qualityPicker, top(6));
        Button startStream = button("START REMOTE PLAY");
        startStream.setOnClickListener(v -> startRemotePlay());
        video.addView(startStream, top(12));
        Button stopStream = button("DISCONNECT");
        stopStream.setOnClickListener(v -> stopRemotePlay());
        video.addView(stopStream, top(8));
        LinearLayout touchRowOne = new LinearLayout(this);
        touchRowOne.setOrientation(LinearLayout.HORIZONTAL);
        addTouchButton(touchRowOne, "←", 1 << 4);
        addTouchButton(touchRowOne, "↑", 1 << 6);
        addTouchButton(touchRowOne, "↓", 1 << 7);
        addTouchButton(touchRowOne, "→", 1 << 5);
        video.addView(touchRowOne, top(12));
        LinearLayout touchRowTwo = new LinearLayout(this);
        touchRowTwo.setOrientation(LinearLayout.HORIZONTAL);
        addTouchButton(touchRowTwo, "□", 1 << 2);
        addTouchButton(touchRowTwo, "△", 1 << 3);
        addTouchButton(touchRowTwo, "×", 1 << 0);
        addTouchButton(touchRowTwo, "○", 1 << 1);
        video.addView(touchRowTwo, top(6));
        LinearLayout touchRowThree = new LinearLayout(this);
        touchRowThree.setOrientation(LinearLayout.HORIZONTAL);
        addTouchButton(touchRowThree, "L1", 1 << 8);
        addTouchButton(touchRowThree, "OPTIONS", 1 << 12);
        addTouchButton(touchRowThree, "R1", 1 << 9);
        video.addView(touchRowThree, top(6));
        streamSurface.getHolder().addCallback(new SurfaceHolder.Callback() {
            @Override public void surfaceCreated(SurfaceHolder holder) {
                nativeSetSurface(holder.getSurface());
            }
            @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
                nativeSetSurface(holder.getSurface());
            }
            @Override public void surfaceDestroyed(SurfaceHolder holder) {
                nativeReleaseSurface();
            }
        });


        LinearLayout controllerMode = card();
        controllerMode.addView(text("CONTROLLER MODE", 11, 0xFF9DA8C0, true));
        Spinner modePicker = new Spinner(this);
        ArrayAdapter<String> modeAdapter = new ArrayAdapter<>(this,
                android.R.layout.simple_spinner_item,
                new String[]{"One controller", "Two controllers (local co-op)"});
        modeAdapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        modePicker.setAdapter(modeAdapter);
        controllerMode.addView(modePicker, top(8));
        playerTwoAccountInput = new EditText(this);
        playerTwoAccountInput.setSingleLine(true);
        playerTwoAccountInput.setHint("Player 2 PSN Account ID");
        playerTwoAccountInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        playerTwoAccountInput.setTextColor(Color.WHITE);
        playerTwoAccountInput.setHintTextColor(0xFF778099);
        controllerMode.addView(playerTwoAccountInput, top(8));
        Button activatePlayerTwo = button("ADD PLAYER 2 TO PS5");
        activatePlayerTwo.setOnClickListener(v -> {
            String account = playerTwoAccountInput.getText().toString().trim();
            if (account.isEmpty()) {
                Toast.makeText(this, "Enter Player 2's PSN Account ID.", Toast.LENGTH_LONG).show();
                return;
            }
            status.setText("Requesting Player 2 seat…");
            worker.execute(() -> {
                String result = nativeAddLocalPlayer(account);
                runOnUiThread(() -> status.setText(result));
            });
        });
        controllerMode.addView(activatePlayerTwo, top(8));
        modePicker.setOnItemSelectedListener(new android.widget.AdapterView.OnItemSelectedListener() {
            @Override public void onItemSelected(android.widget.AdapterView<?> parent, View view, int position, long id) {
                twoControllerMode = position == 1;
                playerTwoAccountInput.setEnabled(twoControllerMode);
                activatePlayerTwo.setEnabled(twoControllerMode);
                if (!twoControllerMode) {
                    gamepadSeats.clear();
                    gamepadButtons.clear();
                    gamepadAxes.clear();
                    nextGamepadSeat = 0;
                }
            }
            @Override public void onNothingSelected(android.widget.AdapterView<?> parent) {}
        });
        playerTwoAccountInput.setEnabled(false);
        activatePlayerTwo.setEnabled(false);
        controllerMode.addView(text("Two-controller mode requires a second PSN account on the PS5. The second connected gamepad is routed to Player 2.", 12, 0xFF9DA8C0, false), top(8));


        LinearLayout watch = card();
        watch.addView(text("WATCH PARTY  •  PEER-TO-PEER", 11, 0xFF9DA8C0, true));
        watchPartyDetails = text("Share your live PS5 session with another Nyxian Remote device.", 13, Color.WHITE, false);
        watch.addView(watchPartyDetails, top(12));
        Button startWatch = button("START WATCH PARTY");
        startWatch.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeStartWatchParty();
            runOnUiThread(() -> watchPartyDetails.setText(result));
        }));
        watch.addView(startWatch, top(10));
        Button makeInvite = button("CREATE GUEST INVITE");
        makeInvite.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeInviteWatchPartyGuest();
            String invite = nativeWatchPartyText();
            runOnUiThread(() -> watchPartyDetails.setText(result + "\n\n" + invite));
        }));
        watch.addView(makeInvite, top(8));
        Button copyInvite = button("COPY INVITE / CODE");
        copyInvite.setOnClickListener(v -> {
            String invite = nativeWatchPartyText();
            android.content.ClipboardManager clipboard =
                (android.content.ClipboardManager)getSystemService(Context.CLIPBOARD_SERVICE);
            clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Nyxian Watch Party", invite));
            Toast.makeText(this, "Watch Party text copied.", Toast.LENGTH_SHORT).show();
        });
        watch.addView(copyInvite, top(8));
        watchReplyInput = new EditText(this);
        watchReplyInput.setHint("Paste guest reply text here");
        watchReplyInput.setTextColor(Color.WHITE);
        watchReplyInput.setHintTextColor(0xFF778099);
        watchReplyInput.setMinLines(2);
        watchReplyInput.setGravity(Gravity.TOP);
        watch.addView(watchReplyInput, top(10));
        Button acceptReply = button("ACCEPT GUEST REPLY");
        acceptReply.setOnClickListener(v -> {
            String reply = watchReplyInput.getText().toString().trim();
            worker.execute(() -> {
                String result = nativeAcceptWatchPartyReply(reply);
                runOnUiThread(() -> watchPartyDetails.setText(result));
            });
        });
        watch.addView(acceptReply, top(8));
        watchCodeInput = new EditText(this);
        watchCodeInput.setHint("Guest's 4-digit verification code");
        watchCodeInput.setSingleLine(true);
        watchCodeInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        watchCodeInput.setTextColor(Color.WHITE);
        watchCodeInput.setHintTextColor(0xFF778099);
        watch.addView(watchCodeInput, top(8));
        Button verifyGuest = button("VERIFY GUEST");
        verifyGuest.setOnClickListener(v -> {
            String code = watchCodeInput.getText().toString().trim();
            worker.execute(() -> {
                String result = nativeVerifyWatchPartyGuest(code);
                runOnUiThread(() -> watchPartyDetails.setText(result));
            });
        });
        watch.addView(verifyGuest, top(8));
        watchGuestAccountInput = new EditText(this);
        watchGuestAccountInput.setHint("Guest's PSN Account ID (required for PS5 Player 2)");
        watchGuestAccountInput.setSingleLine(true);
        watchGuestAccountInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        watchGuestAccountInput.setTextColor(Color.WHITE);
        watchGuestAccountInput.setHintTextColor(0xFF778099);
        watch.addView(watchGuestAccountInput, top(8));
        Button assignSeat = button("ASSIGN PLAYER 2 SEAT");
        assignSeat.setOnClickListener(v -> {
            String accountId = watchGuestAccountInput.getText().toString().trim();
            worker.execute(() -> {
                String result = nativeGiveWatchPartyGuestSeat(accountId);
                runOnUiThread(() -> watchPartyDetails.setText(result));
            });
        });
        watch.addView(assignSeat, top(8));
        Button stopWatch = button("STOP WATCH PARTY");
        stopWatch.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeStopWatchParty();
            runOnUiThread(() -> watchPartyDetails.setText(result));
        }));
        watch.addView(stopWatch, top(8));


        LinearLayout console = card();
        consoleTitle = text("", 21, Color.WHITE, true);
        consoleDetails = text("", 13, Color.LTGRAY, false);
        console.addView(text("YOUR CONSOLE", 11, 0xFF9DA8C0, true));
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(-1, -2); titleLp.topMargin = dp(15);
        console.addView(consoleTitle, titleLp);
        console.addView(consoleDetails);
        Button scan = button("SEARCH FOR PS5");
        scan.setOnClickListener(v -> discover());
        LinearLayout.LayoutParams btnLp = new LinearLayout.LayoutParams(-1, dp(52)); btnLp.topMargin = dp(18);
        console.addView(scan, btnLp);
        root.addView(console, top(26));

        LinearLayout manual = card();
        manual.addView(text("ADD CONSOLE MANUALLY", 11, 0xFF9DA8C0, true));
        ipInput = new EditText(this); ipInput.setSingleLine(true); ipInput.setHint("PS5 IP address (e.g. 192.168.0.115)");
        ipInput.setTextColor(Color.WHITE); ipInput.setHintTextColor(0xFF778099); ipInput.setText(savedIp);
        manual.addView(ipInput, top(12));
        Button save = button("SAVE CONSOLE");
        save.setOnClickListener(v -> saveConsole(ipInput.getText().toString().trim(), "My PlayStation 5"));
        manual.addView(save, top(10));
        root.addView(manual, top(16));

        LinearLayout psn = card();
        psn.addView(text("PLAYSTATION NETWORK", 11, 0xFF9DA8C0, true));
        Button psnSignIn = button("SIGN IN WITH PSN QR");
        psnSignIn.setOnClickListener(v -> startPsnQrSignIn());
        psn.addView(psnSignIn, top(12));
        pairingPinInput = new EditText(this);
        pairingPinInput.setSingleLine(true);
        pairingPinInput.setHint("8-digit code shown on your PS5");
        pairingPinInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        pairingPinInput.setTextColor(Color.WHITE);
        pairingPinInput.setHintTextColor(0xFF778099);
        psn.addView(pairingPinInput, top(10));
        Button pair = button("PAIR THIS PS5");
        pair.setOnClickListener(v -> pairConsole());
        psn.addView(pair, top(10));
        root.addView(psn, top(16));

        root.addView(video, top(22));
        root.addView(controllerMode, top(16));
        root.addView(watch, top(16));

        LinearLayout features = card();
        features.addView(text("NYXIAN FEATURES", 11, 0xFF9DA8C0, true));
        features.addView(text("•  Native PS5 network discovery\n•  Saved console profiles\n•  Chiaki-ng runtime with OpenSSL, HTTPS and WebSocket providers\n•  Native Chiaki-ng PSN QR sign-in\n•  PSN-authenticated Remote Play and console pairing", 14, Color.WHITE, false), top(12));
        root.addView(features, top(16));

        status = text("Ready to search your network.", 13, 0xFFB7C1D8, false);
        root.addView(status, top(18));
        TextView footer = text("NYXIAN REMOTE  •  ANDROID 1.0", 10, 0xFF65708A, true);
        footer.setGravity(Gravity.CENTER); root.addView(footer, top(28));
        polishTree(root);
        installFloatingChatButton();
    }
    private void installFloatingChatButton() {
        FrameLayout decor = (FrameLayout) getWindow().getDecorView();
        floatingChatButton = button("CHAT");
        floatingChatButton.setTextSize(11);
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(dp(68), dp(52),
                Gravity.BOTTOM | Gravity.END);
        lp.setMargins(0, 0, dp(18), dp(28));
        decor.addView(floatingChatButton, lp);
        floatingChatButton.setOnTouchListener(new View.OnTouchListener() {
            float downX, downY;
            int startLeft, startTop;
            boolean dragged;
            @Override public boolean onTouch(View view, android.view.MotionEvent event) {
                FrameLayout.LayoutParams params = (FrameLayout.LayoutParams) view.getLayoutParams();
                if (event.getAction() == android.view.MotionEvent.ACTION_DOWN) {
                    downX = event.getRawX(); downY = event.getRawY();
                    startLeft = view.getLeft(); startTop = view.getTop();
                    dragged = false; return true;
                }
                if (event.getAction() == android.view.MotionEvent.ACTION_MOVE) {
                    float dx = event.getRawX() - downX, dy = event.getRawY() - downY;
                    if (Math.abs(dx) + Math.abs(dy) > dp(8)) dragged = true;
                    if (dragged) {
                        params.gravity = Gravity.TOP | Gravity.LEFT;
                        params.leftMargin = Math.max(0, Math.min(decor.getWidth() - view.getWidth(), startLeft + (int) dx));
                        params.topMargin = Math.max(0, Math.min(decor.getHeight() - view.getHeight(), startTop + (int) dy));
                        view.setLayoutParams(params);
                    }
                    return true;
                }
                if (event.getAction() == android.view.MotionEvent.ACTION_UP) {
                    if (!dragged) showPsnChat();
                    return true;
                }
                return true;
            }
        });
    }

    private void showPsnChat() {
        LinearLayout panel = column();
        panel.setPadding(dp(12), dp(8), dp(12), dp(4));
        chatPeerInput = new EditText(this);
        chatPeerInput.setSingleLine(true);
        chatPeerInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        chatPeerInput.setHint("Other participant's PSN Account ID");
        chatPeerInput.setTextColor(Color.WHITE);
        chatPeerInput.setHintTextColor(0xFF778099);
        panel.addView(chatPeerInput);
        Button connect = button("CONNECT EXISTING PSN CHAT");
        panel.addView(connect, top(6));
        chatHistory = text("Connect to an existing PSN conversation. Both users must be signed in to PSN.", 13, Color.WHITE, false);
        chatHistory.setMinHeight(dp(120));
        panel.addView(chatHistory, top(8));
        chatMessageInput = new EditText(this);
        chatMessageInput.setHint("Message (up to 512 characters)");
        chatMessageInput.setTextColor(Color.WHITE);
        chatMessageInput.setHintTextColor(0xFF778099);
        panel.addView(chatMessageInput, top(8));
        Button send = button("SEND MESSAGE");
        panel.addView(send, top(8));
        chatDialog = new AlertDialog.Builder(this).setTitle("NYXIAN FLOATING CHAT")
                .setView(panel).setNegativeButton("CLOSE", (d, w) -> {
                    chatDialog = null;
                    chatHandler.removeCallbacks(chatPoll);
                }).create();
        chatDialog.setOnDismissListener(d -> {
            chatDialog = null;
            chatHandler.removeCallbacks(chatPoll);
        });
        connect.setOnClickListener(v -> {
            String peer = chatPeerInput.getText().toString().trim();
            if (peer.isEmpty()) { chatHistory.setText("Enter the other participant's PSN Account ID."); return; }
            chatHistory.setText("Connecting to PSN conversation…");
            worker.execute(() -> {
                String result = nativeFindPsnChat(peer);
                runOnUiThread(() -> {
                    if (chatHistory != null) chatHistory.setText(result);
                    if (result.startsWith("PSN chat connected")) {
                        lastChatLine = "";
                        chatHandler.removeCallbacks(chatPoll);
                        chatHandler.post(chatPoll);
                    }
                });
            });
        });
        send.setOnClickListener(v -> {
            String message = chatMessageInput.getText().toString().trim();
            if (message.isEmpty()) return;
            worker.execute(() -> {
                String result = nativeSendPsnChat(message);
                runOnUiThread(() -> {
                    if (chatHistory != null) chatHistory.setText(result);
                    if (chatMessageInput != null) chatMessageInput.setText("");
                    chatHandler.removeCallbacks(chatPoll);
                    chatHandler.post(chatPoll);
                });
            });
        });
        chatDialog.show();
    }

    private final Runnable chatPoll = new Runnable() {
        @Override public void run() {
            if (chatDialog == null || !chatDialog.isShowing()) return;
            worker.execute(() -> {
                String line = nativeReadPsnChat();
                runOnUiThread(() -> {
                    if (chatDialog == null || !chatDialog.isShowing()) return;
                    if (line != null && !line.isEmpty() && !line.equals(lastChatLine)
                            && !line.startsWith("PSN chat refresh failed")
                            && !line.equals("No messages yet.")) {
                        lastChatLine = line;
                        if (chatHistory != null) chatHistory.setText(line);
                        int lastBreak = line.lastIndexOf('\n');
                        String newest = lastBreak >= 0 ? line.substring(lastBreak + 1) : line;
                        if (!newest.startsWith("You:")) showTemporaryChatBubble(newest);
                    }
                    chatHandler.removeCallbacks(this);
                    chatHandler.postDelayed(this, 2500);
                });
            });
        }
    };

    private void showTemporaryChatBubble(String message) {
        if (floatingChatButton == null) return;
        String shortText = message.length() > 90 ? message.substring(0, 87) + "…" : message;
        floatingChatButton.setText(shortText);
        chatHandler.postDelayed(() -> {
            if (floatingChatButton != null) floatingChatButton.setText("CHAT");
        }, 5000);
    }

    private GradientDrawable rounded(int color, int strokeColor, int radius) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radius));
        drawable.setStroke(dp(1), strokeColor);
        return drawable;
    }
    private void polishTree(ViewGroup group) {
        for (int i = 0; i < group.getChildCount(); i++) {
            View child = group.getChildAt(i);
            if (child instanceof EditText) {
                EditText field = (EditText) child;
                field.setTextColor(Color.WHITE);
                field.setHintTextColor(0xFF8490AA);
                field.setTextSize(15);
                field.setPadding(dp(14), dp(13), dp(14), dp(13));
                field.setBackground(rounded(0xFF111827, 0xFF303B54, 13));
            } else if (child instanceof Spinner) {
                child.setBackground(rounded(0xFF111827, 0xFF303B54, 12));
                child.setPadding(dp(10), dp(4), dp(10), dp(4));
            } else if (child instanceof ViewGroup) {
                polishTree((ViewGroup) child);
            }
        }
    }
    private LinearLayout card() {
        LinearLayout v = column();
        v.setBackground(rounded(CARD, 0xFF303A52, 20));
        v.setElevation(dp(2));
        pad(v, 18);
        return v;
    }
    private Button button(String label) {
        Button b = new Button(this);
        b.setText(label);
        b.setTextColor(Color.WHITE);
        b.setTextSize(13);
        b.setAllCaps(false);
        b.setLetterSpacing(0.025f);
        b.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        b.setMinHeight(dp(50));
        b.setPadding(dp(16), dp(10), dp(16), dp(10));
        b.setBackground(rounded(ACCENT, 0xFF789AFF, 15));
        b.setElevation(dp(1));
        return b;
    }
    private LinearLayout.LayoutParams top(int margin) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, -2); p.topMargin = dp(margin); return p;
    }
    private void refreshConsole() {
        if (savedIp.isEmpty()) { consoleTitle.setText("No console added"); consoleDetails.setText("Search your local network or enter your PS5 address."); }
        else { consoleTitle.setText(savedName); consoleDetails.setText("Saved • " + savedIp); }
    }
    private void discover() {
        status.setText("Searching your local network for PlayStation 5…");
        worker.execute(() -> {
            String result = nativeDiscover();
            runOnUiThread(() -> {
                if (result.startsWith("FOUND\n")) {
                    String ip = field(result, "IP"), name = field(result, "NAME");
                    saveConsole(ip, name.isEmpty() ? "PlayStation 5" : name);
                    status.setText("Found " + savedName + " at " + savedIp);
                } else status.setText(result.equals("NO_CONSOLE_FOUND")
                        ? "No PS5 found. Check that your phone and console are on the same Wi-Fi network."
                        : "Discovery error: " + result);
            });
        });
    }
    private void startRemotePlay() {
        if (streamSurface == null || !streamSurface.getHolder().getSurface().isValid()) {
            status.setText("Video surface is not ready. Try again in a moment."); return;
        }
        status.setText("Starting PS5 Remote Play…");
        Surface surface = streamSurface.getHolder().getSurface();
        int selectedQuality = qualityPicker == null ? 0 : qualityPicker.getSelectedItemPosition();
        int height = selectedQuality == 1 ? 1080 : selectedQuality == 2 ? 540 : 720;
        int fps = selectedQuality == 2 ? 30 : 60;
        int bitrateKbps = selectedQuality == 1 ? 20000 : selectedQuality == 2 ? 5000 : 10000;
        worker.execute(() -> {
            String result = nativeStartRemotePlay(surface, height, fps, bitrateKbps);
            runOnUiThread(() -> {
                status.setText(result);
                sessionHandler.removeCallbacks(sessionStatusPoll);
                sessionHandler.post(sessionStatusPoll);
            });
        });
    }
    private void stopRemotePlay() {
        status.setText("Disconnecting…");
        worker.execute(() -> {
            String result = nativeStopRemotePlay();
            runOnUiThread(() -> {
                status.setText(result);
                sessionHandler.removeCallbacks(sessionStatusPoll);
            });
        });
    }

    private final Runnable sessionStatusPoll = new Runnable() {
        @Override public void run() {
            if (isFinishing() || isDestroyed()) return;
            worker.execute(() -> {
                String current = nativeSessionStatus();
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed()) return;
                    if (current != null && !current.isEmpty()) status.setText(current);
                    if (!current.contains("disconnected") && !current.contains("ended"))
                        sessionHandler.postDelayed(this, 1000);
                });
            });
        }
    };

    private void pairConsole() {
        String host = ipInput.getText().toString().trim();
        String pin = pairingPinInput.getText().toString().trim();
        if (host.isEmpty()) { Toast.makeText(this, "Enter or discover your PS5 IP first.", Toast.LENGTH_LONG).show(); return; }
        if (!pin.matches("[0-9]{8}")) { Toast.makeText(this, "Enter the 8-digit PS5 pairing code.", Toast.LENGTH_LONG).show(); return; }
        status.setText("Registering this device with your PS5…");
        worker.execute(() -> {
            String result = nativePairAtHome(host, pin);
            runOnUiThread(() -> status.setText(result));
        });
    }

    private void startPsnQrSignIn() {
        qrImage = new ImageView(this);
        qrImage.setAdjustViewBounds(true);
        qrImage.setScaleType(ImageView.ScaleType.FIT_CENTER);
        qrDetails = text("Requesting a sign-in code from PlayStation Network…", 14, Color.WHITE, false);
        LinearLayout content = column();
        content.setPadding(dp(18), dp(8), dp(18), dp(8));
        content.addView(qrImage, new LinearLayout.LayoutParams(-1, dp(230)));
        content.addView(qrDetails, top(10));
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("Sign in to PlayStation")
                .setView(content).setNegativeButton("Cancel", (d, w) -> d.dismiss()).create();
        dialog.show();
        status.setText("Waiting for PlayStation Network sign-in code…");
        worker.execute(() -> {
            String result = nativeSignInWithQr(UUID.randomUUID().toString());
            runOnUiThread(() -> {
                status.setText(result);
                if (qrDetails != null && !isFinishing()) {
                    qrDetails.setText(qrDetails.getText() + "\n\n" + result);
                }
            });
        });
    }

    public void onQrState(int step, String approvalUrl, String userCode) {
        runOnUiThread(() -> {
            if (isFinishing() || qrDetails == null) return;
            if (step == 0) {
                qrDetails.setText("Preparing secure PlayStation sign-in…");
            } else if (step == 1) {
                try {
                    int size = dp(220);
                    var matrix = new QRCodeWriter().encode(approvalUrl, BarcodeFormat.QR_CODE, size, size);
                    Bitmap bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
                    for (int y = 0; y < size; y++) {
                        for (int x = 0; x < size; x++) {
                            bitmap.setPixel(x, y, matrix.get(x, y) ? Color.BLACK : Color.WHITE);
                        }
                    }
                    qrImage.setImageBitmap(bitmap);
                    qrDetails.setText("Scan the QR code with your phone camera.\n\nApproval code: "
                            + userCode + "\n\nWaiting for approval…");
                    status.setText("Waiting for PSN approval.");
                } catch (WriterException error) {
                    qrDetails.setText("Open this approval address:\n" + approvalUrl
                            + "\n\nCode: " + userCode);
                }
            } else if (step == 2) {
                qrDetails.setText("Approved. Completing PlayStation sign-in…");
                status.setText("PSN approved. Signing in…");
            } else if (step == 3) {
                qrDetails.setText("PlayStation account signed in.");
                status.setText("PlayStation account signed in.");
            } else if (step == 4) {
                qrDetails.setText("PlayStation sign-in failed. Please try again.");
            }
        });
    }

    private String field(String data, String key) {
        for (String line : data.split("\n")) if (line.startsWith(key + "=")) return line.substring(key.length() + 1);
        return "";
    }
    private void saveConsole(String ip, String name) {
        if (!ip.matches("(?i)^(?:[0-9]{1,3}\\.){3}[0-9]{1,3}$")) {
            Toast.makeText(this, "Enter a valid IPv4 address.", Toast.LENGTH_SHORT).show(); return;
        }
        savedIp = ip; savedName = name;
        getSharedPreferences("nyxian", MODE_PRIVATE).edit().putString("ip", ip).putString("name", name).apply();
        ((InputMethodManager)getSystemService(Context.INPUT_METHOD_SERVICE)).hideSoftInputFromWindow(ipInput.getWindowToken(), 0);
        refreshConsole(); status.setText("Console saved. Sign in to PSN, pair this PS5, then start Remote Play.");
    }


    private void addTouchButton(LinearLayout row, String label, int bit) {
        Button b = button(label);
        b.setTextSize(11);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, dp(44), 1f);
        p.setMargins(dp(3), 0, dp(3), 0);
        b.setOnTouchListener((view, event) -> {
            if (event.getAction() == android.view.MotionEvent.ACTION_DOWN) {
                controllerButtons |= bit;
                sendTouchControllerState();
                return true;
            }
            if (event.getAction() == android.view.MotionEvent.ACTION_UP
                    || event.getAction() == android.view.MotionEvent.ACTION_CANCEL) {
                controllerButtons &= ~bit;
                sendTouchControllerState();
                return true;
            }
            return true;
        });
        row.addView(b, p);
    }

    private int gamepadButton(int keyCode) {
        switch (keyCode) {
            case android.view.KeyEvent.KEYCODE_BUTTON_A: return 1 << 0;
            case android.view.KeyEvent.KEYCODE_BUTTON_B: return 1 << 1;
            case android.view.KeyEvent.KEYCODE_BUTTON_X: return 1 << 2;
            case android.view.KeyEvent.KEYCODE_BUTTON_Y: return 1 << 3;
            case android.view.KeyEvent.KEYCODE_DPAD_LEFT: return 1 << 4;
            case android.view.KeyEvent.KEYCODE_DPAD_RIGHT: return 1 << 5;
            case android.view.KeyEvent.KEYCODE_DPAD_UP: return 1 << 6;
            case android.view.KeyEvent.KEYCODE_DPAD_DOWN: return 1 << 7;
            case android.view.KeyEvent.KEYCODE_BUTTON_L1: return 1 << 8;
            case android.view.KeyEvent.KEYCODE_BUTTON_R1: return 1 << 9;
            case android.view.KeyEvent.KEYCODE_BUTTON_THUMBL: return 1 << 10;
            case android.view.KeyEvent.KEYCODE_BUTTON_THUMBR: return 1 << 11;
            case android.view.KeyEvent.KEYCODE_BUTTON_START: return 1 << 12;
            case android.view.KeyEvent.KEYCODE_BUTTON_SELECT: return 1 << 13;
            case android.view.KeyEvent.KEYCODE_BUTTON_MODE: return 1 << 15;
            default: return 0;
        }
    }

    private int seatForDevice(int deviceId) {
        Integer existing = gamepadSeats.get(deviceId);
        if (existing != null) return existing;
        int seat = (!twoControllerMode || nextGamepadSeat == 0) ? 0 : 1;
        if (twoControllerMode && nextGamepadSeat < 2) nextGamepadSeat++;
        gamepadSeats.put(deviceId, seat);
        return seat;
    }

    private void sendGamepadState(int deviceId) {
        int seat = seatForDevice(deviceId);
        int buttons = gamepadButtons.getOrDefault(deviceId, 0);
        int[] axes = gamepadAxes.getOrDefault(deviceId, new int[4]);
        nativeSendControllerState(seat, buttons, axes[0], axes[1], axes[2], axes[3], 0, 0);
    }

    private void sendTouchControllerState() {
        nativeSendControllerState(0, controllerButtons, leftX, leftY, rightX, rightY, 0, 0);
    }

    @Override public boolean onKeyDown(int keyCode, android.view.KeyEvent event) {
        int bit = gamepadButton(keyCode);
        if (bit != 0 && event.getRepeatCount() == 0) {
            int id = event.getDeviceId();
            gamepadButtons.put(id, gamepadButtons.getOrDefault(id, 0) | bit);
            sendGamepadState(id);
            return true;
        }
        return super.onKeyDown(keyCode, event);
    }

    @Override public boolean onKeyUp(int keyCode, android.view.KeyEvent event) {
        int bit = gamepadButton(keyCode);
        if (bit != 0) {
            int id = event.getDeviceId();
            gamepadButtons.put(id, gamepadButtons.getOrDefault(id, 0) & ~bit);
            sendGamepadState(id);
            return true;
        }
        return super.onKeyUp(keyCode, event);
    }

    @Override public boolean onGenericMotionEvent(android.view.MotionEvent event) {
        if ((event.getSource() & android.view.InputDevice.SOURCE_JOYSTICK)
                == android.view.InputDevice.SOURCE_JOYSTICK
                && event.getAction() == android.view.MotionEvent.ACTION_MOVE) {
            int id = event.getDeviceId();
            int[] axes = gamepadAxes.computeIfAbsent(id, ignored -> new int[4]);
            axes[0] = (int)(Math.max(-1f, Math.min(1f, event.getAxisValue(android.view.MotionEvent.AXIS_X))) * 32767);
            axes[1] = (int)(Math.max(-1f, Math.min(1f, event.getAxisValue(android.view.MotionEvent.AXIS_Y))) * 32767);
            axes[2] = (int)(Math.max(-1f, Math.min(1f, event.getAxisValue(android.view.MotionEvent.AXIS_Z))) * 32767);
            axes[3] = (int)(Math.max(-1f, Math.min(1f, event.getAxisValue(android.view.MotionEvent.AXIS_RZ))) * 32767);
            sendGamepadState(id);
            return true;
        }
        return super.onGenericMotionEvent(event);
    }

    @Override protected void onDestroy() { chatHandler.removeCallbacks(chatPoll); nativeStopRemotePlay(); nativeStopDecoder(); nativeReleaseSurface(); super.onDestroy(); worker.shutdownNow(); }
}
