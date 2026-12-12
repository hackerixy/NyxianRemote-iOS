package com.hackerixy.nyxianremote;

import android.app.Activity;
import android.app.Dialog;
import android.app.AlertDialog;
import android.graphics.Color;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.ColorMatrix;
import android.graphics.ColorMatrixColorFilter;
import android.graphics.RenderEffect;
import android.os.Build;
import android.graphics.Bitmap;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.ViewGroup;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.TextureView;
import android.graphics.SurfaceTexture;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.content.pm.ActivityInfo;
import android.view.inputmethod.InputMethodManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ImageView;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebResourceRequest;
import android.webkit.CookieManager;
import android.widget.Spinner;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.ArrayAdapter;
import android.widget.FrameLayout;
import android.os.Handler;
import android.os.Looper;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.UUID;
import com.google.zxing.BarcodeFormat;
import com.google.zxing.WriterException;
import com.google.zxing.qrcode.QRCodeWriter;

public final class MainActivity extends Activity {
    private native boolean nativeHasPairedConsole();
    // Load native libraries after the first UI frame. A linker/ABI failure
    // must be reported on-screen instead of aborting Activity class loading.
    private volatile boolean nativeReady = false;
    private volatile String nativeStartupError = "Native runtime is still initializing.";
    private final AtomicBoolean nativeInitializationInProgress = new AtomicBoolean(false);
    private static native String nativeDiscover();
    private native String nativeFindMyPs5();
    private native boolean nativeSelectPsnConsole(String deviceUid);
    private native void nativeCancelSignInQr();
    private static native String nativeInitialize(Context context);
    private native String nativeSignInWithQr(String correlationId);
    private native String nativePairAtHome(String host, String pin);
    private native void nativeSetSurface(Surface surface);
    private native int nativeConfigureDecoder(String mime, int width, int height);
    private native int nativeQueueVideoFrame(byte[] frame, boolean render);
    private native void nativeStopDecoder();
    private native void nativeReleaseSurface();
    private native String nativeStartRemotePlay(Surface surface, int height, int fps, int bitrateKbps, boolean overInternet, boolean audioEnabled, boolean reconnectAfterDrop, int audioBufferMs);
    private native String nativeStopRemotePlay();
    private native String nativeSessionStatus();
    private native boolean nativeSendControllerState(int seat, int buttons, int leftX, int leftY, int rightX, int rightY, int l2, int r2);
    private native String nativeAddLocalPlayer(String accountId);
    private native String nativeEnterSeatPasscode(int seat, String passcode);
    private native boolean nativeIsPlayerSeatReady(int seat);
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
    private boolean player2SeatReady = false;
    private boolean player2Prompted = false;
    private final Map<Integer, Integer> gamepadSeats = new HashMap<>();
    private final Map<Integer, Integer> gamepadButtons = new HashMap<>();
    private final Map<Integer, int[]> gamepadAxes = new HashMap<>();
    private EditText playerTwoAccountInput;
    private Spinner qualityPicker;
    private int nextGamepadSeat = 0;
    private final Handler chatHandler = new Handler(Looper.getMainLooper());
    private final Handler sessionHandler = new Handler(Looper.getMainLooper());
    private Button floatingChatButton;
    private Button cloudOverlayButton;
    private TextView cloudOverlayToast;
    private String lastCloudOverlayMessageId = "";
    private String cloudOverlayRoomId = "";
    private volatile boolean cloudOverlayPrimed = false;
    private final Handler cloudOverlayHandler = new Handler(Looper.getMainLooper());
    private final Handler cloudBroadcastHandler = new Handler(Looper.getMainLooper());
    private int cloudBroadcastSequence = 0;
    private int cloudRtcFrameCounter = 0;
    private volatile boolean cloudBroadcastEnabled = false;
    private final Runnable cloudOverlayPoll = new Runnable() {
        @Override public void run() {
            if (!playerMode || WatchPartyCloudService.roomId(MainActivity.this).isEmpty()) return;
            if (!cloudOverlayPollBusy.compareAndSet(false, true)) {
                cloudOverlayHandler.postDelayed(this, 500);
                return;
            }
            cloudApiWorker.execute(() -> {
                try {
                    String pollingRoomId = WatchPartyCloudService.roomId(MainActivity.this);
                    org.json.JSONArray messages = WatchPartyCloudService.fetchChat(MainActivity.this);
                    if (!pollingRoomId.equals(WatchPartyCloudService.roomId(MainActivity.this))) return;
                    if (!cloudOverlayPrimed) {
                        // Establish a baseline on entry so old room history is not
                        // replayed as a fresh in-game notification.
                        if (messages.length() > 0) {
                            org.json.JSONObject latest = messages.optJSONObject(messages.length() - 1);
                            if (latest != null) lastCloudOverlayMessageId = latest.optString("id", "");
                        }
                        cloudOverlayPrimed = true;
                    } else if (messages.length() > 0) {
                        int previousIndex = -1;
                        for (int i = messages.length() - 1; i >= 0; i--) {
                            org.json.JSONObject item = messages.optJSONObject(i);
                            if (item != null && !lastCloudOverlayMessageId.isEmpty()
                                    && lastCloudOverlayMessageId.equals(item.optString("id", ""))) {
                                previousIndex = i;
                                break;
                            }
                        }
                        org.json.JSONObject newestIncoming = null;
                        int firstNewIndex = previousIndex >= 0 ? previousIndex + 1 : messages.length() - 1;
                        for (int i = firstNewIndex; i < messages.length(); i++) {
                            org.json.JSONObject item = messages.optJSONObject(i);
                            if (item == null) continue;
                            String username = item.optString("username", "Guest");
                            String localUsername = getSharedPreferences(
                                    "nyxian_watch_party", MODE_PRIVATE)
                                    .getString("watchparty_guest_username", "");
                            if (!username.equals(localUsername)) newestIncoming = item;
                        }
                        org.json.JSONObject latest = messages.optJSONObject(messages.length() - 1);
                        if (latest != null) lastCloudOverlayMessageId = latest.optString("id", "");
                        if (newestIncoming != null) {
                            String username = newestIncoming.optString("username", "Guest");
                            String message = newestIncoming.optString("message", "");
                            runOnUiThread(() -> showCloudOverlayToast(username + ": " + message));
                        }
                    }
                } catch (Exception ignored) {
                    // A temporary chat outage must not interrupt Remote Play.
                } finally {
                    cloudOverlayPollBusy.set(false);
                    if (playerMode && !WatchPartyCloudService.roomId(MainActivity.this).isEmpty())
                        cloudOverlayHandler.postDelayed(this, 1800);
                }
            });
        }
    };
    private final Runnable cloudBroadcastTick = new Runnable() {
        @Override public void run() {
            if (!playerMode || streamSurface == null || !streamSurface.isAvailable()
                    || !WatchPartyCloudService.isHost(MainActivity.this)
                    || WatchPartyCloudService.roomId(MainActivity.this).isEmpty()) return;
            Bitmap frame = streamSurface.getBitmap(960, 540);
            if (frame == null) {
                cloudBroadcastHandler.postDelayed(this, 300);
                return;
            }
            cloudFrameWorker.execute(() -> {
                try {
                    WatchPartyRtcService rtc = watchPartyRtc;
                    if (rtc != null) rtc.pushFrame(frame);
                    if (++cloudRtcFrameCounter % 3 == 0
                            && cloudRelayBusy.compareAndSet(false, true)) {
                        Bitmap relayFrame = frame.copy(Bitmap.Config.ARGB_8888, false);
                        if (relayFrame != null) {
                            cloudRelayWorker.execute(() -> {
                                try {
                                    WatchPartyCloudService.publishFrame(MainActivity.this,
                                            relayFrame, ++cloudBroadcastSequence);
                                } catch (Exception ignored) {
                                    // The WebRTC video path remains independent of the JPEG fallback.
                                } finally {
                                    relayFrame.recycle();
                                    cloudRelayBusy.set(false);
                                }
                            });
                        } else cloudRelayBusy.set(false);
                    }
                } catch (Exception ignored) {
                    // Keep the Remote Play session alive if cloud sharing is offline.
                } finally {
                    frame.recycle();
                    if (playerMode && WatchPartyCloudService.isHost(MainActivity.this)
                            && !WatchPartyCloudService.roomId(MainActivity.this).isEmpty())
                        cloudBroadcastHandler.postDelayed(this, 83);
                }
            });
        }
    };
    private EditText chatPeerInput;
    private EditText chatMessageInput;
    private TextView chatHistory;
    private AlertDialog chatDialog;
    private String lastChatLine = "";

    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final ExecutorService psnWorker = Executors.newSingleThreadExecutor();
    private final ExecutorService cloudApiWorker = Executors.newFixedThreadPool(3);
    private final ExecutorService cloudFrameWorker = Executors.newSingleThreadExecutor();
    private final ExecutorService cloudRelayWorker = Executors.newSingleThreadExecutor();
    private final AtomicBoolean cloudRelayBusy = new AtomicBoolean(false);
    private final AtomicBoolean cloudOverlayPollBusy = new AtomicBoolean(false);
    private final AtomicBoolean cloudVideoPollBusy = new AtomicBoolean(false);
    private final AtomicBoolean cloudChatPollBusy = new AtomicBoolean(false);
    private LinearLayout root, videoContainer;
    private View homeView;
    private FrameLayout playerStage;
    private TextView playerStatus;
    private LinearLayout playerTopBar;
    private View playerControls;
    private LinearLayout playerStats;
    private boolean playerStatsVisible = true;
    private String playerDisplayMode = "Native Aspect";
    private boolean playerMode = false;
    private boolean playerHudVisible = true;
    private int touchL2, touchR2;
    private float playerZoom = 1f;
    private float playerBaseScaleX = 1f, playerBaseScaleY = 1f;
    private float playerPanX = 0f, playerPanY = 0f, lastPanX = 0f, lastPanY = 0f;
    private boolean playerPanning = false;
    private final Handler hudHandler = new Handler(Looper.getMainLooper());
    private final Runnable hidePlayerHud = () -> { if (playerMode) setPlayerHudVisible(false); };
    private ScaleGestureDetector playerScaleDetector;
    private TextView status, consoleTitle, consoleDetails, consoleBadge, qrDetails, watchPartyDetails;
    private Button initializeRuntimeButton;
    private WatchPartyRtcService watchPartyRtc;
    private boolean watchPartyRtcHost = false;
    private boolean watchPartyGuestControlGranted = false;
    private boolean watchPartyGuestControlRequested = false;
    private int watchPartyControlSeat = 0;
    private int watchPartyGuestButtons = 0;
    private LinearLayout watchPartyControlPanel;
    private Button watchPartyRequestButton;
    private TextView watchPartyControlStatus;
    private Button watchPartyRevokeButton;
    private Spinner watchPartyControllerModeSpinner;
    private TextView watchPartyPlayer2Status;
    private EditText watchPartyPlayer2AccountInput, watchPartyPlayer2PinInput;
    private final Handler seatReadyHandler = new Handler(Looper.getMainLooper());
    private Runnable seatReadyPoll;
    private int seatReadyPollGeneration = 0;
    private LinearLayout watchPartyGuestPadPanel;
    private TextureView streamSurface;
    private Surface activeStreamSurface;
    private String playerVisualFilter = "Original";
    private ImageView qrImage;
    private Button qrOpenButton;
    private Dialog qrDialog;
    private Dialog approvalBrowserDialog;
    private WebView approvalWebView;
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
        connectionMode = prefs.getString("connection_mode", "local");
        buildUI();
        refreshConsole();
        // Keep the Java home screen independent from native engine startup.
        // Chiaki/native initialization is opt-in because a native crash cannot
        // be recovered by Java and must not take down the launch UI.
        setInteractiveEnabled(root, true);
        status.setText("Home screen ready. Remote Play engine has not been started.");
        if (initializeRuntimeButton != null) {
            initializeRuntimeButton.setVisibility(View.VISIBLE);
            initializeRuntimeButton.setEnabled(true);
        }
    }

    @Override public void onConfigurationChanged(android.content.res.Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        if (playerMode && playerStage != null) {
            playerStage.post(this::applyPlayerDisplayMode);
        }
    }

    @Override protected void onResume() {
        super.onResume();
    }

    @Override protected void onDestroy() {
        if (approvalBrowserDialog != null && approvalBrowserDialog.isShowing())
            approvalBrowserDialog.dismiss();
        super.onDestroy();
    }

    private void initializeNativeRuntime() {
        String startupMessage;
        boolean ready = false;
        try {
            // Preserve dependency order, but keep linker failures inside the
            // guarded worker path so they can be shown in the UI.
            System.loadLibrary("nyxian_discovery");
            System.loadLibrary("nyxian_decoder");
            String runtimeMessage = nativeInitialize(getApplicationContext());
            if (runtimeMessage == null || runtimeMessage.trim().isEmpty()) {
                throw new IllegalStateException("Native runtime returned an empty initialization result.");
            }
            if (runtimeMessage.startsWith("Android Keystore bridge initialization failed.")
                    || runtimeMessage.startsWith("Chiaki-ng startup failed:")
                    || runtimeMessage.startsWith("Chiaki-ng native startup exception:")
                    || runtimeMessage.startsWith("Chiaki-ng native startup failed")) {
                throw new IllegalStateException(runtimeMessage);
            }
            boolean restoredPairing = nativeHasPairedConsole();
            android.content.SharedPreferences.Editor pairingPrefs =
                    getSharedPreferences("nyxian", MODE_PRIVATE).edit()
                            .putBoolean("paired", restoredPairing);
            if (restoredPairing && savedIp.isEmpty()) {
                pairingPrefs.putString("connection_mode", "remote");
                connectionMode = "remote";
            }
            pairingPrefs.apply();
            boolean keystoreReady;
            try {
                keystoreReady = SecureStore.selfTest(getApplicationContext());
            } catch (Throwable error) {
                keystoreReady = false;
            }
            startupMessage = runtimeMessage + "\n" + (keystoreReady
                    ? "Keystore encryption test passed; PSN credentials, console pairings and Watch Party device identity use encrypted persistent storage."
                    : "WARNING: Android Keystore secure storage is unavailable.");
            ready = true;
        } catch (Throwable error) {
            String detail = error.getMessage();
            if (detail == null || detail.trim().isEmpty()) detail = error.getClass().getSimpleName();
            startupMessage = "Remote Play runtime could not start.\n" + detail
                    + "\nPlease keep this screen open and share this error if it persists.";
        }
        final boolean initialized = ready;
        final String message = startupMessage;
        nativeReady = initialized;
        nativeStartupError = initialized ? "" : message;
        runOnUiThread(() -> {
            if (isFinishing() || isDestroyed()) return;
            status.setText(message);
            // A failed engine must not disable the whole Java UI; allow retry
            // and keep console editing/settings available.
            setInteractiveEnabled(root, true);
            if (initializeRuntimeButton != null) {
                initializeRuntimeButton.setText(initialized
                        ? "REMOTE PLAY ENGINE READY" : "RETRY REMOTE PLAY ENGINE");
                initializeRuntimeButton.setEnabled(!initialized);
            }
            if (initialized) refreshConsole();
        });
    }

    private void setInteractiveEnabled(View view, boolean enabled) {
        if (view == null) return;
        view.setEnabled(enabled);
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                setInteractiveEnabled(group.getChildAt(i), enabled);
            }
        }
    }

    private void ensureNativeRuntime(Runnable onReady) {
        if (nativeReady) {
            if (onReady != null) onReady.run();
            return;
        }
        if (!nativeInitializationInProgress.compareAndSet(false, true)) {
            Toast.makeText(this, "Remote Play engine is already starting. Please wait.", Toast.LENGTH_SHORT).show();
            return;
        }
        if (initializeRuntimeButton != null) {
            initializeRuntimeButton.setEnabled(false);
            initializeRuntimeButton.setText("STARTING ENGINE…");
        }
        status.setText("Starting the Remote Play engine for this action…");
        worker.execute(() -> {
            initializeNativeRuntime();
            nativeInitializationInProgress.set(false);
            runOnUiThread(() -> {
                if (isFinishing() || isDestroyed()) return;
                if (nativeReady) {
                    if (onReady != null) onReady.run();
                } else {
                    Toast.makeText(this, "Remote Play engine could not start. See the status message for details.", Toast.LENGTH_LONG).show();
                }
            });
        });
    }

    private boolean requireNativeRuntime() {
        if (nativeReady) return true;
        String message = nativeStartupError;
        if (message == null || message.isEmpty())
            message = "Tap START REMOTE PLAY ENGINE on the home screen to enable pairing, discovery and Remote Play.";
        Toast.makeText(this, message, Toast.LENGTH_LONG).show();
        return false;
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
    private String connectionMode = "local";
    private boolean discoveryInProgress = false;
    private volatile boolean qrSignInInProgress = false;

    private void buildUI() {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setClipToPadding(false);
        root = column();
        root.setBackgroundColor(BG);
        root.setPadding(dp(22), dp(22), dp(22), dp(34));
        scroll.addView(root);
        setContentView(scroll);
        homeView = scroll;

        // Header — mirrors the iOS NYXIAN / REMOTE brand row.
        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setOrientation(LinearLayout.HORIZONTAL);
        PlayStationMark logo = new PlayStationMark(this);
        header.addView(logo, new LinearLayout.LayoutParams(dp(38), dp(38)));
        TextView brand = text("NYXIAN", 20, Color.WHITE, true);
        brand.setLetterSpacing(0.10f);
        LinearLayout.LayoutParams brandLp = new LinearLayout.LayoutParams(-2, -2);
        brandLp.leftMargin = dp(9);
        header.addView(brand, brandLp);
        TextView remote = text("REMOTE", 10, ACCENT, true);
        remote.setLetterSpacing(0.10f);
        LinearLayout.LayoutParams remoteLp = new LinearLayout.LayoutParams(-2, -2);
        remoteLp.leftMargin = dp(8);
        header.addView(remote, remoteLp);
        View headerSpacer = new View(this);
        header.addView(headerSpacer, new LinearLayout.LayoutParams(0, 1, 1));
        Button settingsShortcut = button("⚙");
        settingsShortcut.setTextSize(19);
        settingsShortcut.setMinWidth(dp(42));
        settingsShortcut.setMinimumWidth(dp(42));
        settingsShortcut.setWidth(dp(42));
        settingsShortcut.setHeight(dp(42));
        settingsShortcut.setContentDescription("Open Settings");
        settingsShortcut.setBackground(rounded(0x1AFFFFFF, 0x22FFFFFF, 24));
        settingsShortcut.setOnClickListener(v -> showStreamingSettingsDialog());
        header.addView(settingsShortcut);

        Button addConsole = button("+");
        addConsole.setTextSize(20);
        addConsole.setMinWidth(dp(42));
        addConsole.setMinimumWidth(dp(42));
        addConsole.setWidth(dp(42));
        addConsole.setHeight(dp(42));
        addConsole.setBackground(rounded(0x1AFFFFFF, 0x22FFFFFF, 24));
        addConsole.setOnClickListener(v -> showEditConsoleDialog());
        LinearLayout.LayoutParams addConsoleLp = new LinearLayout.LayoutParams(dp(42), dp(42));
        addConsoleLp.leftMargin = dp(8);
        header.addView(addConsole, addConsoleLp);
        root.addView(header);

        // iOS hero.
        LinearLayout hero = column();
        TextView eyebrow = text("REMOTE PLAY", 11, ACCENT, true);
        eyebrow.setLetterSpacing(0.25f);
        hero.addView(eyebrow);
        TextView headline = text("Your games.\nYour screen.", 36, Color.WHITE, true);
        hero.addView(headline, top(8));
        root.addView(hero, top(27));

        // Console card — match the iOS hierarchy: status, large PlayStation mark,
        // console identity, then the two primary actions. Editing and pairing open
        // focused dialogs instead of exposing form fields permanently on the card.
        LinearLayout console = card();
        console.setBackground(gradientCard());
        LinearLayout consoleTop = new LinearLayout(this);
        consoleTop.setGravity(Gravity.CENTER_VERTICAL);
        TextView consoleLabel = text("🎮  CONSOLE", 11, 0xFFB8C5E2, true);
        consoleLabel.setLetterSpacing(0.18f);
        consoleTop.addView(consoleLabel);
        View consoleSpacer = new View(this);
        consoleTop.addView(consoleSpacer, new LinearLayout.LayoutParams(0, 1, 1));
        consoleBadge = text(savedIp.isEmpty() ? "NOT ADDED" : "SAVED", 10,
                savedIp.isEmpty() ? 0xFFFFC46B : 0xFFFFD21F, true);
        consoleTop.addView(consoleBadge);
        console.addView(consoleTop);

        PlayStationMark consoleGlyph = new PlayStationMark(this);
        LinearLayout.LayoutParams markLp = new LinearLayout.LayoutParams(dp(65), dp(65));
        markLp.gravity = Gravity.CENTER_HORIZONTAL;
        markLp.topMargin = dp(12);
        console.addView(consoleGlyph, markLp);
        consoleTitle = text(savedIp.isEmpty() ? "No console added" : savedName, 22, Color.WHITE, true);
        console.addView(consoleTitle, top(17));
        consoleDetails = text(savedIp.isEmpty()
                ? "Find your PS5 or add your console address."
                : "IP address: " + savedIp, 13, 0xFFCAD3E6, false);
        console.addView(consoleDetails, top(17));

        Button editConsole = button(savedIp.isEmpty() ? "＋  Add Manually" : "＋  Edit Console");
        editConsole.setTextSize(15);
        editConsole.setMinHeight(dp(50));
        editConsole.setBackground(rounded(0xFF078CF4, 0xFF078CF4, 15));
        editConsole.setOnClickListener(v -> showEditConsoleDialog());
        console.addView(editConsole, top(20));

        Button pairConsoleButton = button("↗  Pair PlayStation");
        pairConsoleButton.setTextSize(15);
        pairConsoleButton.setMinHeight(dp(50));
        pairConsoleButton.setBackground(rounded(0xFF25A957, 0xFF25A957, 15));
        pairConsoleButton.setOnClickListener(v -> showPairingOptionsDialog());
        console.addView(pairConsoleButton, top(14));
        root.addView(console, top(28));

        // iOS-style connection selector: two large, independently selectable tiles.
        LinearLayout connection = card();
        connection.setBackground(rounded(0x10FFFFFF, 0x18FFFFFF, 18));
        connection.setElevation(0);
        connection.addView(sectionHeading("CONNECTION"));
        LinearLayout modeRow = new LinearLayout(this);
        modeRow.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout localTile = connectionModeTile("⌁", "Local Connection", "Same Wi-Fi network");
        LinearLayout remoteTile = connectionModeTile("◎", "Remote Connection", "Over the internet");
        LinearLayout.LayoutParams modeLp = new LinearLayout.LayoutParams(0, dp(104), 1);
        modeLp.rightMargin = dp(5);
        modeRow.addView(localTile, modeLp);
        LinearLayout.LayoutParams remoteLp2 = new LinearLayout.LayoutParams(0, dp(104), 1);
        remoteLp2.leftMargin = dp(5);
        modeRow.addView(remoteTile, remoteLp2);
        connection.addView(modeRow, top(16));

        TextView modeHint = text("Choose how your phone connects to your paired PS5.", 12, 0xFF9DA8C0, false);
        connection.addView(modeHint, top(12));
        Button connect = button("▶  Connect Locally");
        connect.setTextSize(16);
        connect.setMinHeight(dp(54));
        connect.setOnClickListener(v -> startConnection());
        connection.addView(connect, top(16));
        Runnable updateModeStyle = () -> {
            localTile.setBackground(rounded(connectionMode.equals("local") ? 0x592D78FF : 0x0DFFFFFF,
                    connectionMode.equals("local") ? ACCENT : 0x18FFFFFF, 13));
            remoteTile.setBackground(rounded(connectionMode.equals("remote") ? 0x592D78FF : 0x0DFFFFFF,
                    connectionMode.equals("remote") ? ACCENT : 0x18FFFFFF, 13));
            connect.setText(connectionMode.equals("remote") ? "▶  Connect Remotely" : "▶  Connect Locally");
            modeHint.setText(connectionMode.equals("remote")
                    ? (getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean("paired", false)
                        ? "Connect to your paired PS5 through PlayStation Network from anywhere."
                        : "Sign in with PlayStation Network to pair your PS5 for internet play.")
                    : (getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean("paired", false)
                        ? "PS5 is paired for this app session."
                        : "Pair your PS5 before starting Remote Play."));
        };
        localTile.setOnClickListener(v -> { connectionMode = "local"; getSharedPreferences("nyxian", MODE_PRIVATE).edit().putString("connection_mode", connectionMode).apply(); updateModeStyle.run(); });
        remoteTile.setOnClickListener(v -> { connectionMode = "remote"; getSharedPreferences("nyxian", MODE_PRIVATE).edit().putString("connection_mode", connectionMode).apply(); updateModeStyle.run(); });
        updateModeStyle.run();
        root.addView(connection, top(20));

        // Discovery card.
        LinearLayout discovery = card();
        discovery.setBackground(rounded(0x10FFFFFF, 0x18FFFFFF, 18));
        discovery.setElevation(0);
        discovery.addView(sectionHeading("AUTOMATIC DISCOVERY"));
        discovery.addView(text("Search your Wi-Fi network first, then check consoles linked to your PSN account.", 13, 0xFF9DA8C0, false), top(10));
        Button scan = button("⌁  Find My PS5");
        scan.setOnClickListener(v -> discover());
        discovery.addView(scan, top(14));
        root.addView(discovery, top(16));

        // iOS-parity Watch Party entry: one compact card opens the feature flow.
        LinearLayout watch = card();
        watch.setOrientation(LinearLayout.HORIZONTAL);
        watch.setGravity(Gravity.CENTER_VERTICAL);
        watch.setPadding(dp(16), dp(16), dp(16), dp(16));
        TextView watchIcon = text("◉", 25, Color.WHITE, true);
        watchIcon.setGravity(Gravity.CENTER);
        watchIcon.setBackground(rounded(0xFF2866D9, 0xFF2866D9, 15));
        watchIcon.setWidth(dp(52));
        watchIcon.setHeight(dp(52));
        watch.addView(watchIcon);
        LinearLayout watchTitles = column();
        TextView watchTitle = text("WATCH PARTY", 14, Color.WHITE, true);
        watchTitle.setLetterSpacing(0.08f);
        watchTitles.addView(watchTitle);
        watchTitles.addView(text("Watch gameplay together with live chat", 12, 0xFFB0B9CC, false), top(5));
        LinearLayout.LayoutParams watchTitleLp = new LinearLayout.LayoutParams(0, -2, 1);
        watchTitleLp.leftMargin = dp(13);
        watch.addView(watchTitles, watchTitleLp);
        watch.addView(text("›", 25, 0xFFB0B9CC, false));
        watch.setOnClickListener(v -> showPlayerWatchParty());
        root.addView(watch, top(16));

        // Quick access — same two-card row as iOS.
        LinearLayout quick = column();
        quick.addView(sectionHeading("QUICK ACCESS"));
        LinearLayout quickRow = new LinearLayout(this);
        quickRow.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout controllerQuick = quickAccessTile("🎮", "Controller", "Open player controls");
        LinearLayout settingsQuick = quickAccessTile("⚙", "Settings", "Stream & performance");
        LinearLayout.LayoutParams quickLp = new LinearLayout.LayoutParams(0, dp(112), 1);
        quickLp.rightMargin = dp(6);
        quickRow.addView(controllerQuick, quickLp);
        LinearLayout.LayoutParams quickLp2 = new LinearLayout.LayoutParams(0, dp(112), 1);
        quickLp2.leftMargin = dp(6);
        quickRow.addView(settingsQuick, quickLp2);
        quick.addView(quickRow, top(12));
        controllerQuick.setOnClickListener(v -> { if (!playerMode) startConnection(); });
        settingsQuick.setOnClickListener(v -> showStreamingSettingsDialog());
        root.addView(quick, top(22));

        // Status + engine information follow the same order as iOS.
        LinearLayout network = column();
        network.addView(sectionHeading("NETWORK STATUS"));
        status = text("Ready to search", 14, Color.WHITE, false);
        LinearLayout statusCard = new LinearLayout(this);
        statusCard.setGravity(Gravity.CENTER_VERTICAL);
        statusCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        statusCard.setBackground(rounded(0x1AFFFFFF, 0x18FFFFFF, 14));
        View statusDot = new View(this);
        statusDot.setBackground(rounded(0xFFFFB84D, 0xFFFFB84D, 9));
        statusDot.setLayoutParams(new LinearLayout.LayoutParams(dp(9), dp(9)));
        statusCard.addView(statusDot);
        LinearLayout.LayoutParams statusTextLp = new LinearLayout.LayoutParams(0, -2, 1);
        statusTextLp.leftMargin = dp(12);
        statusCard.addView(status, statusTextLp);
        network.addView(statusCard, top(12));
        initializeRuntimeButton = button("START REMOTE PLAY ENGINE");
        initializeRuntimeButton.setTextSize(13);
        initializeRuntimeButton.setMinHeight(dp(46));
        initializeRuntimeButton.setBackground(rounded(0xFF2866D9, 0xFF2866D9, 13));
        initializeRuntimeButton.setOnClickListener(v -> {
            if (nativeReady || nativeInitializationInProgress.get()) return;
            ensureNativeRuntime(null);
        });
        network.addView(initializeRuntimeButton, top(12));
        root.addView(network, top(22));

        LinearLayout engine = column();
        engine.addView(sectionHeading("REMOTE PLAY ENGINE"));
        TextView engineInfo = text("Local discovery and PSN-based internet pairing are supported. Pair your PS5 with your PlayStation Network account, then start Remote Play in local or internet mode.", 13, 0xFF9DA8C0, false);
        engineInfo.setPadding(dp(16), dp(16), dp(16), dp(16));
        engineInfo.setBackground(rounded(0x1AFFFFFF, 0x18FFFFFF, 14));
        engine.addView(engineInfo, top(10));
        root.addView(engine, top(20));

        // The video surface is created here but only attached in the full-screen
        // player. This mirrors iOS RemotePlayView and avoids an embedded player
        // and duplicate controller row at the bottom of the Android home screen.
        streamSurface = new TextureView(this);
        streamSurface.setOpaque(true);
        // TextureView does not support background drawables. The playerStage
        // FrameLayout supplies the black video backdrop when the surface is attached.
        streamSurface.setSurfaceTextureListener(new TextureView.SurfaceTextureListener() {
            @Override public void onSurfaceTextureAvailable(SurfaceTexture texture, int width, int height) {
                if (activeStreamSurface != null) activeStreamSurface.release();
                activeStreamSurface = new Surface(texture);
                if (nativeReady) nativeSetSurface(activeStreamSurface);
            }
            @Override public void onSurfaceTextureSizeChanged(SurfaceTexture texture, int width, int height) {
                if (nativeReady && activeStreamSurface != null) nativeSetSurface(activeStreamSurface);
            }
            @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture texture) {
                if (nativeReady) nativeReleaseSurface();
                if (activeStreamSurface != null) { activeStreamSurface.release(); activeStreamSurface = null; }
                return true;
            }
            @Override public void onSurfaceTextureUpdated(SurfaceTexture texture) {}
        });

        // Stream and controller configuration are available in Settings, as on iOS.

        TextView footer = text("NYXIAN REMOTE  •  VERSION 1.0", 10, 0xFF65708A, true);
        footer.setLetterSpacing(0.18f);
        footer.setGravity(Gravity.CENTER);
        root.addView(footer, top(28));

        polishTree(root);
        // Keep the home screen clean; chat is opened from its dedicated feature entry.
    }

    private GradientDrawable gradientCard() {
        GradientDrawable drawable = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                new int[]{0xFF203A75, 0xFF172344, 0xFF151B32});
        drawable.setCornerRadius(dp(22));
        drawable.setStroke(dp(1), 0xFF344B7A);
        return drawable;
    }

    private LinearLayout quickAccessTile(String icon, String title, String subtitle) {
        LinearLayout tile = column();
        tile.setPadding(dp(16), dp(15), dp(14), dp(14));
        tile.setGravity(Gravity.CENTER_VERTICAL);
        tile.setBackground(rounded(0x1AFFFFFF, 0x18FFFFFF, 17));
        TextView symbol = text(icon, 22, ACCENT, true);
        tile.addView(symbol);
        TextView name = text(title, 16, Color.WHITE, true);
        tile.addView(name, top(10));
        TextView detail = text(subtitle, 11, 0xFF9DA8C0, false);
        tile.addView(detail, top(4));
        tile.setClickable(true);
        tile.setFocusable(true);
        return tile;
    }

    private LinearLayout connectionModeTile(String icon, String title, String subtitle) {
        LinearLayout tile = column();
        tile.setGravity(Gravity.CENTER_VERTICAL);
        tile.setPadding(dp(12), dp(12), dp(12), dp(12));
        TextView glyph = text(icon, 19, Color.WHITE, true);
        tile.addView(glyph);
        TextView heading = text(title, 14, Color.WHITE, true);
        heading.setMaxLines(2);
        tile.addView(heading, top(10));
        TextView detail = text(subtitle, 10, 0xFFB0B6C4, false);
        tile.addView(detail, top(8));
        tile.setBackground(rounded(0x0DFFFFFF, 0x18FFFFFF, 13));
        tile.setClickable(true);
        tile.setFocusable(true);
        return tile;
    }

    private void showEditConsoleDialog() {
        EditText address = new EditText(this);
        address.setSingleLine(true);
        address.setInputType(android.text.InputType.TYPE_CLASS_TEXT);
        address.setHint("PS5 IP address (e.g. 192.168.0.115)");
        address.setText(savedIp);
        address.setSelectAllOnFocus(true);
        LinearLayout wrap = column();
        wrap.setPadding(dp(20), dp(8), dp(20), 0);
        wrap.addView(address);
        new AlertDialog.Builder(this)
                .setTitle(savedIp.isEmpty() ? "Add PlayStation" : "Edit Console")
                .setView(wrap)
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Save Console", (dialog, which) ->
                        saveConsole(address.getText().toString().trim(),
                                savedName == null || savedName.isEmpty() ? "My PlayStation 5" : savedName))
                .show();
    }

    private void showPairingOptionsDialog() {
        Dialog dialog = new Dialog(this);
        LinearLayout page = column();
        page.setBackgroundColor(BG);

        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(dp(20), dp(16), dp(16), dp(12));
        TextView heading = text("PAIR CONSOLE", 18, Color.WHITE, true);
        heading.setLetterSpacing(0.10f);
        header.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
        Button close = button("Close");
        close.setMinHeight(dp(40));
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close);
        page.addView(header);

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(false);
        LinearLayout content = column();
        content.setPadding(dp(20), dp(8), dp(20), dp(30));
        scroll.addView(content);
        page.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

        TextView title = text("Connect your PlayStation", 27, Color.WHITE, true);
        content.addView(title);
        content.addView(text("Pair through your PlayStation Network account, or register locally with the code shown on your PS5.", 13, 0xFF9DA8C0, false), top(8));

        LinearLayout console = settingsSection(content, "YOUR CONSOLE");
        console.addView(text(savedName == null || savedName.isEmpty() ? "PlayStation 5" : savedName,
                17, Color.WHITE, true), top(10));
        console.addView(text(savedIp.isEmpty() ? "No local IP address saved. PSN pairing can still find a registered console."
                : "IP address: " + savedIp, 12, 0xFF9DA8C0, false), top(6));
        Button editConsole = button(savedIp.isEmpty() ? "Add Console Address" : "Edit Console Address");
        editConsole.setOnClickListener(v -> { dialog.dismiss(); showEditConsoleDialog(); });
        console.addView(editConsole, top(12));

        LinearLayout psn = settingsSection(content, "PAIR WITHOUT A CONSOLE PIN");
        psn.addView(text("Sign in securely with PlayStation's QR approval. Nyxian will list the PS5 consoles registered to your account and attempt internet pairing automatically.", 12, 0xFF9DA8C0, false), top(8));
        Button qr = button("▦  Pair with PlayStation Account");
        qr.setMinHeight(dp(52));
        qr.setOnClickListener(v -> { dialog.dismiss(); startPsnQrSignIn(); });
        psn.addView(qr, top(14));

        LinearLayout local = settingsSection(content, "LOCAL REGISTRATION");
        local.addView(text("Use this when your PS5 is on the same network. First sign in with PSN above, then enter the current 8-digit registration code displayed on the console.", 12, 0xFF9DA8C0, false), top(8));
        EditText pin = new EditText(this);
        pin.setSingleLine(true);
        pin.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        pin.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(8)});
        pin.setHint("8-digit PS5 registration code");
        pin.setTextColor(Color.WHITE);
        pin.setHintTextColor(0xFF8490AA);
        pin.setTextSize(17);
        pin.setLetterSpacing(0.12f);
        pin.setPadding(dp(14), dp(14), dp(14), dp(14));
        pin.setBackground(rounded(0xFF111827, 0xFF303B54, 13));
        local.addView(pin, top(12));
        Button localPair = button("Pair Locally");
        localPair.setMinHeight(dp(52));
        localPair.setOnClickListener(v -> {
            String code = pin.getText().toString().trim();
            if (savedIp.isEmpty()) {
                Toast.makeText(this, "Add or discover your PS5 address first.", Toast.LENGTH_LONG).show();
                dialog.dismiss();
                showEditConsoleDialog();
                return;
            }
            if (!code.matches("[0-9]{8}")) {
                Toast.makeText(this, "Enter the current 8-digit code shown on your PS5.", Toast.LENGTH_LONG).show();
                return;
            }
            if (pairingPinInput == null) pairingPinInput = new EditText(this);
            pairingPinInput.setText(code);
            dialog.dismiss();
            pairConsole();
        });
        local.addView(localPair, top(12));

        TextView note = text("QR pairing requires the PS5 to be registered to the same PSN account with Remote Play enabled. Local registration requires the PS5 to be awake and showing its current code.", 11, 0xFF75819A, false);
        content.addView(note, top(18));

        dialog.setContentView(page);
        dialog.show();
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);
            dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
        }
    }

    private void showPairingPinDialog() {
        EditText pin = new EditText(this);
        pin.setSingleLine(true);
        pin.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        pin.setHint("8-digit code shown on your PS5");
        LinearLayout wrap = column();
        wrap.setPadding(dp(20), dp(8), dp(20), 0);
        wrap.addView(pin);
        new AlertDialog.Builder(this)
                .setTitle("Pair with PS5")
                .setView(wrap)
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Pair", (dialog, which) -> {
                    String value = pin.getText().toString().trim();
                    if (value.length() != 8) {
                        Toast.makeText(this, "Enter the 8-digit code shown on your PS5.", Toast.LENGTH_LONG).show();
                        return;
                    }
                    if (pairingPinInput == null) {
                        pairingPinInput = new EditText(this);
                    }
                    pairingPinInput.setText(value);
                    pairConsole();
                })
                .show();
    }

    private TextView sectionHeading(String title) {
        TextView heading = text(title, 12, 0xFF9DA8C0, true);
        heading.setLetterSpacing(0.16f);
        return heading;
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

    private final class PlayStationMark extends View {
        private final Paint markPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path markPath = new Path();
        PlayStationMark(Context context) { super(context); markPaint.setColor(Color.WHITE); markPaint.setStyle(Paint.Style.FILL); }
        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            canvas.save();
            canvas.scale(w / 100f, h / 100f);
            // Compact custom PlayStation-inspired monogram: upright P and sweeping base.
            markPath.reset();
            markPath.moveTo(39, 7); markPath.cubicTo(39, 4, 42, 5, 46, 6);
            markPath.cubicTo(65, 11, 76, 18, 76, 34);
            markPath.cubicTo(76, 49, 64, 51, 51, 47);
            markPath.lineTo(51, 42); markPath.cubicTo(61, 45, 66, 43, 66, 34);
            markPath.cubicTo(66, 25, 59, 20, 48, 17);
            markPath.lineTo(48, 83); markPath.lineTo(39, 88); markPath.close();
            canvas.drawPath(markPath, markPaint);
            markPath.reset();
            markPath.moveTo(35, 60); markPath.lineTo(12, 70);
            markPath.cubicTo(4, 74, 7, 79, 17, 80);
            markPath.cubicTo(30, 82, 44, 77, 58, 71);
            markPath.lineTo(80, 62); markPath.cubicTo(87, 60, 94, 62, 96, 66);
            markPath.cubicTo(98, 71, 91, 75, 83, 78);
            markPath.lineTo(52, 91); markPath.lineTo(52, 84);
            markPath.lineTo(79, 73); markPath.cubicTo(84, 71, 85, 69, 81, 69);
            markPath.cubicTo(78, 69, 73, 71, 67, 73);
            markPath.cubicTo(47, 81, 28, 89, 12, 85);
            markPath.cubicTo(-2, 82, 0, 73, 12, 68);
            markPath.lineTo(35, 58); markPath.close();
            canvas.drawPath(markPath, markPaint);
            canvas.restore();
        }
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
        v.setBackground(rounded(0x10FFFFFF, 0x18FFFFFF, 18));
        v.setElevation(0);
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
        boolean paired = getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean("paired", false);
        if (savedIp.isEmpty() && paired) {
            consoleTitle.setText(savedName == null || savedName.isEmpty() ? "PlayStation 5" : savedName);
            consoleDetails.setText("Paired through PlayStation Network");
            if (consoleBadge != null) {
                consoleBadge.setText("PAIRED");
                consoleBadge.setTextColor(0xFF5BE28B);
            }
        } else if (savedIp.isEmpty()) {
            consoleTitle.setText("No console added");
            consoleDetails.setText("Find your PS5 or add your console address.");
            if (consoleBadge != null) { consoleBadge.setText("NOT ADDED"); consoleBadge.setTextColor(0xFFFFC46B); }
        } else {
            consoleTitle.setText(savedName);
            consoleDetails.setText("IP address: " + savedIp);
            if (consoleBadge != null) {
                consoleBadge.setText(paired ? "PAIRED" : "SAVED");
                consoleBadge.setTextColor(paired ? 0xFF5BE28B : 0xFFFFD21F);
            }
        }
    }

    private void startConnection() {
        if (!requireNativeRuntime()) return;
        // Match the iOS launch flow: pairing is checked first, then local-network
        // console availability. Once valid, Start opens the immersive player.
        boolean paired = getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean("paired", false);
        if (!paired) {
            new AlertDialog.Builder(this).setTitle("Pair PlayStation first")
                    .setMessage("Pair this Android device with your PS5 before starting Remote Play.")
                    .setNegativeButton("Cancel", null)
                    .setPositiveButton("Pair PlayStation", (d, w) -> showPairingOptionsDialog()).show();
            return;
        }
        if (savedIp.isEmpty() && "local".equals(connectionMode)) {
            new AlertDialog.Builder(this).setTitle("Add your PS5")
                    .setMessage("Add or discover your PS5 on the same Wi-Fi network first.")
                    .setNegativeButton("Cancel", null)
                    .setPositiveButton("Add Console", (d, w) -> showEditConsoleDialog()).show();
            return;
        }
        startRemotePlay();
    }
    private void discover() {
        if (discoveryInProgress) return;
        if (!nativeReady) {
            ensureNativeRuntime(this::discover);
            return;
        }
        discoveryInProgress = true;
        // Never carry a stale PSN console Device UID into a fresh account lookup.
        nativeSelectPsnConsole("");
        getSharedPreferences("nyxian", MODE_PRIVATE).edit().remove("psn_console_id").apply();
        status.setText("Searching your Wi-Fi network for PlayStation 5…");
        psnWorker.execute(() -> {
            String result;
            android.net.wifi.WifiManager.MulticastLock multicastLock = null;
            try {
                android.net.wifi.WifiManager wifi = (android.net.wifi.WifiManager)
                        getApplicationContext().getSystemService(Context.WIFI_SERVICE);
                if (wifi != null) {
                    multicastLock = wifi.createMulticastLock("NyxianPS5Discovery");
                    multicastLock.setReferenceCounted(false);
                    multicastLock.acquire();
                }
                result = nativeDiscover();
                if (result == null) result = "ERROR_EMPTY_RESULT";
            } catch (Throwable error) {
                result = "ERROR_DISCOVERY: " + error.getClass().getSimpleName()
                        + (error.getMessage() == null ? "" : " — " + error.getMessage());
            } finally {
                if (multicastLock != null && multicastLock.isHeld()) multicastLock.release();
            }
            runOnUiThread(() -> {
                if (!isFinishing() && !isDestroyed())
                    status.setText("Local search complete. Checking your PlayStation Network account and console ID…");
            });
            String accountResult;
            try { accountResult = nativeFindMyPs5(); }
            catch (Throwable error) {
                accountResult = "PSN_LOOKUP_FAILED: " + error.getClass().getSimpleName();
            }
            final String localResult = result;
            final String psnResult = accountResult;
            runOnUiThread(() -> {
                discoveryInProgress = false;
                if (isFinishing() || isDestroyed()) return;
                if (localResult.startsWith("FOUND\n")) {
                    String ip = field(localResult, "IP");
                    String name = field(localResult, "NAME");
                    if (isValidIpv4(ip)) {
                        saveConsole(ip, name.isEmpty() ? "PlayStation 5" : name);
                        String consoleId = psnResult != null && psnResult.startsWith("FOUND_PSN\n")
                                ? field(psnResult, "ID") : "";
                        boolean selected = consoleId.matches("(?i)[0-9a-f]{32}")
                                && nativeSelectPsnConsole(consoleId);
                        if (selected) {
                            getSharedPreferences("nyxian", MODE_PRIVATE).edit()
                                    .putString("psn_console_id", consoleId).apply();
                        }
                        status.setText("Found " + savedName + " at " + savedIp
                                + (selected ? ". PSN console ID selected for internet registration: " + consoleId
                                            : ". Local discovery is complete; PSN internet ID was not available."));
                    } else status.setText("PS5 replied, but its network address was invalid. Try manual console entry.");
                } else if (psnResult != null && psnResult.startsWith("FOUND_PSN\n")) {
                    String name = field(psnResult, "NAME");
                    String consoleId = field(psnResult, "ID");
                    boolean remotePlay = "1".equals(field(psnResult, "REMOTE_PLAY"));
                    boolean validId = consoleId.matches("(?i)[0-9a-f]{32}");
                    boolean selected = validId && nativeSelectPsnConsole(consoleId);
                    if (selected) {
                        getSharedPreferences("nyxian", MODE_PRIVATE).edit()
                                .putString("psn_console_id", consoleId).apply();
                    }
                    status.setText("Found " + (name.isEmpty() ? "your PS5" : name) + " on your PlayStation Network account. "
                            + (remotePlay ? "Remote Play is enabled. " : "Remote Play is disabled on the console. Enable it in PS5 settings. ")
                            + (selected ? "PSN console ID selected for registration: " + consoleId
                                        : "PSN returned an invalid console ID; registration cannot target this console yet."));
                } else if ("PSN_SIGN_IN_REQUIRED".equals(psnResult)) {
                    status.setText("No PS5 was found on this Wi-Fi network. Sign in with PlayStation QR to find consoles on your PSN account.");
                } else if ("NO_PSN_CONSOLE".equals(psnResult)) {
                    status.setText("No PS5 was found locally or on the signed-in PlayStation Network account.");
                } else if ("PSN_LOOKUP_TIMEOUT".equals(psnResult)) {
                    status.setText("Local discovery found no PS5, and PlayStation Network lookup timed out. Check internet and retry.");
                } else if (psnResult != null && psnResult.startsWith("PSN_LOOKUP_FAILED")) {
                    String detail = field(psnResult, "DETAIL");
                    String http = field(psnResult, "HTTP");
                    status.setText("Local discovery found no PS5. PlayStation lookup failed: "
                            + (detail.isEmpty() ? "unknown PSN/network error" : detail)
                            + (http.isEmpty() || "0".equals(http) ? "" : " (HTTP " + http + ")")
                            + ". Check internet, sign-in and retry.");
                } else {
                    status.setText(localResult.equals("NO_CONSOLE_FOUND")
                            ? "No PS5 found on the local network. Check Wi-Fi, or sign in with PlayStation QR to search your PSN account."
                            : "Discovery error: " + localResult);
                }
            });
        });
    }

    private boolean isValidIpv4(String address) {
        if (address == null) return false;
        String[] octets = address.split("\\.", -1);
        if (octets.length != 4) return false;
        for (String octet : octets) {
            if (octet.isEmpty() || octet.length() > 3) return false;
            try {
                int value = Integer.parseInt(octet);
                if (value < 0 || value > 255) return false;
            } catch (NumberFormatException error) { return false; }
        }
        return true;
    }
    // Android now enters the same immersive play experience as iOS immediately
    // after Start: full-screen video, compact top HUD and floating touch controls.
    private void startRemotePlay() {
        if (playerMode) return;
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
        showImmersivePlayer();
        playerStatus.setText("Starting PS5 Remote Play…");
        playerStage.postDelayed(this::startRemotePlayOnReadySurface, 450);
    }

    private void showImmersivePlayer() {
        if (playerMode) return;
        playerMode = true;
        playerZoom = 1f;
        playerPanX = playerPanY = 0f;
        touchL2 = touchR2 = 0;
        // Load persisted player presentation preferences before constructing the HUD.
        // Applying them after the first layout caused the previous build to briefly
        // render defaults and leave saved scaling/filter/stat visibility unapplied.
        android.content.SharedPreferences playerPrefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        playerStatsVisible = playerPrefs.getBoolean("show_stats", true);
        playerDisplayMode = playerPrefs.getString("screen_mode", "Native Aspect");
        playerVisualFilter = playerPrefs.getString("visual_filter", "Original");
        String savedOrientation = playerPrefs.getString("orientation", "Auto");
        setRequestedOrientation("Portrait".equals(savedOrientation) ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT :
                "Landscape".equals(savedOrientation) ? ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE :
                ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
        getWindow().getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);

        playerStage = new FrameLayout(this);
        playerStage.setBackgroundColor(Color.BLACK);
        if (streamSurface.getParent() instanceof ViewGroup)
            ((ViewGroup) streamSurface.getParent()).removeView(streamSurface);
        playerStage.addView(streamSurface, new FrameLayout.LayoutParams(-1, -1));

        // iOS-parity HUD: title/status at left, compact icon actions at right.
        playerStatus = text("Connecting to PlayStation…", 10, 0xFFD7DCE8, false);
        playerStatus.setMaxLines(1);
        TextView consoleLabel = text(savedName, 14, Color.WHITE, true);
        playerTopBar = new LinearLayout(this);
        playerTopBar.setGravity(Gravity.CENTER_VERTICAL);
        playerTopBar.setOrientation(LinearLayout.HORIZONTAL);
        playerTopBar.setPadding(dp(9), dp(7), dp(9), dp(7));
        playerTopBar.setBackground(rounded(0x66000000, 0x22FFFFFF, 20));

        LinearLayout title = column();
        title.addView(consoleLabel);
        title.addView(playerStatus, top(3));
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(0, -2, 1);
        titleLp.leftMargin = dp(5);
        titleLp.rightMargin = dp(5);
        playerTopBar.addView(title, titleLp);

        Button controlsToggle = compactPlayerButton("⌘");
        controlsToggle.setContentDescription("Toggle touch controls");
        controlsToggle.setOnClickListener(v -> {
            if (playerControls != null) {
                boolean show = playerControls.getVisibility() != View.VISIBLE;
                playerControls.setVisibility(show ? View.VISIBLE : View.GONE);
                if (!show) releaseAndroidTouchInputs();
            }
            scheduleHudHide();
        });
        playerTopBar.addView(controlsToggle);

        Button stats = compactPlayerButton("▤");
        stats.setContentDescription("Toggle performance statistics");
        stats.setOnClickListener(v -> {
            playerStatsVisible = !playerStatsVisible;
            if (playerStats != null) playerStats.setVisibility(playerHudVisible && playerStatsVisible ? View.VISIBLE : View.GONE);
            scheduleHudHide();
        });
        playerTopBar.addView(stats);

        Button party = compactPlayerButton("◉");
        party.setContentDescription("Watch Party");
        party.setOnClickListener(v -> showPlayerWatchParty());
        playerTopBar.addView(party);

        Button filter = compactPlayerButton("◐");
        filter.setContentDescription("Visual filters");
        filter.setOnClickListener(v -> showPlayerFilters());
        playerTopBar.addView(filter);

        Button display = compactPlayerButton("⛶");
        display.setContentDescription("Display mode: fit, fill or stretch");
        display.setOnClickListener(v -> showDisplayModeMenu(display));
        playerTopBar.addView(display);

        Button orientation = compactPlayerButton("↻");
        orientation.setContentDescription("Screen orientation");
        orientation.setOnClickListener(v -> showOrientationMenu(orientation));
        playerTopBar.addView(orientation);

        Button disconnect = compactPlayerButton("×");
        disconnect.setTextSize(19);
        disconnect.setContentDescription("Disconnect");
        disconnect.setOnClickListener(v -> stopRemotePlay());
        playerTopBar.addView(disconnect);

        FrameLayout.LayoutParams topLp = new FrameLayout.LayoutParams(-1, -2, Gravity.TOP);
        topLp.setMargins(dp(9), dp(9), dp(9), 0);
        playerStage.addView(playerTopBar, topLp);

        // Compact translucent statistics strip, matching the iOS HUD.
        playerStats = new LinearLayout(this);
        playerStats.setOrientation(LinearLayout.HORIZONTAL);
        playerStats.setGravity(Gravity.CENTER_VERTICAL);
        playerStats.setPadding(dp(10), dp(8), dp(10), dp(8));
        playerStats.setBackground(rounded(0x99000000, 0x22FFFFFF, 11));
        android.content.SharedPreferences statPrefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        addPlayerStat(playerStats, "RTT", "—");
        addPlayerStat(playerStats, "BITRATE", String.format(java.util.Locale.US, "%.1f Mbps", statPrefs.getInt("bitrate", 10000) / 1000.0));
        addPlayerStat(playerStats, "SPEED", "—");
        addPlayerStat(playerStats, "FPS", String.valueOf(statPrefs.getInt("fps", 60)));
        addPlayerStat(playerStats, "VIDEO", statPrefs.getInt("resolution", 1080) + "p");
        addPlayerStat(playerStats, "LOSS", "—");
        FrameLayout.LayoutParams statsLp = new FrameLayout.LayoutParams(-1, -2, Gravity.TOP);
        statsLp.setMargins(dp(10), dp(68), dp(10), 0);
        playerStage.addView(playerStats, statsLp);

        // Touch controls float over the game image; no separate bottom-player panel.
        LinearLayout controls = new LinearLayout(this);
        controls.setGravity(Gravity.CENTER_VERTICAL);
        controls.setOrientation(LinearLayout.HORIZONTAL);
        controls.setPadding(dp(3), dp(3), dp(3), dp(3));
        controls.setBackgroundColor(Color.TRANSPARENT);

        LinearLayout left = column();
        left.setGravity(Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        left.addView(createAnalogStick("L", true));
        LinearLayout dpadTop = new LinearLayout(this);
        dpadTop.setGravity(Gravity.CENTER);
        addOverlayTouch(dpadTop, "▲", 1 << 6);
        left.addView(dpadTop);
        LinearLayout dpadBottom = new LinearLayout(this);
        dpadBottom.setGravity(Gravity.CENTER);
        addOverlayTouch(dpadBottom, "◀", 1 << 4);
        addOverlayTouch(dpadBottom, "▼", 1 << 7);
        addOverlayTouch(dpadBottom, "▶", 1 << 5);
        left.addView(dpadBottom);
        LinearLayout leftShoulders = new LinearLayout(this);
        leftShoulders.setGravity(Gravity.CENTER);
        addTriggerTouch(leftShoulders, "L2", true);
        addOverlayTouch(leftShoulders, "L1", 1 << 8);
        left.addView(leftShoulders, top(2));

        LinearLayout right = column();
        right.setGravity(Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        right.addView(createAnalogStick("R", false));
        LinearLayout faceTop = new LinearLayout(this);
        faceTop.setGravity(Gravity.CENTER);
        addOverlayTouch(faceTop, "△", 1 << 3);
        addOverlayTouch(faceTop, "□", 1 << 2);
        right.addView(faceTop);
        LinearLayout faceBottom = new LinearLayout(this);
        faceBottom.setGravity(Gravity.CENTER);
        addOverlayTouch(faceBottom, "×", 1 << 0);
        addOverlayTouch(faceBottom, "○", 1 << 1);
        right.addView(faceBottom);
        LinearLayout rightShoulders = new LinearLayout(this);
        rightShoulders.setGravity(Gravity.CENTER);
        addTriggerTouch(rightShoulders, "R2", false);
        addOverlayTouch(rightShoulders, "R1", 1 << 9);
        right.addView(rightShoulders, top(2));
        LinearLayout options = new LinearLayout(this);
        options.setGravity(Gravity.CENTER);
        addOverlayTouch(options, "OPT", 1 << 12);
        addOverlayTouch(options, "PAD", 1 << 14);
        right.addView(options, top(2));

        controls.addView(left, new LinearLayout.LayoutParams(0, -2, 1));
        controls.addView(new View(this), new LinearLayout.LayoutParams(dp(10), 1));
        controls.addView(right, new LinearLayout.LayoutParams(0, -2, 1));
        FrameLayout.LayoutParams controlLp = new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM);
        controlLp.setMargins(dp(5), 0, dp(5), dp(8));
        playerStage.addView(controls, controlLp);
        playerControls = controls;
        playerControls.setVisibility(playerPrefs.getBoolean("show_controls",true)?View.VISIBLE:View.GONE);
        playerControls.setAlpha(playerPrefs.getFloat("controls_opacity",0.85f));

        // Use the same PlayStation mark as the iOS HUD instead of the old
        // generic dot button. Keep the touch target and controller bit mapping.
        FrameLayout ps = new FrameLayout(this);
        ps.setBackground(rounded(0xAA111827, 0x66FFFFFF, 31));
        ps.setTag("nyxian_ps_button");
        PlayStationMark psMark = new PlayStationMark(this);
        FrameLayout.LayoutParams psMarkLp = new FrameLayout.LayoutParams(dp(36), dp(36), Gravity.CENTER);
        ps.addView(psMark, psMarkLp);
        FrameLayout.LayoutParams psLp = new FrameLayout.LayoutParams(dp(62), dp(62), Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        psLp.topMargin = dp(78);
        playerStage.addView(ps, psLp);
        ps.setOnTouchListener((v, event) -> {
            if (event.getAction() == MotionEvent.ACTION_DOWN) { controllerButtons |= 1 << 15; sendTouchControllerState(); return true; }
            if (event.getAction() == MotionEvent.ACTION_UP || event.getAction() == MotionEvent.ACTION_CANCEL) {
                controllerButtons &= ~(1 << 15); sendTouchControllerState(); return true;
            }
            return true;
        });

        playerScaleDetector = new ScaleGestureDetector(this, new ScaleGestureDetector.SimpleOnScaleGestureListener() {
            @Override public boolean onScale(ScaleGestureDetector detector) {
                if (!getSharedPreferences("nyxian",MODE_PRIVATE).getBoolean("pinch_zoom",true)) return false;
                playerZoom = Math.max(1f, Math.min(3f, playerZoom * detector.getScaleFactor()));
                if (playerZoom <= 1f) playerPanX = playerPanY = 0f;
                streamSurface.setScaleX(playerBaseScaleX * playerZoom);
                streamSurface.setScaleY(playerBaseScaleY * playerZoom);
                streamSurface.setTranslationX(playerPanX);
                streamSurface.setTranslationY(playerPanY);
                return true;
            }
        });
        playerStage.setOnTouchListener((v, event) -> {
            playerScaleDetector.onTouchEvent(event);
            if (event.getAction() == MotionEvent.ACTION_DOWN) {
                lastPanX = event.getX(); lastPanY = event.getY(); playerPanning = false;
            } else if (event.getAction() == MotionEvent.ACTION_MOVE && event.getPointerCount() == 1
                    && playerZoom > 1f && !playerScaleDetector.isInProgress()
                    && getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean("pinch_zoom", true)) {
                float dx = event.getX() - lastPanX, dy = event.getY() - lastPanY;
                lastPanX = event.getX(); lastPanY = event.getY();
                playerPanX += dx; playerPanY += dy; playerPanning = true;
                float maxX = Math.max(0f, playerStage.getWidth() * (playerZoom - 1f) / 2f);
                float maxY = Math.max(0f, playerStage.getHeight() * (playerZoom - 1f) / 2f);
                playerPanX = Math.max(-maxX, Math.min(maxX, playerPanX));
                playerPanY = Math.max(-maxY, Math.min(maxY, playerPanY));
                streamSurface.setTranslationX(playerPanX);
                streamSurface.setTranslationY(playerPanY);
            } else if (event.getAction() == MotionEvent.ACTION_UP && event.getPointerCount() == 1 && !playerPanning
                    && !playerScaleDetector.isInProgress()) {
                setPlayerHudVisible(!playerHudVisible);
            }
            return true;
        });
        setContentView(playerStage);
        if (!WatchPartyCloudService.roomId(this).isEmpty()) { installCloudWatchPartyOverlay(); startCloudBroadcast(); }
        playerStage.addOnLayoutChangeListener((v, layoutLeft, layoutTop, layoutRight, layoutBottom, oldLeft, oldTop, oldRight, oldBottom) -> applyPlayerDisplayMode());
        applyPlayerDisplayMode();
        applyPlayerVisualFilter();
        setPlayerHudVisible(true);
        scheduleHudHide();
    }

    private Button compactPlayerButton(String label) {
        Button b = button(label);
        b.setTextSize(14);
        b.setMinWidth(dp(34));
        b.setMinimumWidth(dp(34));
        b.setWidth(dp(34));
        b.setHeight(dp(34));
        b.setPadding(0, 0, 0, 0);
        b.setGravity(Gravity.CENTER);
        b.setTextColor(Color.WHITE);
        b.setAllCaps(false);
        b.setBackground(rounded(0x99000000, 0x00000000, 30));
        return b;
    }

    private void addPlayerStat(LinearLayout row, String label, String value) {
        LinearLayout item = column();
        item.setGravity(Gravity.CENTER_VERTICAL);
        TextView heading = text(label, 8, 0x99FFFFFF, true);
        heading.setLetterSpacing(0.06f);
        TextView detail = text(value, 10, Color.WHITE, true);
        detail.setSingleLine(true);
        item.addView(heading);
        item.addView(detail, top(2));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1f);
        lp.leftMargin = dp(3);
        lp.rightMargin = dp(3);
        row.addView(item, lp);
    }

    private void showDisplayModeMenu(View anchor) {
        String[] modes = {"Fit / Native aspect", "Fill screen", "Stretch"};
        new AlertDialog.Builder(this).setTitle("Display mode").setItems(modes, (d, which) -> {
            playerDisplayMode = which == 1 ? "Fill" : which == 2 ? "Stretch" : "Native Aspect";
            applyPlayerDisplayMode(); scheduleHudHide();
        }).show();
    }

    private void showOrientationMenu(View anchor) {
        String[] modes = {"Auto rotate", "Portrait", "Landscape"};
        new AlertDialog.Builder(this).setTitle("Orientation").setItems(modes, (d, which) -> {
            setRequestedOrientation(which == 1 ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT :
                    which == 2 ? ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE : ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
            scheduleHudHide();
        }).show();
    }

    private void releaseAndroidTouchInputs() {
        controllerButtons = 0;
        leftX = leftY = rightX = rightY = 0;
        touchL2 = touchR2 = 0;
        sendTouchControllerState();
    }

    private void setPlayerHudVisible(boolean visible) {
        playerHudVisible = visible;
        if (visible) scheduleHudHide();
        if (playerTopBar != null) playerTopBar.setVisibility(visible ? View.VISIBLE : View.GONE);
        if (playerMode) {
            View ps = playerStage.findViewWithTag("nyxian_ps_button");
            if (ps != null) ps.setVisibility(visible ? View.VISIBLE : View.GONE);
            if (playerStats != null) playerStats.setVisibility(visible && playerStatsVisible ? View.VISIBLE : View.GONE);
        }
    }

    private void scheduleHudHide() {
        hudHandler.removeCallbacks(hidePlayerHud);
        hudHandler.postDelayed(hidePlayerHud, 5000);
    }

    private void showStreamingSettingsDialog() {
        Dialog dialog = new Dialog(this);
        LinearLayout page = column();
        page.setBackgroundColor(BG);

        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(dp(20), dp(16), dp(16), dp(12));
        TextView heading = text("SETTINGS", 19, Color.WHITE, true);
        heading.setLetterSpacing(0.12f);
        header.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
        Button close = button("Done");
        close.setMinHeight(dp(40));
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close);
        page.addView(header);

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(false);
        scroll.setClipToPadding(false);
        LinearLayout content = column();
        content.setPadding(dp(18), dp(8), dp(18), dp(30));
        scroll.addView(content);
        page.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

        LinearLayout profiles = settingsSection(content, "STREAM PROFILES");
        profiles.addView(text("Save, load and manage your own combinations of stream settings.", 12, 0xFF9DA8C0, false), top(8));
        Button manageProfiles = button("Manage Stream Profiles");
        manageProfiles.setOnClickListener(v -> showStreamProfileManager());
        profiles.addView(manageProfiles, top(12));

        LinearLayout device = settingsSection(content, "DEVICE DISPLAY");
        addSettingsChoiceRow(device, "Orientation", "Rotate automatically or lock the player", "orientation",
                new String[]{"Auto", "Portrait", "Landscape"});
        addSettingsChoiceRow(device, "Display target", "Choose a display label or enter a custom pixel size", "display_profile",
                new String[]{"Auto", "CMF Phone 2 Pro", "Manual"});
        android.util.DisplayMetrics displayMetrics = getResources().getDisplayMetrics();
        device.addView(text("Detected panel: " + displayMetrics.widthPixels + " × " + displayMetrics.heightPixels
                + " px. Display target labels do not change the physical panel or the PS5 encoded stream size.",
                11, 0xFF9DA8C0, false), top(6));

        LinearLayout video = settingsSection(content, "VIDEO & FRAME RATE");
        addSettingsChoiceRow(video, "Resolution", "Requested PS5 stream resolution", "resolution_label",
                new String[]{"360p", "540p", "720p", "1080p"});
        addSettingsChoiceRow(video, "Frame rate", "Native stream frame rate", "fps_label",
                new String[]{"30 FPS", "60 FPS"});
        addSettingsSliderRow(video, "Video bitrate", "Request range: 2–100 Mbps", "bitrate", 2000, 100000, 1000, " Mbps");

        LinearLayout display = settingsSection(content, "DISPLAY");
        addSettingsChoiceRow(display, "Screen scaling", "Fit, fill or stretch the video", "screen_mode",
                new String[]{"Native Aspect", "Fill", "Stretch"});
        addSettingsSwitchRow(display, "Pinch to zoom", "Pinch to zoom the video up to 3×", "pinch_zoom", true);
        addSettingsChoiceRow(display, "Visual filter", "16 display filters; output-only processing", "visual_filter",
                new String[]{"Original", "Vivid", "Monochrome", "Noir", "Sepia", "Warm", "Cool", "Cinema",
                        "Vintage", "Arcade", "Night", "Bright", "Soft", "High Contrast", "Emerald", "Crimson"});

        LinearLayout network = settingsSection(content, "NETWORK & LATENCY");
        addSettingsChoiceRow(network, "Network profile", "Choose the latency / smoothness preset", "performance",
                new String[]{"Low Latency", "Balanced", "Smooth"});
        addSettingsSwitchRow(network, "Reconnect after a stream drop", "Automatically retry after interruptions", "reconnect", true);

        LinearLayout audio = settingsSection(content, "DECODING & AUDIO");
        audio.addView(text("Hardware H.264 decoding is used by the current Android video path.", 12, 0xFF9DA8C0, false), top(8));
        addSettingsSwitchRow(audio, "Stream audio", "Enable or mute Remote Play audio", "audio_enabled", true);
        audio.addView(text("Audio uses Android's low-latency AAudio output path. Tune the output ring target for latency versus stability.", 11, 0xFF9DA8C0, false), top(8));
        addSettingsSliderRow(audio, "Audio output buffer", "Lower values reduce buffering; raise it if audio crackles on unstable networks.", "audio_buffer_ms", 5, 100, 5, " ms");

        LinearLayout controllers = settingsSection(content, "CONTROLLERS");
        controllers.addView(text("Touch controls and standard Android gamepads are supported. Adaptive triggers, streamed haptics and gyro forwarding are not currently exposed.", 12, 0xFF9DA8C0, false), top(8));
        addSettingsChoiceRow(controllers, "Controller mode", "Single player or local co-op", "controller_mode",
                new String[]{"One controller", "Two controllers (local co-op)"});
        addSettingsSwitchRow(controllers, "Show touch controls", "Show the on-screen controller during play", "show_controls", true);
        addSettingsSliderRow(controllers, "Touch control opacity", "Adjust on-screen control transparency", "controls_opacity", 35, 100, 5, "%");

        LinearLayout hud = settingsSection(content, "IN-STREAM HUD");
        addSettingsSwitchRow(hud, "Performance overlay", "Show stream performance information", "show_stats", true);

        LinearLayout advanced = settingsSection(content, "EXPERIMENTAL DISPLAY");
        advanced.addView(text("90/120 FPS generation, HDR10/Dolby Vision, 2D-to-3D conversion and native 4K output are not supported by the current Android streaming engine. Unsupported options are not shown as active controls.", 12, 0xFF9DA8C0, false), top(8));

        TextView footer = text("NYXIAN REMOTE • SETTINGS", 10, 0xFF65708A, true);
        footer.setGravity(Gravity.CENTER);
        content.addView(footer, top(24));

        dialog.setContentView(page);
        dialog.show();
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);
            dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
        }
    }

    private LinearLayout settingsSection(LinearLayout parent, String title) {
        LinearLayout section = card();
        section.setPadding(dp(16), dp(16), dp(16), dp(16));
        section.addView(sectionHeading(title));
        parent.addView(section, top(14));
        return section;
    }

    private void addSettingsChoiceRow(LinearLayout section, String title, String detail,
                                      String key, String[] choices) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(0, dp(13), 0, dp(13));
        LinearLayout labels = column();
        labels.addView(text(title, 14, Color.WHITE, true));
        labels.addView(text(detail, 11, 0xFF9DA8C0, false), top(4));
        row.addView(labels, new LinearLayout.LayoutParams(0, -2, 1));
        TextView value = text(settingsValue(key), 12, 0xFF79A7FF, true);
        value.setGravity(Gravity.CENTER_VERTICAL | Gravity.RIGHT);
        row.addView(value);
        row.setClickable(true);
        row.setFocusable(true);
        row.setOnClickListener(v -> chooseSetting(title, choices, key, () -> value.setText(settingsValue(key))));
        section.addView(row);
        addSettingsDivider(section);
    }

    private void addSettingsSwitchRow(LinearLayout section, String title, String detail,
                                      String key, boolean defaultValue) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(0, dp(10), 0, dp(10));
        LinearLayout labels = column();
        labels.addView(text(title, 14, Color.WHITE, true));
        labels.addView(text(detail, 11, 0xFF9DA8C0, false), top(4));
        row.addView(labels, new LinearLayout.LayoutParams(0, -2, 1));
        Switch toggle = new Switch(this);
        toggle.setChecked(getSharedPreferences("nyxian", MODE_PRIVATE).getBoolean(key, defaultValue));
        toggle.setOnCheckedChangeListener((buttonView, checked) -> {
            getSharedPreferences("nyxian", MODE_PRIVATE).edit().putBoolean(key, checked).apply();
            if ("show_stats".equals(key)) {
                playerStatsVisible = checked;
                if (playerStats != null) playerStats.setVisibility(checked && playerHudVisible ? View.VISIBLE : View.GONE);
            } else if ("show_controls".equals(key) && playerControls != null) {
                playerControls.setVisibility(checked ? View.VISIBLE : View.GONE);
            }
        });
        row.addView(toggle);
        section.addView(row);
        addSettingsDivider(section);
    }

    private void addSettingsSliderRow(LinearLayout section, String title, String detail,
                                      String key, int min, int max, int step, String suffix) {
        LinearLayout block = column();
        block.setPadding(0, dp(12), 0, dp(12));
        LinearLayout topRow = new LinearLayout(this);
        topRow.setGravity(Gravity.CENTER_VERTICAL);
        topRow.addView(text(title, 14, Color.WHITE, true), new LinearLayout.LayoutParams(0, -2, 1));
        TextView value = text(settingsSliderValue(key, suffix), 13, 0xFF79A7FF, true);
        topRow.addView(value);
        block.addView(topRow);
        block.addView(text(detail, 11, 0xFF9DA8C0, false), top(4));
        SeekBar slider = new SeekBar(this);
        int current = settingsSliderCurrent(key, min);
        slider.setMax((max - min) / step);
        slider.setProgress(Math.max(0, Math.min(slider.getMax(), (current - min) / step)));
        slider.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                int selected = min + progress * step;
                value.setText(settingsSliderFormat(key, selected, suffix));
                if (fromUser) saveSettingsSlider(key, selected);
            }
            @Override public void onStartTrackingTouch(SeekBar seekBar) {}
            @Override public void onStopTrackingTouch(SeekBar seekBar) {}
        });
        block.addView(slider, top(4));
        section.addView(block);
        addSettingsDivider(section);
    }

    private int settingsSliderCurrent(String key, int fallback) {
        android.content.SharedPreferences p = getSharedPreferences("nyxian", MODE_PRIVATE);
        if ("controls_opacity".equals(key)) return Math.round(p.getFloat(key, 0.85f) * 100);
        return p.getInt(key, "bitrate".equals(key) ? 10000 : "audio_buffer_ms".equals(key) ? 20 : fallback);
    }

    private String settingsSliderValue(String key, String suffix) {
        return settingsSliderFormat(key, settingsSliderCurrent(key, "bitrate".equals(key) ? 10000 : 85), suffix);
    }

    private String settingsSliderFormat(String key, int value, String suffix) {
        return "bitrate".equals(key) ? String.format(java.util.Locale.US, "%.1f%s", value / 1000.0, suffix)
                : value + suffix;
    }

    private void saveSettingsSlider(String key, int value) {
        android.content.SharedPreferences.Editor edit = getSharedPreferences("nyxian", MODE_PRIVATE).edit();
        if ("controls_opacity".equals(key)) {
            edit.putFloat(key, value / 100f).putString("opacity_label", value + "%");
            if (playerControls != null) playerControls.setAlpha(value / 100f);
        } else if ("bitrate".equals(key)) {
            edit.putInt(key, value).putString("bitrate_label", (value / 1000) + " Mbps");
        } else if ("audio_buffer_ms".equals(key)) {
            edit.putInt(key, value).putString("audio_buffer_label", value + " ms");
        }
        edit.apply();
    }

    private String settingsValue(String key) {
        android.content.SharedPreferences p = getSharedPreferences("nyxian", MODE_PRIVATE);
        if ("resolution_label".equals(key)) return p.getInt("resolution", 1080) + "p";
        if ("fps_label".equals(key)) return p.getInt("fps", 60) + " FPS";
        if ("bitrate_label".equals(key)) return (p.getInt("bitrate", 10000) / 1000) + " Mbps";
        if ("audio_buffer_label".equals(key)) return p.getInt("audio_buffer_ms", 20) + " ms";
        if ("opacity_label".equals(key)) return Math.round(p.getFloat("controls_opacity", 0.85f) * 100) + "%";
        if ("controller_mode".equals(key)) return p.getBoolean("two_controllers", false)
                ? "Two controllers (local co-op)" : "One controller";
        if ("orientation".equals(key)) return p.getString(key, "Auto");
        if ("display_profile".equals(key)) {
            String profile = p.getString(key, "Auto");
            if ("Manual".equals(profile))
                return "Manual • " + p.getInt("custom_width", displayMetricsWidth()) + "×" + p.getInt("custom_height", displayMetricsHeight());
            return profile;
        }
        if ("screen_mode".equals(key)) return p.getString(key, "Native Aspect");
        if ("visual_filter".equals(key)) return p.getString(key, "Original");
        if ("performance".equals(key) || "stream_profile".equals(key)) return p.getString(key, "Balanced");
        return p.getString(key, "");
    }

    private void addSettingsDivider(LinearLayout section) {
        View divider = new View(this);
        divider.setBackgroundColor(0x22FFFFFF);
        section.addView(divider, new LinearLayout.LayoutParams(-1, dp(1)));
    }

    private static final String[] PROFILE_SETTING_KEYS = {
            "stream_profile", "orientation", "resolution", "resolution_label", "fps", "fps_label",
            "bitrate", "bitrate_label", "screen_mode", "pinch_zoom", "visual_filter", "performance",
            "reconnect", "audio_enabled", "audio_buffer_ms", "audio_buffer_label", "controller_mode",
            "two_controllers", "show_controls", "controls_opacity", "opacity_label", "show_stats", "display_profile", "custom_width", "custom_height"
    };

    private void showStreamProfileManager() {
        android.content.SharedPreferences prefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        org.json.JSONObject profiles;
        try { profiles = new org.json.JSONObject(prefs.getString("stream_profiles_v1", "{}")); }
        catch (org.json.JSONException error) { profiles = new org.json.JSONObject(); }
        java.util.ArrayList<String> names = new java.util.ArrayList<>();
        java.util.Iterator<String> keys = profiles.keys();
        while (keys.hasNext()) names.add(keys.next());
        java.util.Collections.sort(names, String.CASE_INSENSITIVE_ORDER);
        String[] actions = {"Load saved profile", "Save current settings as profile", "Delete saved profile"};
        new AlertDialog.Builder(this).setTitle("Stream Profiles").setItems(actions, (dialog, which) -> {
            if (which == 0) {
                if (names.isEmpty()) { Toast.makeText(this, "No saved profiles yet.", Toast.LENGTH_SHORT).show(); return; }
                new AlertDialog.Builder(this).setTitle("Load profile").setItems(names.toArray(new String[0]), (d, index) -> loadStreamProfile(names.get(index))).setNegativeButton("CANCEL", null).show();
            } else if (which == 1) {
                EditText name = new EditText(this);
                name.setSingleLine(true);
                name.setHint("Profile name");
                new AlertDialog.Builder(this).setTitle("Save current settings").setView(name)
                        .setPositiveButton("SAVE", (d, w) -> saveStreamProfile(name.getText().toString()))
                        .setNegativeButton("CANCEL", null).show();
            } else {
                if (names.isEmpty()) { Toast.makeText(this, "No saved profiles to delete.", Toast.LENGTH_SHORT).show(); return; }
                new AlertDialog.Builder(this).setTitle("Delete profile").setItems(names.toArray(new String[0]), (d, index) -> {
                    String selected = names.get(index);
                    try {
                        org.json.JSONObject updated = new org.json.JSONObject(prefs.getString("stream_profiles_v1", "{}"));
                        updated.remove(selected);
                        android.content.SharedPreferences.Editor deleteEdit =
                                prefs.edit().putString("stream_profiles_v1", updated.toString());
                        if (selected.equals(prefs.getString("active_stream_profile", "")))
                            deleteEdit.remove("active_stream_profile");
                        deleteEdit.apply();
                        Toast.makeText(this, "Deleted " + selected, Toast.LENGTH_SHORT).show();
                    } catch (org.json.JSONException error) {
                        Toast.makeText(this, "Could not delete profile.", Toast.LENGTH_SHORT).show();
                    }
                }).setNegativeButton("CANCEL", null).show();
            }
        }).setNegativeButton("CLOSE", null).show();
    }

    private void saveStreamProfile(String rawName) {
        String name = rawName == null ? "" : rawName.trim();
        if (name.isEmpty()) { Toast.makeText(this, "Enter a profile name.", Toast.LENGTH_SHORT).show(); return; }
        if (name.length() > 32) { Toast.makeText(this, "Profile names must be 32 characters or fewer.", Toast.LENGTH_SHORT).show(); return; }
        android.content.SharedPreferences prefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        try {
            org.json.JSONObject profiles = new org.json.JSONObject(prefs.getString("stream_profiles_v1", "{}"));
            org.json.JSONObject snapshot = new org.json.JSONObject();
            Map<String, ?> all = prefs.getAll();
            for (String key : PROFILE_SETTING_KEYS) {
                Object value = all.containsKey(key) ? all.get(key) : defaultProfileSetting(key);
                if (value != null) snapshot.put(key, value);
            }
            profiles.put(name, snapshot);
            prefs.edit().putString("stream_profiles_v1", profiles.toString())
                    .putString("active_stream_profile", name).apply();
            Toast.makeText(this, "Saved profile: " + name, Toast.LENGTH_SHORT).show();
        } catch (org.json.JSONException error) {
            Toast.makeText(this, "Could not save profile.", Toast.LENGTH_SHORT).show();
        }
    }

    private Object defaultProfileSetting(String key) {
        switch (key) {
            case "orientation": return "Auto";
            case "resolution": return 1080;
            case "resolution_label": return "1080p";
            case "fps": return 60;
            case "fps_label": return "60 FPS";
            case "bitrate": return 10000;
            case "bitrate_label": return "10 Mbps";
            case "screen_mode": return "Native Aspect";
            case "pinch_zoom": return true;
            case "visual_filter": return "Original";
            case "stream_profile":
            case "performance": return "Balanced";
            case "reconnect":
            case "audio_enabled":
            case "show_controls":
            case "show_stats": return true;
            case "audio_buffer_ms": return 20;
            case "audio_buffer_label": return "20 ms";
            case "display_profile": return "Auto";
            case "custom_width": return displayMetricsWidth();
            case "custom_height": return displayMetricsHeight();
            case "controller_mode": return "One controller";
            case "two_controllers": return false;
            case "controls_opacity": return 0.85f;
            case "opacity_label": return "85%";
            default: return null;
        }
    }

    private void loadStreamProfile(String name) {
        android.content.SharedPreferences prefs = getSharedPreferences("nyxian", MODE_PRIVATE);
        try {
            org.json.JSONObject profiles = new org.json.JSONObject(prefs.getString("stream_profiles_v1", "{}"));
            org.json.JSONObject snapshot = profiles.optJSONObject(name);
            if (snapshot == null) { Toast.makeText(this, "Profile not found.", Toast.LENGTH_SHORT).show(); return; }
            android.content.SharedPreferences.Editor edit = prefs.edit();
            for (String key : PROFILE_SETTING_KEYS) {
                if (!snapshot.has(key) || snapshot.isNull(key)) continue;
                Object value = snapshot.get(key);
                if (value instanceof Boolean) edit.putBoolean(key, (Boolean) value);
                else if ("controls_opacity".equals(key)) edit.putFloat(key, (float) snapshot.getDouble(key));
                else if (value instanceof Number) edit.putInt(key, ((Number) value).intValue());
                else if (value instanceof String) edit.putString(key, (String) value);
            }
            edit.putString("active_stream_profile", name).apply();
            twoControllerMode = prefs.getBoolean("two_controllers", false);
            playerDisplayMode = prefs.getString("screen_mode", "Native Aspect");
            playerVisualFilter = prefs.getString("visual_filter", "Original");
            if ("Portrait".equals(prefs.getString("orientation", "Auto")))
                setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT);
            else if ("Landscape".equals(prefs.getString("orientation", "Auto")))
                setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE);
            else setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
            if (playerControls != null) {
                playerControls.setVisibility(prefs.getBoolean("show_controls", true) ? View.VISIBLE : View.GONE);
                playerControls.setAlpha(prefs.getFloat("controls_opacity", 0.85f));
            }
            playerStatsVisible = prefs.getBoolean("show_stats", true);
            if (playerStats != null) playerStats.setVisibility(playerStatsVisible ? View.VISIBLE : View.GONE);
            if (playerMode) { applyPlayerDisplayMode(); applyPlayerVisualFilter(); }
            Toast.makeText(this, "Loaded profile: " + name, Toast.LENGTH_SHORT).show();
        } catch (org.json.JSONException error) {
            Toast.makeText(this, "Could not load profile.", Toast.LENGTH_SHORT).show();
        }
    }
    private int displayMetricsWidth() { return getResources().getDisplayMetrics().widthPixels; }
    private int displayMetricsHeight() { return getResources().getDisplayMetrics().heightPixels; }

    private void showCustomDisplayTargetDialog() {
        LinearLayout fields = new LinearLayout(this);
        fields.setOrientation(LinearLayout.HORIZONTAL);
        fields.setPadding(dp(16), dp(8), dp(16), dp(8));
        EditText width = new EditText(this);
        width.setSingleLine(true);
        width.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        width.setHint("Width");
        width.setText(String.valueOf(getSharedPreferences("nyxian", MODE_PRIVATE).getInt("custom_width", displayMetricsWidth())));
        EditText height = new EditText(this);
        height.setSingleLine(true);
        height.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        height.setHint("Height");
        height.setText(String.valueOf(getSharedPreferences("nyxian", MODE_PRIVATE).getInt("custom_height", displayMetricsHeight())));
        fields.addView(width, new LinearLayout.LayoutParams(0, dp(52), 1));
        TextView cross = text("×", 18, Color.WHITE, true);
        cross.setGravity(Gravity.CENTER);
        fields.addView(cross, new LinearLayout.LayoutParams(dp(34), dp(52)));
        fields.addView(height, new LinearLayout.LayoutParams(0, dp(52), 1));
        new AlertDialog.Builder(this).setTitle("Custom display target").setMessage("These dimensions label your display target only; they do not change the phone panel or PS5 stream resolution.")
                .setView(fields).setPositiveButton("SAVE", (dialog, which) -> {
                    try {
                        int w = Integer.parseInt(width.getText().toString().trim());
                        int h = Integer.parseInt(height.getText().toString().trim());
                        if (w < 320 || w > 10000 || h < 320 || h > 10000) throw new NumberFormatException();
                        getSharedPreferences("nyxian", MODE_PRIVATE).edit().putString("display_profile", "Manual")
                                .putInt("custom_width", w).putInt("custom_height", h).apply();
                    } catch (NumberFormatException error) {
                        Toast.makeText(this, "Enter valid display dimensions between 320 and 10000 pixels.", Toast.LENGTH_LONG).show();
                    }
                }).setNegativeButton("CANCEL", null).show();
    }
    private void chooseSetting(String title, String[] choices, String key) {
        chooseSetting(title, choices, key, null);
    }

    private void chooseSetting(String title, String[] choices, String key, Runnable afterChange) {
        android.content.SharedPreferences p=getSharedPreferences("nyxian",MODE_PRIVATE);
        String current=p.getString(key, choices[0]);
        if ("controller_mode".equals(key) && choices.length > 1)
            current = p.getBoolean("two_controllers", false) ? choices[1] : choices[0];
        if ("resolution_label".equals(key)) current=p.getInt("resolution",1080)+"p";
        if ("fps_label".equals(key)) current=p.getInt("fps",60)+" FPS";
        if ("bitrate_label".equals(key)) current=(p.getInt("bitrate",10000)/1000)+" Mbps";
        if ("audio_buffer_label".equals(key)) current=p.getInt("audio_buffer_ms",20)+" ms";
        if ("opacity_label".equals(key)) current=(int)(p.getFloat("controls_opacity",0.85f)*100)+"%";
        new AlertDialog.Builder(this).setTitle(title).setSingleChoiceItems(choices, indexOf(choices,current), (d,w)->{
            p.edit().putString(key,choices[w]).apply();
            if ("resolution_label".equals(key)) p.edit().putInt("resolution",Integer.parseInt(choices[w].replace("p",""))).apply();
            if ("fps_label".equals(key)) p.edit().putInt("fps",w==0?30:60).apply();
            if ("bitrate_label".equals(key)) p.edit().putInt("bitrate",Integer.parseInt(choices[w].split(" ")[0])*1000).apply();
            if ("audio_buffer_label".equals(key)) p.edit().putInt("audio_buffer_ms",Integer.parseInt(choices[w].split(" ")[0])).apply();
            if ("opacity_label".equals(key)) p.edit().putFloat("controls_opacity",Integer.parseInt(choices[w].replace("%",""))/100f).apply();
            if ("controller_mode".equals(key)) { twoControllerMode=w==1; p.edit().putBoolean("two_controllers",twoControllerMode).apply(); }
            if ("display_profile".equals(key)) p.edit().putString("display_profile", choices[w]).apply();
            if ("display_profile".equals(key) && "Manual".equals(choices[w])) {
                d.dismiss();
                showCustomDisplayTargetDialog();
                return;
            }
            if ("screen_mode".equals(key)) playerDisplayMode=choices[w];
            if ("visual_filter".equals(key)) { playerVisualFilter=choices[w]; applyPlayerVisualFilter(); }
            if ("orientation".equals(key)) setRequestedOrientation("Portrait".equals(choices[w])?ActivityInfo.SCREEN_ORIENTATION_PORTRAIT:"Landscape".equals(choices[w])?ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE:ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
            if ("opacity_label".equals(key) && playerControls!=null) playerControls.setAlpha(Integer.parseInt(choices[w].replace("%",""))/100f);
            if ("stream_profile".equals(key) || "performance".equals(key)) {
                applyPerformancePreset(p, choices[w]);
                Toast.makeText(this, choices[w] + " settings saved for the next session.", Toast.LENGTH_SHORT).show();
            }
            if (playerMode) { applyPlayerDisplayMode(); applyPlayerVisualFilter(); }
            if (afterChange != null) afterChange.run();
            d.dismiss();
        }).setNegativeButton("CLOSE",null).show();
    }
    private void applyPerformancePreset(android.content.SharedPreferences prefs, String preset) {
        int resolution = "Low Latency".equals(preset) ? 720 : 1080;
        int fps = 60;
        int bitrate = "Low Latency".equals(preset) ? 12000 : "Smooth".equals(preset) ? 40000 : 20000;
        int audioBuffer = "Low Latency".equals(preset) ? 5 : "Smooth".equals(preset) ? 40 : 20;
        prefs.edit()
                .putInt("resolution", resolution)
                .putString("resolution_label", resolution + "p")
                .putInt("fps", fps)
                .putString("fps_label", fps + " FPS")
                .putInt("bitrate", bitrate)
                .putString("bitrate_label", (bitrate / 1000) + " Mbps")
                .putInt("audio_buffer_ms", audioBuffer)
                .putString("audio_buffer_label", audioBuffer + " ms")
                .apply();
    }

    private void toggleSetting(String title,String key,boolean defaultValue) {
        android.content.SharedPreferences p=getSharedPreferences("nyxian",MODE_PRIVATE);
        boolean enabled=p.getBoolean(key,defaultValue);
        new AlertDialog.Builder(this).setTitle(title).setMessage("Currently " + (enabled?"On":"Off") + ". Toggle this setting?").setPositiveButton("TOGGLE",(d,w)->{ p.edit().putBoolean(key,!enabled).apply(); if("show_stats".equals(key)){playerStatsVisible=!enabled;if(playerStats!=null)playerStats.setVisibility(playerStatsVisible?View.VISIBLE:View.GONE);} if("show_controls".equals(key)&&playerControls!=null)playerControls.setVisibility(!enabled?View.VISIBLE:View.GONE); }).setNegativeButton("CANCEL",null).show();
    }
    private int indexOf(String[] values,String value){for(int i=0;i<values.length;i++)if(values[i].equals(value))return i;return 0;}

    private void showPlayerSettings() {
        String[] choices = {"Show / hide touch controls", "Fit / Native aspect", "Fill screen", "Stretch", "Auto rotate", "Portrait", "Landscape", "Reset zoom", "Watch Party", "Disconnect"};
        new AlertDialog.Builder(this).setTitle("Player settings").setItems(choices, (dialog, which) -> {
            switch (which) {
                case 0:
                    if (playerControls != null) playerControls.setVisibility(
                            playerControls.getVisibility() == View.VISIBLE ? View.GONE : View.VISIBLE);
                    break;
                case 1: playerDisplayMode = "Native Aspect"; applyPlayerDisplayMode(); break;
                case 2: playerDisplayMode = "Fill"; applyPlayerDisplayMode(); break;
                case 3: playerDisplayMode = "Stretch"; applyPlayerDisplayMode(); break;
                case 4: setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED); break;
                case 5: setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT); break;
                case 6: setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE); break;
                case 7:
                    playerZoom = 1f; playerPanX = playerPanY = 0f; applyPlayerDisplayMode(); break;
                case 8: showPlayerWatchParty(); break;
                case 9: stopRemotePlay(); break;
            }
            scheduleHudHide();
        }).show();
    }

    private void showPlayerFilters() {
        String[] filters = {"Original", "Vivid", "Monochrome", "Noir", "Sepia", "Warm", "Cool",
                "Cinema", "Vintage", "Arcade", "Night", "Bright", "Soft", "High Contrast",
                "Emerald", "Crimson"};
        new AlertDialog.Builder(this).setTitle("Visual filter").setSingleChoiceItems(filters,
                java.util.Arrays.asList(filters).indexOf(playerVisualFilter), (dialog, which) -> {
                    playerVisualFilter = filters[which];
                    applyPlayerVisualFilter();
                    dialog.dismiss();
                    scheduleHudHide();
                }).setNegativeButton("CLOSE", null).show();
    }

    private void applyPlayerVisualFilter() {
        if (streamSurface == null) return;
        if (Build.VERSION.SDK_INT < 31) {
            if (!"Original".equals(playerVisualFilter))
                Toast.makeText(this, "Live visual filters require Android 12 or later.", Toast.LENGTH_LONG).show();
            return;
        }
        if ("Original".equals(playerVisualFilter)) {
            streamSurface.setRenderEffect(null);
            return;
        }
        ColorMatrix matrix = new ColorMatrix();
        switch (playerVisualFilter) {
            case "Monochrome": matrix.setSaturation(0f); break;
            case "Noir": matrix.setSaturation(0f); matrix.postConcat(contrastMatrix(1.55f, 0f)); break;
            case "Vivid": matrix.setSaturation(1.55f); matrix.postConcat(contrastMatrix(1.12f, 5f)); break;
            case "Sepia": matrix.setSaturation(0.55f); matrix.postConcat(tintMatrix(1f, .83f, .62f)); break;
            case "Vintage": matrix.setSaturation(.55f); matrix.postConcat(tintMatrix(1f, .83f, .62f)); matrix.postConcat(contrastMatrix(.9f, 0f)); break;
            case "Warm": matrix.setSaturation(1.12f); matrix.postConcat(tintMatrix(1f, .94f, .82f)); break;
            case "Cool": matrix.setSaturation(1.08f); matrix.postConcat(tintMatrix(.84f, .92f, 1f)); break;
            case "Cinema": matrix.setSaturation(.82f); matrix.postConcat(contrastMatrix(1.2f, -6f)); break;
            case "Arcade": matrix.setSaturation(1.8f); matrix.postConcat(contrastMatrix(1.3f, 4f)); break;
            case "Night": matrix.setSaturation(1f); matrix.postConcat(tintMatrix(.82f, .9f, 1f)); matrix.postConcat(contrastMatrix(1.12f, -20f)); break;
            case "Bright": matrix.setSaturation(1.08f); matrix.postConcat(contrastMatrix(1.04f, 20f)); break;
            case "Soft": matrix.setSaturation(.85f); matrix.postConcat(contrastMatrix(.88f, 6f)); break;
            case "High Contrast": matrix.setSaturation(1.12f); matrix.postConcat(contrastMatrix(1.45f, 0f)); break;
            case "Emerald": matrix.setSaturation(1.15f); matrix.postConcat(tintMatrix(.82f, 1f, .88f)); break;
            case "Crimson": matrix.setSaturation(1.18f); matrix.postConcat(tintMatrix(1f, .82f, .84f)); break;
        }
        streamSurface.setRenderEffect(RenderEffect.createColorFilterEffect(new ColorMatrixColorFilter(matrix)));
    }

    private ColorMatrix contrastMatrix(float contrast, float brightness) {
        float translate = 128f * (1f - contrast) + brightness;
        return new ColorMatrix(new float[] {
                contrast, 0, 0, 0, translate,
                0, contrast, 0, 0, translate,
                0, 0, contrast, 0, translate,
                0, 0, 0, 1, 0
        });
    }

    private ColorMatrix tintMatrix(float red, float green, float blue) {
        return new ColorMatrix(new float[] {
                red, 0, 0, 0, 0,
                0, green, 0, 0, 0,
                0, 0, blue, 0, 0,
                0, 0, 0, 1, 0
        });
    }

    private String selectedQualityLabel() {
        if (qualityPicker == null || qualityPicker.getSelectedItem() == null) return "Quality: default";
        return qualityPicker.getSelectedItem().toString();
    }

    private void applyPlayerDisplayMode() {
        if (!playerMode || playerStage == null || streamSurface == null) return;
        int width = playerStage.getWidth(), height = playerStage.getHeight();
        if (width <= 0 || height <= 0) return;
        FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) streamSurface.getLayoutParams();
        lp.gravity = Gravity.CENTER;
        playerBaseScaleX = 1f;
        playerBaseScaleY = 1f;
        if ("Stretch".equals(playerDisplayMode)) {
            lp.width = width; lp.height = height;
        } else {
            float videoRatio = 16f / 9f;
            float viewRatio = (float) width / height;
            if ("Fill".equals(playerDisplayMode)) {
                lp.width = width; lp.height = height;
                if (viewRatio > videoRatio) playerBaseScaleY = viewRatio / videoRatio;
                else playerBaseScaleX = videoRatio / viewRatio;
            } else if (viewRatio > videoRatio) {
                lp.width = (int)(height * videoRatio); lp.height = height;
            } else {
                lp.width = width; lp.height = (int)(width / videoRatio);
            }
        }
        streamSurface.setLayoutParams(lp);
        streamSurface.setScaleX(playerBaseScaleX * playerZoom);
        streamSurface.setScaleY(playerBaseScaleY * playerZoom);
        streamSurface.setTranslationX(playerPanX);
        streamSurface.setTranslationY(playerPanY);
    }

    private void startCloudRtc(String roomId, boolean host, TextView info,
                                ImageView fallback, org.webrtc.SurfaceViewRenderer renderer) {
        WatchPartyRtcService previous = watchPartyRtc;
        if (previous != null && watchPartyRtcHost) revokeWatchPartyController(previous);
        if (previous != null) previous.disconnect();
        watchPartyRtc = null;
        watchPartyRtcHost = host;
        watchPartyGuestControlGranted = false;
        watchPartyGuestControlRequested = false;
        watchPartyControlSeat = 0;
        watchPartyGuestButtons = 0;
        if (watchPartyControlPanel != null) watchPartyControlPanel.setVisibility(View.VISIBLE);
        if (watchPartyGuestPadPanel != null) watchPartyGuestPadPanel.setVisibility(View.GONE);
        if (watchPartyRevokeButton != null) watchPartyRevokeButton.setVisibility(View.GONE);
        if (watchPartyRequestButton != null) {
            watchPartyRequestButton.setVisibility(host ? View.GONE : View.VISIBLE);
            watchPartyRequestButton.setEnabled(false);
            watchPartyRequestButton.setText("WAITING FOR SECURE CHANNEL");
        }
        if (watchPartyControlStatus != null) watchPartyControlStatus.setText(host
                ? "Host controls remain active until you approve a guest."
                : "View only. Request controller access from the host.");
        worker.execute(() -> {
            try {
                String token = WatchPartyCloudService.accessToken(this);
                WatchPartyRtcService rtc = new WatchPartyRtcService(this, roomId, token, host,
                        new WatchPartyRtcService.Listener() {
                            @Override public void onState(String state) {
                                runOnUiThread(() -> {
                                    if (info != null) info.setText(state);
                                    if (watchPartyRequestButton != null && !host) {
                                        if (state.contains("Secure controller channel ready")) {
                                            watchPartyRequestButton.setEnabled(true);
                                            if (!watchPartyGuestControlGranted) watchPartyRequestButton.setText("REQUEST CONTROLLER");
                                        } else if (state.contains("Waiting for controller channel")) {
                                            watchPartyRequestButton.setEnabled(false);
                                        }
                                    }
                                    String normalizedState = state.toLowerCase(java.util.Locale.ROOT);
                                    if (normalizedState.contains("failed") || normalizedState.contains("error")
                                            || normalizedState.contains("disconnected")) {
                                        renderer.setVisibility(View.GONE);
                                        fallback.setVisibility(View.VISIBLE);
                                    }
                                    boolean controlTransportLost = state.contains("Viewer disconnected")
                                            || state.contains("Signaling disconnected")
                                            || state.contains("Waiting for controller channel")
                                            || state.contains("WebRTC connection disconnected")
                                            || state.contains("failed");
                                    if (host && controlTransportLost && watchPartyGuestControlGranted)
                                        revokeWatchPartyController(watchPartyRtc);
                                    if (!host && controlTransportLost) {
                                        watchPartyGuestControlGranted = false;
                                        watchPartyGuestButtons = 0;
                                        if (watchPartyGuestPadPanel != null) watchPartyGuestPadPanel.setVisibility(View.GONE);
                                        if (watchPartyRequestButton != null) watchPartyRequestButton.setEnabled(false);
                                    }
                                });
                            }
                            @Override public void onRemoteTrack(org.webrtc.VideoTrack track) {
                                runOnUiThread(() -> {
                                    renderer.setVisibility(View.VISIBLE);
                                    fallback.setVisibility(View.GONE);
                                    WatchPartyRtcService active = watchPartyRtc;
                                    if (active != null) active.renderTrack(track, renderer);
                                });
                            }
                            @Override public void onControlMessage(org.json.JSONObject message) {
                                runOnUiThread(() -> handleWatchPartyControlMessage(message, host, watchPartyRtc, info));
                            }
                        });
                runOnUiThread(() -> {
                    if (isFinishing()) { rtc.disconnect(); return; }
                    watchPartyRtc = rtc;
                    rtc.attachRenderer(renderer);
                    rtc.attachCurrentTrack(renderer);
                    info.setText("Watch Party signaling starting…");
                });
            } catch (Exception error) {
                runOnUiThread(() -> info.setText("WebRTC unavailable: " + error.getMessage()));
            }
        });
    }

    private void handleWatchPartyControlMessage(org.json.JSONObject message, boolean host,
                                                 WatchPartyRtcService rtc, TextView info) {
        String type = message.optString("type", "");
        if ("control_request".equals(type) && host && rtc != null && rtc.isControlChannelOpen()
                && !watchPartyGuestControlRequested && !watchPartyGuestControlGranted) {
            watchPartyGuestControlRequested = true;
            if (watchPartyControlStatus != null) watchPartyControlStatus.setText("Guest requested controller access.");
            new AlertDialog.Builder(this)
                    .setTitle("Guest controller request")
                    .setMessage("Approve the selected controller mode? Player 1 handoff transfers your seat. Player 2 co-op requires a confirmed second seat.")
                    .setPositiveButton("Approve selected mode", (d, w) -> {
                        boolean coop = watchPartyControllerModeSpinner != null
                                && watchPartyControllerModeSpinner.getSelectedItemPosition() == 1;
                        if (coop && !player2SeatReady) {
                            watchPartyGuestControlRequested = false;
                            org.json.JSONObject denied = new org.json.JSONObject();
                            try { denied.put("type", "control_denied"); } catch (Exception ignored) {}
                            rtc.sendControl(denied);
                            Toast.makeText(this, "Player 2 is not ready yet. Complete the PS5 seat and PIN prompt first.", Toast.LENGTH_LONG).show();
                        } else grantWatchPartyController(rtc, coop ? "coop" : "handoff");
                    })
                    .setNegativeButton("Deny", (d, w) -> {
                        watchPartyGuestControlRequested = false;
                        org.json.JSONObject denied = new org.json.JSONObject();
                        try { denied.put("type", "control_denied"); } catch (Exception ignored) {}
                        rtc.sendControl(denied);
                        if (watchPartyControlStatus != null) watchPartyControlStatus.setText("Controller request denied. Host controls remain active.");
                    })
                    .setOnCancelListener(d -> {
                        watchPartyGuestControlRequested = false;
                        org.json.JSONObject denied = new org.json.JSONObject();
                        try { denied.put("type", "control_denied"); } catch (Exception ignored) {}
                        rtc.sendControl(denied);
                    }).show();
        } else if ("control_granted".equals(type) && !host && rtc != null && rtc.isControlChannelOpen()) {
            watchPartyGuestControlGranted = true;
            watchPartyGuestButtons = 0;
            if (watchPartyControlStatus != null) watchPartyControlStatus.setText(
                    "Control granted • " + ("coop".equals(message.optString("mode")) ? "Player 2 co-op" : "Player 1 handoff"));
            if (watchPartyRequestButton != null) watchPartyRequestButton.setText("CONTROL GRANTED");
            if (watchPartyGuestPadPanel != null) watchPartyGuestPadPanel.setVisibility(View.VISIBLE);
        } else if ("control_denied".equals(type) && !host) {
            watchPartyGuestControlGranted = false;
            if (watchPartyControlStatus != null) watchPartyControlStatus.setText("The host declined. You can request again.");
            if (watchPartyRequestButton != null) {
                watchPartyRequestButton.setText("REQUEST CONTROLLER");
                watchPartyRequestButton.setEnabled(true);
            }
        } else if ("control_revoked".equals(type) && !host) {
            watchPartyGuestControlGranted = false;
            watchPartyGuestButtons = 0;
            if (watchPartyControlStatus != null) watchPartyControlStatus.setText("Control revoked. You are viewing only.");
            if (watchPartyRequestButton != null) {
                watchPartyRequestButton.setText("REQUEST CONTROLLER");
                watchPartyRequestButton.setEnabled(true);
            }
            if (watchPartyGuestPadPanel != null) watchPartyGuestPadPanel.setVisibility(View.GONE);
        } else if ("controller".equals(type) && host && watchPartyGuestControlGranted
                && rtc != null && rtc.isControlChannelOpen()) {
            int buttons = Math.max(0, message.optInt("buttons", 0));
            int l2 = Math.max(0, Math.min(255, message.optInt("l2", 0)));
            int r2 = Math.max(0, Math.min(255, message.optInt("r2", 0)));
            int lx = Math.max(-32768, Math.min(32767, message.optInt("leftX", 0)));
            int ly = Math.max(-32768, Math.min(32767, message.optInt("leftY", 0)));
            int rx = Math.max(-32768, Math.min(32767, message.optInt("rightX", 0)));
            int ry = Math.max(-32768, Math.min(32767, message.optInt("rightY", 0)));
            nativeSendControllerState(watchPartyControlSeat, buttons, lx, ly, rx, ry, l2, r2);
        }
    }

    private void grantWatchPartyController(WatchPartyRtcService rtc, String mode) {
        if (rtc == null || !rtc.isControlChannelOpen()) {
            watchPartyGuestControlRequested = false;
            if (watchPartyControlStatus != null) watchPartyControlStatus.setText("Guest disconnected before approval. Host controls remain active.");
            return;
        }
        watchPartyGuestControlRequested = false;
        watchPartyGuestControlGranted = true;
        watchPartyControlSeat = "coop".equals(mode) ? 1 : 0;
        nativeSendControllerState(watchPartyControlSeat, 0, 0, 0, 0, 0, 0, 0);
        org.json.JSONObject reply = new org.json.JSONObject();
        try { reply.put("type", "control_granted"); reply.put("mode", mode); } catch (Exception ignored) {}
        rtc.sendControl(reply);
        if (watchPartyControlStatus != null) watchPartyControlStatus.setText(
                "Guest has " + ("coop".equals(mode) ? "Player 2 co-op" : "Player 1 handoff") + " control.");
        if (watchPartyRevokeButton != null) watchPartyRevokeButton.setVisibility(View.VISIBLE);
    }

    private void revokeWatchPartyController(WatchPartyRtcService rtc) {
        boolean hadControl = watchPartyGuestControlGranted;
        int previousSeat = watchPartyControlSeat;
        watchPartyGuestControlGranted = false;
        watchPartyGuestControlRequested = false;
        if (hadControl) nativeSendControllerState(previousSeat, 0, 0, 0, 0, 0, 0, 0);
        watchPartyControlSeat = 0;
        if (rtc != null) {
            org.json.JSONObject reply = new org.json.JSONObject();
            try { reply.put("type", "control_revoked"); } catch (Exception ignored) {}
            rtc.sendControl(reply);
        }
        if (watchPartyControlStatus != null) watchPartyControlStatus.setText("Host controls active.");
        if (watchPartyRevokeButton != null) watchPartyRevokeButton.setVisibility(View.GONE);
    }

    private void sendWatchPartyGuestController(int buttons, int lx, int ly, int rx, int ry) {
        WatchPartyRtcService rtc = watchPartyRtc;
        if (rtc == null || watchPartyRtcHost || !watchPartyGuestControlGranted) return;
        org.json.JSONObject message = new org.json.JSONObject();
        try {
            message.put("type", "controller");
            message.put("buttons", buttons);
            message.put("l2", touchL2);
            message.put("r2", touchR2);
            message.put("leftX", lx); message.put("leftY", ly);
            message.put("rightX", rx); message.put("rightY", ry);
        } catch (Exception ignored) { return; }
        rtc.sendControl(message);
    }

    private void addWatchPartyPadButton(LinearLayout row, String label, int bit) {
        Button control = button(label);
        control.setTextSize(15);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(42), 1f);
        lp.setMargins(dp(3), dp(3), dp(3), dp(3));
        row.addView(control, lp);
        control.setOnTouchListener((v, event) -> {
            if (event.getAction() == MotionEvent.ACTION_DOWN) watchPartyGuestButtons |= bit;
            else if (event.getAction() == MotionEvent.ACTION_UP
                    || event.getAction() == MotionEvent.ACTION_CANCEL) watchPartyGuestButtons &= ~bit;
            else return true;
            sendWatchPartyGuestController(watchPartyGuestButtons, 0, 0, 0, 0);
            return true;
        });
    }

    private void showPlayerWatchParty() {
        // Full-screen iOS-style Watch Party lobby instead of the old compact alert dialog.
        Dialog dialog = new Dialog(this);
        LinearLayout page = column();
        page.setBackgroundColor(0xFF090E1C);
        page.setPadding(dp(20), dp(18), dp(20), dp(18));

        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setOrientation(LinearLayout.HORIZONTAL);
        TextView brand = text("NYXIAN WATCH PARTY", 13, 0xFF8FB4FF, true);
        brand.setLetterSpacing(0.12f);
        header.addView(brand, new LinearLayout.LayoutParams(0, dp(48), 1f));
        Button close = button("CLOSE");
        close.setOnClickListener(v -> dialog.dismiss());
        header.addView(close, new LinearLayout.LayoutParams(dp(84), dp(42)));
        page.addView(header);

        TextView headline = text("Play together.\nShare the session.", 29, Color.WHITE, true);
        headline.setPadding(0, dp(12), 0, dp(6));
        page.addView(headline);
        TextView subtitle = text("Create a secure invite, verify your guest, then connect them as Player 2 when the PS5 is ready.", 14, 0xFF9AA8C2, false);
        page.addView(subtitle, top(2));

        TextView info = text("Ready when Remote Play is connected.", 14, 0xFFE7EDFA, true);
        info.setPadding(dp(14), dp(14), dp(14), dp(14));
        info.setBackground(rounded(0xFF151F33, 0xFF293B5B, 14));
        page.addView(info, top(18));

        EditText reply = new EditText(this);
        reply.setHint("Paste guest reply text");
        reply.setMinLines(2);
        reply.setGravity(Gravity.TOP);
        reply.setTextColor(Color.WHITE);
        reply.setHintTextColor(0xFF8190AA);
        reply.setPadding(dp(14), dp(10), dp(14), dp(10));
        reply.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        page.addView(reply, top(16));

        EditText code = new EditText(this);
        code.setHint("4-digit verification code");
        code.setSingleLine(true);
        code.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        code.setTextColor(Color.WHITE);
        code.setHintTextColor(0xFF8190AA);
        code.setPadding(dp(14), dp(8), dp(14), dp(8));
        code.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        page.addView(code, top(10));

        EditText guest = new EditText(this);
        guest.setHint("Guest PSN Account ID (Player 2)");
        guest.setSingleLine(true);
        guest.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        guest.setTextColor(Color.WHITE);
        guest.setHintTextColor(0xFF8190AA);
        guest.setPadding(dp(14), dp(8), dp(14), dp(8));
        guest.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        page.addView(guest, top(10));

        Runnable startParty = () -> worker.execute(() -> {
            String result = nativeStartWatchParty();
            runOnUiThread(() -> info.setText(result));
        });
        Button start = button("START WATCH PARTY");
        start.setOnClickListener(v -> startParty.run());
        page.addView(start, top(16));

        Button invite = button("CREATE GUEST INVITE");
        invite.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeInviteWatchPartyGuest();
            String inviteText = nativeWatchPartyText();
            runOnUiThread(() -> info.setText(result + "\n\n" + inviteText));
        }));
        page.addView(invite, top(8));

        Button copy = button("COPY INVITE / CODE");
        copy.setOnClickListener(v -> worker.execute(() -> {
            String inviteText = nativeWatchPartyText();
            runOnUiThread(() -> {
                android.content.ClipboardManager cb = (android.content.ClipboardManager)getSystemService(Context.CLIPBOARD_SERVICE);
                cb.setPrimaryClip(android.content.ClipData.newPlainText("Nyxian Watch Party", inviteText));
                Toast.makeText(this, "Watch Party invite copied.", Toast.LENGTH_SHORT).show();
            });
        }));
        page.addView(copy, top(8));

        Button accept = button("ACCEPT GUEST REPLY");
        accept.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeAcceptWatchPartyReply(reply.getText().toString().trim());
            runOnUiThread(() -> info.setText(result));
        }));
        page.addView(accept, top(8));

        Button verify = button("VERIFY GUEST");
        verify.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeVerifyWatchPartyGuest(code.getText().toString().trim());
            runOnUiThread(() -> info.setText(result));
        }));
        page.addView(verify, top(8));

        Button seat = button("ASSIGN PLAYER 2 SEAT");
        seat.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeGiveWatchPartyGuestSeat(guest.getText().toString().trim());
            runOnUiThread(() -> info.setText(result));
        }));
        page.addView(seat, top(8));

        Button stop = button("END WATCH PARTY");
        stop.setOnClickListener(v -> worker.execute(() -> {
            String result = nativeStopWatchParty();
            runOnUiThread(() -> info.setText(result));
        }));
        page.addView(stop, top(8));

        // Cloud room/chat uses the same WatchUsParty API as the iOS client.
        TextView cloudHeading = text("CLOUD WATCH PARTY", 12, 0xFF8FB4FF, true);
        cloudHeading.setLetterSpacing(0.12f);
        page.addView(cloudHeading, top(22));
        TextView cloudNote = text("Create or join an invite-code room. Share a gameplay preview and live chat with iOS and Android guests.", 12, 0xFF9AA8C2, false);
        page.addView(cloudNote, top(7));

        EditText cloudCode = new EditText(this);
        cloudCode.setSingleLine(true);
        cloudCode.setHint("Watch Party invite code");
        cloudCode.setTextColor(Color.WHITE);
        cloudCode.setHintTextColor(0xFF8190AA);
        cloudCode.setPadding(dp(14), dp(8), dp(14), dp(8));
        cloudCode.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        page.addView(cloudCode, top(10));

        FrameLayout cloudVideoContainer = new FrameLayout(this);
        cloudVideoContainer.setBackground(rounded(0xFF05070C, 0xFF293B5B, 12));
        ImageView cloudVideoPreview = new ImageView(this);
        cloudVideoPreview.setScaleType(ImageView.ScaleType.FIT_CENTER);
        cloudVideoPreview.setContentDescription("JPEG fallback preview");
        cloudVideoContainer.addView(cloudVideoPreview, new FrameLayout.LayoutParams(-1, -1));
        org.webrtc.SurfaceViewRenderer rtcRenderer = new org.webrtc.SurfaceViewRenderer(this);
        rtcRenderer.setVisibility(View.GONE);
        cloudVideoContainer.addView(rtcRenderer, new FrameLayout.LayoutParams(-1, -1));
        LinearLayout.LayoutParams cloudVideoLp = new LinearLayout.LayoutParams(-1, dp(190));
        cloudVideoLp.topMargin = dp(12);
        page.addView(cloudVideoContainer, cloudVideoLp);
        Button cloudBroadcastToggle = button("STOP SHARING");
        cloudBroadcastToggle.setVisibility(View.GONE);
        cloudBroadcastToggle.setOnClickListener(v -> {
            if (!playerMode) {
                info.setText("Start Remote Play before broadcasting gameplay.");
                return;
            }
            if (cloudBroadcastEnabled) {
                stopCloudBroadcast();
                cloudBroadcastToggle.setText("START SHARING");
                info.setText("Gameplay sharing paused. Your Watch Party room and chat remain active.");
            } else {
                startCloudBroadcast();
                cloudBroadcastToggle.setText(cloudBroadcastEnabled ? "STOP SHARING" : "START SHARING");
                info.setText(cloudBroadcastEnabled ? "Gameplay sharing resumed." : "Start Remote Play before sharing gameplay.");
            }
        });
        page.addView(cloudBroadcastToggle, top(8));

        TextView cloudChatLog = text("Cloud chat is not connected.", 13, Color.WHITE, false);
        cloudChatLog.setPadding(dp(12), dp(12), dp(12), dp(12));
        ScrollView cloudChatScroll = new ScrollView(this);
        cloudChatScroll.setFillViewport(false);
        cloudChatScroll.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        cloudChatScroll.addView(cloudChatLog, new ScrollView.LayoutParams(-1, -2));
        page.addView(cloudChatScroll, new LinearLayout.LayoutParams(-1, dp(150)));

        EditText cloudMessage = new EditText(this);
        cloudMessage.setSingleLine(true);
        cloudMessage.setHint("Send a Watch Party message");
        cloudMessage.setTextColor(Color.WHITE);
        cloudMessage.setHintTextColor(0xFF8190AA);
        cloudMessage.setPadding(dp(14), dp(8), dp(14), dp(8));
        cloudMessage.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        page.addView(cloudMessage, top(8));

        Handler cloudHandler = new Handler(Looper.getMainLooper());
        int[] cloudFrameSequence = {0};
        Runnable[] cloudVideoPoll = new Runnable[1];
        cloudVideoPoll[0] = () -> {
            if (!dialog.isShowing() || WatchPartyCloudService.roomId(this).isEmpty()) return;
            if (WatchPartyCloudService.isHost(this)) {
                // The gameplay broadcast loop is the single host capture path.
                cloudHandler.postDelayed(cloudVideoPoll[0], 1000);
                return;
            }
            WatchPartyRtcService activeRtc = watchPartyRtc;
            if (activeRtc != null && activeRtc.isConnected()) {
                // Prefer the direct low-latency WebRTC stream; only poll the
                // cloud JPEG relay while direct ICE connectivity is unavailable.
                cloudHandler.postDelayed(cloudVideoPoll[0], 1500);
                return;
            }
            if (!cloudVideoPollBusy.compareAndSet(false, true)) {
                cloudHandler.postDelayed(cloudVideoPoll[0], 500);
                return;
            }
                cloudApiWorker.execute(() -> {
                    try {
                        WatchPartyCloudService.CloudFrame incoming =
                                WatchPartyCloudService.fetchFrame(this, cloudFrameSequence[0]);
                        if (incoming != null) {
                            cloudFrameSequence[0] = incoming.sequence;
                            runOnUiThread(() -> {
                                if (dialog.isShowing()) cloudVideoPreview.setImageBitmap(incoming.bitmap);
                                else incoming.bitmap.recycle();
                            });
                        }
                    } catch (Exception error) {
                        runOnUiThread(() -> {
                            if (dialog.isShowing()) cloudVideoPreview.setContentDescription("Video receive: " + error.getMessage());
                        });
                    } finally {
                        cloudVideoPollBusy.set(false);
                        if (dialog.isShowing()) cloudHandler.postDelayed(cloudVideoPoll[0], 500);
                    }
                });
        };
        Runnable[] cloudPoll = new Runnable[1];
        cloudPoll[0] = () -> {
            if (!dialog.isShowing() || WatchPartyCloudService.roomId(this).isEmpty()) return;
            if (!cloudChatPollBusy.compareAndSet(false, true)) {
                cloudHandler.postDelayed(cloudPoll[0], 500);
                return;
            }
            cloudApiWorker.execute(() -> {
                try {
                    org.json.JSONArray messages = WatchPartyCloudService.fetchChat(this);
                    StringBuilder transcript = new StringBuilder();
                    for (int i = Math.max(0, messages.length() - 30); i < messages.length(); i++) {
                        org.json.JSONObject item = messages.optJSONObject(i);
                        if (item == null) continue;
                        String username = item.optString("username", "Guest");
                        String message = item.optString("message", "");
                        if (!message.isEmpty()) {
                            if (transcript.length() > 0) transcript.append("\n");
                            transcript.append(username).append(": ").append(message);
                        }
                    }
                    String rendered = transcript.length() == 0 ? "No cloud messages yet." : transcript.toString();
                    runOnUiThread(() -> {
                        if (dialog.isShowing()) {
                            cloudChatLog.setText(rendered);
                            cloudChatScroll.post(() -> cloudChatScroll.fullScroll(View.FOCUS_DOWN));
                        }
                    });
                } catch (Exception error) {
                    runOnUiThread(() -> {
                        if (dialog.isShowing()) cloudChatLog.setText("Cloud chat: " + error.getMessage());
                    });
                } finally {
                    cloudChatPollBusy.set(false);
                    if (dialog.isShowing()) cloudHandler.postDelayed(cloudPoll[0], 2000);
                }
            });
        };

        LinearLayout player2SetupPanel = column();
        player2SetupPanel.setPadding(dp(12), dp(12), dp(12), dp(12));
        player2SetupPanel.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        TextView player2Heading = text("CONTROLLER MODE", 11, 0xFF8FB4FF, true);
        player2SetupPanel.addView(player2Heading);
        watchPartyControllerModeSpinner = new Spinner(this);
        ArrayAdapter<String> controllerModes = new ArrayAdapter<>(this,
                android.R.layout.simple_spinner_item,
                new String[]{"Pass Player 1", "2-Player Co-op"});
        controllerModes.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        watchPartyControllerModeSpinner.setAdapter(controllerModes);
        watchPartyControllerModeSpinner.setSelection(twoControllerMode ? 1 : 0);
        player2SetupPanel.addView(watchPartyControllerModeSpinner, top(8));
        watchPartyPlayer2AccountInput = new EditText(this);
        watchPartyPlayer2AccountInput.setSingleLine(true);
        watchPartyPlayer2AccountInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        watchPartyPlayer2AccountInput.setHint("Second PSN account ID");
        watchPartyPlayer2AccountInput.setTextColor(Color.WHITE);
        watchPartyPlayer2AccountInput.setHintTextColor(0xFF8190AA);
        watchPartyPlayer2AccountInput.setPadding(dp(12), dp(8), dp(12), dp(8));
        watchPartyPlayer2AccountInput.setBackground(rounded(0xFF0B1220, 0xFF293B5B, 10));
        player2SetupPanel.addView(watchPartyPlayer2AccountInput, top(8));
        Button addPlayer2 = button("ADD PLAYER 2 TO PS5");
        addPlayer2.setOnClickListener(v -> {
            String account = watchPartyPlayer2AccountInput.getText().toString().trim();
            if (account.isEmpty()) {
                watchPartyPlayer2Status.setText("Enter the second PSN account ID first.");
                return;
            }
            player2SeatReady = false;
            watchPartyPlayer2Status.setText("Requesting Player 2 seat from the PS5…");
            worker.execute(() -> {
                String result = nativeAddLocalPlayer(account);
                runOnUiThread(() -> {
                    watchPartyPlayer2Status.setText(result + " Waiting for PS5 confirmation…");
                    if (result.startsWith("Player 2 join requested.")) monitorPlayer2SeatReady();
                    else Toast.makeText(this, result, Toast.LENGTH_LONG).show();
                });
            });
        });
        player2SetupPanel.addView(addPlayer2, top(8));
        LinearLayout pinRow = new LinearLayout(this);
        pinRow.setGravity(Gravity.CENTER_VERTICAL);
        watchPartyPlayer2PinInput = new EditText(this);
        watchPartyPlayer2PinInput.setSingleLine(true);
        watchPartyPlayer2PinInput.setInputType(android.text.InputType.TYPE_CLASS_NUMBER
                | android.text.InputType.TYPE_NUMBER_VARIATION_PASSWORD);
        watchPartyPlayer2PinInput.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(4)});
        watchPartyPlayer2PinInput.setHint("PS5 profile PIN (4 digits)");
        watchPartyPlayer2PinInput.setTextColor(Color.WHITE);
        watchPartyPlayer2PinInput.setHintTextColor(0xFF8190AA);
        watchPartyPlayer2PinInput.setPadding(dp(12), dp(8), dp(12), dp(8));
        watchPartyPlayer2PinInput.setBackground(rounded(0xFF0B1220, 0xFF293B5B, 10));
        pinRow.addView(watchPartyPlayer2PinInput, new LinearLayout.LayoutParams(0, dp(48), 1f));
        Button submitPlayer2Pin = button("SUBMIT PIN");
        submitPlayer2Pin.setOnClickListener(v -> {
            String pin = watchPartyPlayer2PinInput.getText().toString().trim();
            worker.execute(() -> {
                String result = nativeEnterSeatPasscode(1, pin);
                runOnUiThread(() -> {
                    watchPartyPlayer2PinInput.setText("");
                    watchPartyPlayer2Status.setText(result);
                    monitorPlayer2SeatReady();
                });
            });
        });
        LinearLayout.LayoutParams pinButtonLp = new LinearLayout.LayoutParams(-2, dp(48));
        pinButtonLp.leftMargin = dp(8);
        pinRow.addView(submitPlayer2Pin, pinButtonLp);
        player2SetupPanel.addView(pinRow, top(8));
        watchPartyPlayer2Status = text(player2SeatReady
                ? "Player 2 is connected to the PS5."
                : "Player 2 is not ready. Add the second PSN account and complete the PS5 prompt.", 10, 0xFFFFC66D, false);
        player2SetupPanel.addView(watchPartyPlayer2Status, top(8));
        player2SetupPanel.setVisibility(!WatchPartyCloudService.roomId(this).isEmpty()
                && WatchPartyCloudService.isHost(this) ? View.VISIBLE : View.GONE);
        page.addView(player2SetupPanel, top(10));

        Button cloudCreate = button("CREATE CLOUD ROOM");
        cloudCreate.setOnClickListener(v -> cloudApiWorker.execute(() -> {
            try {
                org.json.JSONObject room = WatchPartyCloudService.createRoom(this);
                lastCloudOverlayMessageId = "";
                String codeText = room.optString("inviteCode", WatchPartyCloudService.inviteCode(this));
                runOnUiThread(() -> {
                    cloudCode.setText(codeText);
                    info.setText("Cloud room created. Invite code: " + codeText);
                    player2SetupPanel.setVisibility(View.VISIBLE);
                    cloudBroadcastToggle.setVisibility(View.VISIBLE);
                    cloudBroadcastToggle.setText(cloudBroadcastEnabled ? "STOP SHARING" : "START SHARING");
                    monitorPlayer2SeatReady();
                    cloudChatLog.setText("Cloud room connected. Loading chat…");
                    cloudHandler.removeCallbacks(cloudPoll[0]);
                    cloudHandler.post(cloudPoll[0]);
                    cloudFrameSequence[0] = 0;
                    startCloudRtc(WatchPartyCloudService.roomId(this), true, info, cloudVideoPreview, rtcRenderer);
                    if (playerMode) startCloudBroadcast();
                    cloudHandler.removeCallbacks(cloudVideoPoll[0]);
                    cloudHandler.post(cloudVideoPoll[0]);
                });
            } catch (Exception error) {
                runOnUiThread(() -> info.setText("Cloud room failed: " + error.getMessage()));
            }
        }));
        page.addView(cloudCreate, top(10));

        Button newInviteCode = button("NEW CODE");
        newInviteCode.setOnClickListener(v -> cloudApiWorker.execute(() -> {
            try {
                // createRoom leaves the previous room before issuing a fresh invite.
                org.json.JSONObject room = WatchPartyCloudService.createRoom(this);
                lastCloudOverlayMessageId = "";
                String codeText = room.optString("inviteCode", WatchPartyCloudService.inviteCode(this));
                runOnUiThread(() -> {
                    cloudCode.setText(codeText);
                    info.setText("Previous room left. New invite code: " + codeText);
                    player2SetupPanel.setVisibility(View.VISIBLE);
                    cloudChatLog.setText("New cloud room connected. Loading chat…");
                    cloudHandler.removeCallbacks(cloudPoll[0]);
                    cloudHandler.post(cloudPoll[0]);
                    cloudFrameSequence[0] = 0;
                    startCloudRtc(WatchPartyCloudService.roomId(this), true, info, cloudVideoPreview, rtcRenderer);
                    if (playerMode) startCloudBroadcast();
                    cloudHandler.removeCallbacks(cloudVideoPoll[0]);
                    cloudHandler.post(cloudVideoPoll[0]);
                });
            } catch (Exception error) {
                runOnUiThread(() -> info.setText("Could not create a new invite code: " + error.getMessage()));
            }
        }));
        page.addView(newInviteCode, top(8));

        Button copyCloudCode = button("COPY CLOUD INVITE CODE");
        copyCloudCode.setOnClickListener(v -> {
            String currentCode = WatchPartyCloudService.inviteCode(this);
            if (currentCode == null || currentCode.isEmpty()) {
                Toast.makeText(this, "Create or join a cloud room first.", Toast.LENGTH_SHORT).show();
                return;
            }
            android.content.ClipboardManager clipboard =
                    (android.content.ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            if (clipboard != null) {
                clipboard.setPrimaryClip(android.content.ClipData.newPlainText(
                        "Nyxian Cloud Watch Party", currentCode));
                Toast.makeText(this, "Cloud invite code copied.", Toast.LENGTH_SHORT).show();
            }
        });
        page.addView(copyCloudCode, top(8));

        Button cloudJoin = button("JOIN CLOUD ROOM");
        cloudJoin.setOnClickListener(v -> cloudApiWorker.execute(() -> {
            try {
                org.json.JSONObject room = WatchPartyCloudService.joinRoom(this, cloudCode.getText().toString());
                lastCloudOverlayMessageId = "";
                runOnUiThread(() -> {
                    info.setText("Joined cloud Watch Party.");
                    player2SetupPanel.setVisibility(View.GONE);
                    cloudBroadcastToggle.setVisibility(View.GONE);
                    cloudChatLog.setText("Connected. Loading chat…");
                    cloudHandler.removeCallbacks(cloudPoll[0]);
                    cloudHandler.post(cloudPoll[0]);
                    cloudFrameSequence[0] = 0;
                    startCloudRtc(WatchPartyCloudService.roomId(this), false, info, cloudVideoPreview, rtcRenderer);
                    cloudHandler.removeCallbacks(cloudVideoPoll[0]);
                    cloudHandler.post(cloudVideoPoll[0]);
                });
            } catch (Exception error) {
                runOnUiThread(() -> info.setText("Could not join cloud room: " + error.getMessage()));
            }
        }));
        page.addView(cloudJoin, top(8));

        watchPartyControlPanel = column();
        watchPartyControlPanel.setPadding(dp(12), dp(10), dp(12), dp(10));
        watchPartyControlPanel.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        watchPartyControlStatus = text("Join a room to enable controller options.", 11, 0xFFB8C8E5, false);
        watchPartyControlPanel.addView(watchPartyControlStatus);
        watchPartyRequestButton = button("REQUEST CONTROLLER");
        watchPartyRequestButton.setEnabled(false);
        watchPartyRequestButton.setOnClickListener(v -> {
            WatchPartyRtcService rtc = watchPartyRtc;
            if (rtc == null || watchPartyRtcHost || !watchPartyRequestButton.isEnabled()) return;
            org.json.JSONObject request = new org.json.JSONObject();
            try { request.put("type", "control_request"); } catch (Exception ignored) {}
            rtc.sendControl(request);
            watchPartyRequestButton.setText("REQUEST SENT");
            watchPartyRequestButton.setEnabled(false);
            watchPartyControlStatus.setText("Waiting for the host to approve controller access.");
        });
        watchPartyControlPanel.addView(watchPartyRequestButton, top(8));
        watchPartyRevokeButton = button("TAKE BACK CONTROLLER");
        watchPartyRevokeButton.setVisibility(View.GONE);
        watchPartyRevokeButton.setOnClickListener(v -> revokeWatchPartyController(watchPartyRtc));
        watchPartyControlPanel.addView(watchPartyRevokeButton, top(8));
        watchPartyGuestPadPanel = column();
        LinearLayout guestDpad = new LinearLayout(this);
        guestDpad.setOrientation(LinearLayout.HORIZONTAL);
        addWatchPartyPadButton(guestDpad, "↑", 1 << 6);
        addWatchPartyPadButton(guestDpad, "←", 1 << 4);
        addWatchPartyPadButton(guestDpad, "↓", 1 << 7);
        addWatchPartyPadButton(guestDpad, "→", 1 << 5);
        watchPartyGuestPadPanel.addView(guestDpad, top(5));
        LinearLayout guestFace = new LinearLayout(this);
        guestFace.setOrientation(LinearLayout.HORIZONTAL);
        addWatchPartyPadButton(guestFace, "□", 1 << 2);
        addWatchPartyPadButton(guestFace, "△", 1 << 3);
        addWatchPartyPadButton(guestFace, "○", 1 << 1);
        addWatchPartyPadButton(guestFace, "×", 1 << 0);
        watchPartyGuestPadPanel.addView(guestFace, top(2));
        watchPartyGuestPadPanel.setVisibility(View.GONE);
        watchPartyControlPanel.addView(watchPartyGuestPadPanel);
        watchPartyControlPanel.setVisibility(View.GONE);
        page.addView(watchPartyControlPanel, top(10));



        Button cloudSend = button("SEND CLOUD MESSAGE");
        cloudSend.setOnClickListener(v -> {
            String message = cloudMessage.getText().toString();
            cloudApiWorker.execute(() -> {
                try {
                    WatchPartyCloudService.sendChat(this, message);
                    runOnUiThread(() -> cloudMessage.setText(""));
                    cloudHandler.removeCallbacks(cloudPoll[0]);
                    cloudHandler.post(cloudPoll[0]);
                } catch (Exception error) {
                    runOnUiThread(() -> info.setText("Message not sent: " + error.getMessage()));
                }
            });
        });
        page.addView(cloudSend, top(8));

        Button cloudLeave = button("LEAVE CLOUD ROOM");
        cloudLeave.setOnClickListener(v -> {
            WatchPartyRtcService active = watchPartyRtc;
            if (active != null && watchPartyRtcHost) revokeWatchPartyController(active);
            cloudApiWorker.execute(() -> {
                try {
                    WatchPartyCloudService.leaveRoom(this);
                    WatchPartyRtcService rtc = watchPartyRtc;
                    watchPartyRtc = null;
                    if (rtc != null) rtc.disconnect();
                    watchPartyRtcHost = false;
                    cloudHandler.removeCallbacks(cloudPoll[0]);
                    cloudHandler.removeCallbacks(cloudVideoPoll[0]);
                    stopCloudBroadcast();
                    cloudOverlayHandler.removeCallbacks(cloudOverlayPoll);
                    runOnUiThread(() -> {
                        if (cloudOverlayButton != null) cloudOverlayButton.setVisibility(View.GONE);
                        if (watchPartyControlPanel != null) watchPartyControlPanel.setVisibility(View.GONE);
                        cloudChatLog.setText("Cloud room disconnected.");
                        info.setText("Left cloud Watch Party.");
                    });
                } catch (Exception error) {
                    runOnUiThread(() -> info.setText("Could not leave cloud room: " + error.getMessage()));
                }
            });
        });
        page.addView(cloudLeave, top(8));

        TextView footer = text("PRIVATE INVITE  •  CLOUD GAMEPLAY PREVIEW  •  PLAYER 2 SUPPORT", 10, 0xFF74839D, true);
        footer.setGravity(Gravity.CENTER);
        footer.setPadding(0, dp(18), 0, dp(8));
        page.addView(footer);

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setBackgroundColor(0xFF090E1C);
        scroll.addView(page);
        dialog.setContentView(scroll);
        dialog.setOnShowListener(d -> {
            if (dialog.getWindow() != null) {
                dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);
                dialog.getWindow().setLayout(
                        android.view.WindowManager.LayoutParams.MATCH_PARENT,
                        android.view.WindowManager.LayoutParams.MATCH_PARENT);
            }
        });
        dialog.setOnDismissListener(d -> {
            seatReadyPollGeneration++;
            if (seatReadyPoll != null) seatReadyHandler.removeCallbacks(seatReadyPoll);
            cloudHandler.removeCallbacks(cloudPoll[0]);
            WatchPartyRtcService activeRtc = watchPartyRtc;
            if (activeRtc != null) {
                activeRtc.detachRenderer(rtcRenderer);
                if (!WatchPartyCloudService.isHost(this)) {
                    watchPartyRtc = null;
                    activeRtc.disconnect();
                    watchPartyGuestControlGranted = false;
                    watchPartyGuestButtons = 0;
                }
            }
            try { rtcRenderer.release(); } catch (Exception ignored) {}
            cloudHandler.removeCallbacks(cloudVideoPoll[0]);
            if (playerMode && !WatchPartyCloudService.roomId(this).isEmpty()) {
                installCloudWatchPartyOverlay();
                if (cloudBroadcastEnabled) startCloudBroadcast();
            }
        });
        dialog.show();
        if (WatchPartyCloudService.isHost(this)) {
            player2SetupPanel.setVisibility(View.VISIBLE);
            cloudBroadcastToggle.setVisibility(View.VISIBLE);
            cloudBroadcastToggle.setText(cloudBroadcastEnabled ? "STOP SHARING" : "START SHARING");
            monitorPlayer2SeatReady();
        }
        WatchPartyRtcService activeRtc = watchPartyRtc;
        if (activeRtc != null) {
            activeRtc.attachRenderer(rtcRenderer);
            activeRtc.attachCurrentTrack(rtcRenderer);
            watchPartyControlPanel.setVisibility(View.VISIBLE);
            if (watchPartyRtcHost) {
                watchPartyRequestButton.setVisibility(View.GONE);
                watchPartyGuestPadPanel.setVisibility(View.GONE);
                watchPartyRevokeButton.setVisibility(watchPartyGuestControlGranted ? View.VISIBLE : View.GONE);
                watchPartyControlStatus.setText(watchPartyGuestControlGranted
                        ? "Guest currently has controller access." : "Host controls are active.");
            } else {
                watchPartyRequestButton.setVisibility(View.VISIBLE);
                watchPartyRequestButton.setEnabled(activeRtc.isControlChannelOpen() && !watchPartyGuestControlGranted);
                watchPartyRequestButton.setText(watchPartyGuestControlGranted ? "CONTROL GRANTED" : "REQUEST CONTROLLER");
                watchPartyGuestPadPanel.setVisibility(watchPartyGuestControlGranted ? View.VISIBLE : View.GONE);
                watchPartyControlStatus.setText(watchPartyGuestControlGranted
                        ? "Controller access is active." : "View only. Request controller access from the host.");
            }
        } else if (!WatchPartyCloudService.roomId(this).isEmpty()) {
            startCloudRtc(WatchPartyCloudService.roomId(this), WatchPartyCloudService.isHost(this),
                    info, cloudVideoPreview, rtcRenderer);
        }
        if (!WatchPartyCloudService.roomId(this).isEmpty()) { cloudHandler.post(cloudPoll[0]); cloudHandler.post(cloudVideoPoll[0]); }
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);
            dialog.getWindow().setLayout(
                    android.view.WindowManager.LayoutParams.MATCH_PARENT,
                    android.view.WindowManager.LayoutParams.MATCH_PARENT);
        }
    }

    private void startCloudBroadcast() {
        cloudBroadcastHandler.removeCallbacks(cloudBroadcastTick);
        cloudBroadcastSequence = 0;
        cloudRtcFrameCounter = 0;
        cloudBroadcastEnabled = playerMode && WatchPartyCloudService.isHost(this)
                && !WatchPartyCloudService.roomId(this).isEmpty();
        if (cloudBroadcastEnabled) cloudBroadcastHandler.post(cloudBroadcastTick);
    }

    private void stopCloudBroadcast() {
        cloudBroadcastEnabled = false;
        cloudBroadcastHandler.removeCallbacks(cloudBroadcastTick);
    }

    private void installCloudWatchPartyOverlay() {
        if (!playerMode || playerStage == null
                || WatchPartyCloudService.roomId(this).isEmpty()) return;
        if (cloudOverlayButton == null || cloudOverlayButton.getParent() != playerStage) {
            cloudOverlayButton = button("CHAT");
            cloudOverlayButton.setTextSize(10);
            cloudOverlayButton.setAllCaps(false);
            cloudOverlayButton.setBackground(rounded(0xDD17243A, 0xAAFFFFFF, 24));
            FrameLayout.LayoutParams buttonLp = new FrameLayout.LayoutParams(dp(58), dp(42), Gravity.TOP | Gravity.END);
            buttonLp.topMargin = dp(116);
            buttonLp.rightMargin = dp(14);
            playerStage.addView(cloudOverlayButton, buttonLp);
            cloudOverlayButton.setOnTouchListener(new View.OnTouchListener() {
                float downX, downY;
                int startLeft, startTop;
                boolean dragged;
                @Override public boolean onTouch(View view, MotionEvent event) {
                    FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) view.getLayoutParams();
                    if (event.getAction() == MotionEvent.ACTION_DOWN) {
                        downX = event.getRawX(); downY = event.getRawY();
                        startLeft = view.getLeft(); startTop = view.getTop(); dragged = false;
                        return true;
                    }
                    if (event.getAction() == MotionEvent.ACTION_MOVE) {
                        float dx = event.getRawX() - downX, dy = event.getRawY() - downY;
                        if (Math.abs(dx) + Math.abs(dy) > dp(8)) dragged = true;
                        if (dragged) {
                            lp.gravity = Gravity.TOP | Gravity.LEFT;
                            lp.leftMargin = Math.max(0, Math.min(playerStage.getWidth() - view.getWidth(), startLeft + (int) dx));
                            lp.topMargin = Math.max(0, Math.min(playerStage.getHeight() - view.getHeight(), startTop + (int) dy));
                            view.setLayoutParams(lp);
                        }
                        return true;
                    }
                    if (event.getAction() == MotionEvent.ACTION_UP) {
                        if (!dragged) showCloudWatchPartyChat();
                        return true;
                    }
                    return true;
                }
            });
            cloudOverlayToast = text("", 12, Color.WHITE, true);
            cloudOverlayToast.setPadding(dp(12), dp(9), dp(12), dp(9));
            cloudOverlayToast.setBackground(rounded(0xDD080D18, 0x66FFFFFF, 12));
            cloudOverlayToast.setMaxWidth(dp(280));
            cloudOverlayToast.setVisibility(View.GONE);
            FrameLayout.LayoutParams toastLp = new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.END);
            toastLp.topMargin = dp(164);
            toastLp.rightMargin = dp(14);
            playerStage.addView(cloudOverlayToast, toastLp);
        }
        String activeRoomId = WatchPartyCloudService.roomId(this);
        if (!activeRoomId.equals(cloudOverlayRoomId)) {
            cloudOverlayRoomId = activeRoomId;
            lastCloudOverlayMessageId = "";
            cloudOverlayPrimed = false;
        }
        cloudOverlayHandler.removeCallbacks(cloudOverlayPoll);
        cloudOverlayHandler.post(cloudOverlayPoll);
    }

    private void showCloudOverlayToast(String message) {
        if (cloudOverlayToast == null || !playerMode) return;
        String shortMessage = message.length() > 110 ? message.substring(0, 107) + "…" : message;
        cloudOverlayToast.setText(shortMessage);
        cloudOverlayToast.setVisibility(View.VISIBLE);
        cloudOverlayHandler.removeCallbacks(hideCloudOverlayToast);
        cloudOverlayHandler.postDelayed(hideCloudOverlayToast, 5000);
    }

    private final Runnable hideCloudOverlayToast = () -> {
        if (cloudOverlayToast != null) cloudOverlayToast.setVisibility(View.GONE);
    };

    private void showCloudWatchPartyChat() {
        LinearLayout panel = column();
        panel.setPadding(dp(12), dp(8), dp(12), dp(4));
        TextView history = text("Loading Watch Party chat…", 13, Color.WHITE, false);
        history.setPadding(dp(10), dp(10), dp(10), dp(10));
        history.setBackground(rounded(0xFF111A2B, 0xFF293B5B, 12));
        panel.addView(history);
        EditText message = new EditText(this);
        message.setSingleLine(true);
        message.setHint("Message the Watch Party");
        panel.addView(message, top(10));
        new AlertDialog.Builder(this).setTitle("Watch Party chat").setView(panel)
                .setPositiveButton("SEND", (dialog, which) -> {
                    String value = message.getText().toString();
                    worker.execute(() -> {
                        try { WatchPartyCloudService.sendChat(this, value); }
                        catch (Exception error) {
                            runOnUiThread(() -> Toast.makeText(this, "Chat send failed: " + error.getMessage(), Toast.LENGTH_SHORT).show());
                        }
                    });
                }).setNegativeButton("CLOSE", null).show();
        worker.execute(() -> {
            try {
                org.json.JSONArray messages = WatchPartyCloudService.fetchChat(this);
                StringBuilder transcript = new StringBuilder();
                for (int i = Math.max(0, messages.length() - 25); i < messages.length(); i++) {
                    org.json.JSONObject item = messages.optJSONObject(i);
                    if (item == null) continue;
                    if (transcript.length() > 0) transcript.append("\n");
                    transcript.append(item.optString("username", "Guest")).append(": ")
                            .append(item.optString("message", ""));
                }
                String result = transcript.length() == 0 ? "No messages yet." : transcript.toString();
                runOnUiThread(() -> history.setText(result));
            } catch (Exception error) {
                runOnUiThread(() -> history.setText("Chat unavailable: " + error.getMessage()));
            }
        });
    }

    private View createAnalogStick(String label, boolean left) {
        final int size = dp(70);
        FrameLayout pad = new FrameLayout(this);
        pad.setBackground(rounded(0x66000000, 0x66FFFFFF, 40));
        View knob = new View(this);
        knob.setBackground(rounded(0xCCFFFFFF, 0x66FFFFFF, 30));
        FrameLayout.LayoutParams knobLp = new FrameLayout.LayoutParams(dp(28), dp(28), Gravity.CENTER);
        pad.addView(knob, knobLp);
        TextView title = text(label, 10, 0xCCFFFFFF, true);
        title.setGravity(Gravity.CENTER);
        FrameLayout.LayoutParams titleLp = new FrameLayout.LayoutParams(-1, dp(16), Gravity.BOTTOM);
        titleLp.bottomMargin = dp(4);
        pad.addView(title, titleLp);
        pad.setOnTouchListener((v, event) -> {
            float cx = size / 2f, cy = size / 2f, radius = dp(18);
            if (event.getAction() == MotionEvent.ACTION_UP || event.getAction() == MotionEvent.ACTION_CANCEL) {
                FrameLayout.LayoutParams p = (FrameLayout.LayoutParams) knob.getLayoutParams();
                p.gravity = Gravity.CENTER; p.leftMargin = 0; p.topMargin = 0; knob.setLayoutParams(p);
                if (left) { leftX = 0; leftY = 0; } else { rightX = 0; rightY = 0; }
                sendTouchControllerState(); return true;
            }
            if (event.getAction() == MotionEvent.ACTION_DOWN || event.getAction() == MotionEvent.ACTION_MOVE) {
                float dx = event.getX() - cx, dy = event.getY() - cy;
                float distance = (float)Math.sqrt(dx * dx + dy * dy);
                float factor = distance > radius ? radius / distance : 1f;
                dx *= factor; dy *= factor;
                FrameLayout.LayoutParams p = (FrameLayout.LayoutParams) knob.getLayoutParams();
                p.gravity = Gravity.CENTER;
                p.leftMargin = (int)dx; p.topMargin = (int)dy; knob.setLayoutParams(p);
                int x = (int)(Math.max(-1f, Math.min(1f, dx / radius)) * 32767);
                int y = (int)(Math.max(-1f, Math.min(1f, -dy / radius)) * 32767);
                if (left) { leftX = x; leftY = y; } else { rightX = x; rightY = y; }
                sendTouchControllerState(); return true;
            }
            return true;
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(size, size);
        lp.bottomMargin = dp(4);
        pad.setLayoutParams(lp);
        return pad;
    }

    private void addTriggerTouch(LinearLayout row, String label, boolean left) {
        Button b = overlayButton(label, 0);
        b.setTextSize(10);
        b.setOnTouchListener((view, event) -> {
            int value = event.getAction() == MotionEvent.ACTION_UP || event.getAction() == MotionEvent.ACTION_CANCEL ? 0 : 255;
            if (left) touchL2 = value; else touchR2 = value;
            sendTouchControllerState();
            return true;
        });
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, dp(38), 1);
        p.setMargins(dp(3), dp(3), dp(3), dp(3));
        row.addView(b, p);
    }

    private Button overlayButton(String label, int bit) {
        Button b = button(label);
        b.setTextSize(13);
        b.setMinHeight(dp(34));
        b.setTextColor(Color.WHITE);
        b.setBackground(rounded(0x880A0D14, 0x55FFFFFF, 28));
        b.setOnTouchListener((view, event) -> {
            if (event.getAction() == android.view.MotionEvent.ACTION_DOWN) {
                controllerButtons |= bit; sendTouchControllerState(); return true;
            }
            if (event.getAction() == android.view.MotionEvent.ACTION_UP
                    || event.getAction() == android.view.MotionEvent.ACTION_CANCEL) {
                controllerButtons &= ~bit; sendTouchControllerState(); return true;
            }
            return true;
        });
        return b;
    }

    private void addOverlayTouch(LinearLayout row, String label, int bit) {
        Button b = overlayButton(label, bit);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, dp(42), 1);
        p.setMargins(dp(3), dp(3), dp(3), dp(3));
        row.addView(b, p);
    }

    private void startRemotePlayOnReadySurface() {
        if (!playerMode || streamSurface == null || activeStreamSurface == null || !activeStreamSurface.isValid()) {
            if (playerMode) playerStage.postDelayed(this::startRemotePlayOnReadySurface, 300);
            return;
        }
        Surface surface = activeStreamSurface;
        android.content.SharedPreferences prefs=getSharedPreferences("nyxian",MODE_PRIVATE);
        int height=prefs.getInt("resolution",1080), fps=prefs.getInt("fps",60), bitrateKbps=prefs.getInt("bitrate",10000);
        playerDisplayMode=prefs.getString("screen_mode","Native Aspect"); playerVisualFilter=prefs.getString("visual_filter","Original");
        playerStatsVisible=prefs.getBoolean("show_stats",true); twoControllerMode=prefs.getBoolean("two_controllers",false);
        boolean audioEnabled = prefs.getBoolean("audio_enabled", true);
        boolean reconnectAfterDrop = prefs.getBoolean("reconnect", true);
        int audioBufferMs = prefs.getInt("audio_buffer_ms", 20);
        worker.execute(() -> {
            String result = nativeStartRemotePlay(surface, height, fps, bitrateKbps,
                    "remote".equals(connectionMode), audioEnabled, reconnectAfterDrop, audioBufferMs);
            runOnUiThread(() -> {
                if (playerStatus != null) playerStatus.setText(result);
                if (status != null) status.setText(result);
                sessionHandler.removeCallbacks(sessionStatusPoll);
                sessionHandler.post(sessionStatusPoll);
            });
        });
    }

    private void leaveImmersivePlayer() {
        if (!playerMode) return;
        hudHandler.removeCallbacks(hidePlayerHud);
        controllerButtons = 0; leftX = leftY = rightX = rightY = 0; touchL2 = touchR2 = 0;
        nativeSendControllerState(0, 0, 0, 0, 0, 0, 0, 0);
        player2SeatReady = false;
        player2Prompted = false;
        nextGamepadSeat = 0;
        gamepadSeats.clear();
        playerMode = false;
        sessionHandler.removeCallbacks(sessionStatusPoll);
        getWindow().getDecorView().setSystemUiVisibility(0);
        if (streamSurface.getParent() instanceof ViewGroup) {
            ((ViewGroup) streamSurface.getParent()).removeView(streamSurface);
        }
        // Keep the TextureView detached on the home screen. It is reattached
        // only when the next Remote Play session enters full-screen mode.
        setContentView(homeView);
        playerStage = null;
        playerStatus = null;
    }

    private void stopRemotePlay() {
        if (status != null) status.setText("Disconnecting…");
        if (playerStatus != null) playerStatus.setText("Disconnecting…");
        worker.execute(() -> {
            String result = nativeStopRemotePlay();
            runOnUiThread(() -> {
                if (status != null) status.setText(result);
                leaveImmersivePlayer();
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
                    if (current != null && !current.isEmpty()) { status.setText(current); if (playerStatus != null) playerStatus.setText(current);
                        if (twoControllerMode && !player2Prompted && current.contains("Remote Play connected.")) {
                            player2Prompted = true;
                            promptForPlayer2Account();
                        }
 }
                    if (!current.contains("disconnected") && !current.contains("ended"))
                        sessionHandler.postDelayed(this, 1000);
                });
            });
        }
    };

    private void pairConsole() {
        if (!requireNativeRuntime()) return;
        String host = savedIp.trim();
        String pin = pairingPinInput == null ? "" : pairingPinInput.getText().toString().trim();
        if (host.isEmpty()) { Toast.makeText(this, "Enter or discover your PS5 IP first.", Toast.LENGTH_LONG).show(); return; }
        if (!pin.matches("[0-9]{8}")) { Toast.makeText(this, "Enter the 8-digit PS5 pairing code.", Toast.LENGTH_LONG).show(); return; }
        status.setText("Registering this device with your PS5…");
        psnWorker.execute(() -> {
            String result = nativePairAtHome(host, pin);
            runOnUiThread(() -> {
                status.setText(result);
                boolean success = result != null && (result.toLowerCase().contains("success")
                        || result.toLowerCase().contains("paired")
                        || result.toLowerCase().contains("registered"));
                if (success) {
                    connectionMode = "local";
                    getSharedPreferences("nyxian", MODE_PRIVATE).edit()
                            .putBoolean("paired", true)
                            .putString("connection_mode", "local")
                            .apply();
                }
                refreshConsole();
            });
        });
    }

    private void startPsnQrSignIn() {
        if (qrSignInInProgress) {
            Toast.makeText(this, "PlayStation sign-in is already running.", Toast.LENGTH_SHORT).show();
            return;
        }
        if (!nativeReady) {
            ensureNativeRuntime(this::startPsnQrSignIn);
            return;
        }
        qrImage = new ImageView(this);
        qrImage.setAdjustViewBounds(true);
        qrImage.setScaleType(ImageView.ScaleType.FIT_CENTER);
        qrImage.setBackgroundColor(Color.WHITE);
        qrImage.setPadding(dp(10), dp(10), dp(10), dp(10));
        qrImage.setVisibility(View.GONE);
        qrDetails = text("Preparing secure PlayStation sign-in…", 14, Color.WHITE, false);
        qrOpenButton = button("Open PlayStation approval");
        qrOpenButton.setVisibility(View.GONE);
        LinearLayout content = column();
        content.setPadding(dp(18), dp(8), dp(18), dp(8));
        content.addView(qrImage, new LinearLayout.LayoutParams(-1, dp(230)));
        content.addView(qrDetails, top(10));
        content.addView(qrOpenButton, top(10));
        qrDialog = new AlertDialog.Builder(this).setTitle("Pair PlayStation with PSN")
                .setView(content).setNegativeButton("Cancel", (d, w) -> d.dismiss()).create();
        qrDialog.setOnDismissListener(d -> {
            if (qrSignInInProgress) {
                nativeCancelSignInQr();
                qrSignInInProgress = false;
            }
            qrImage = null;
            qrDetails = null;
            qrOpenButton = null;
        });
        qrDialog.show();
        status.setText("Starting PlayStation Network sign-in and console pairing…");
        qrSignInInProgress = true;
        String rememberedConsoleId = getSharedPreferences("nyxian", MODE_PRIVATE)
                .getString("psn_console_id", "");
        boolean rememberedSelected = rememberedConsoleId.matches("(?i)[0-9a-f]{32}")
                && nativeSelectPsnConsole(rememberedConsoleId);
        if (!rememberedSelected) {
            nativeSelectPsnConsole("");
            getSharedPreferences("nyxian", MODE_PRIVATE).edit().remove("psn_console_id").apply();
        }
        psnWorker.execute(() -> {
            String result = nativeSignInWithQr(UUID.randomUUID().toString());
            runOnUiThread(() -> {
                qrSignInInProgress = false;
                boolean success = result != null
                        && result.toLowerCase(java.util.Locale.ROOT).contains("successfully paired");
                if (success) {
                    // QR registration is explicitly PSN internet pairing. Keep
                    // the saved local IP for later, but start Remote Play via
                    // the internet even when a local discovery address exists.
                    connectionMode = "remote";
                    getSharedPreferences("nyxian", MODE_PRIVATE).edit()
                            .putBoolean("paired", true)
                            .putString("connection_mode", "remote")
                            .apply();
                    refreshConsole();
                }
                status.setText(result == null ? "PlayStation pairing returned no result." : result);
                if (qrDetails != null && qrDialog != null && qrDialog.isShowing()) {
                    qrDetails.setText(qrDetails.getText() + "\n\n" + result);
                }
            });
        });
    }

    private boolean isAllowedPlayStationHost(String value) {
        if (value == null) return false;
        String host = value.toLowerCase(java.util.Locale.ROOT);
        return host.equals("playstation.com") || host.endsWith(".playstation.com")
                || host.equals("sonyentertainmentnetwork.com")
                || host.endsWith(".sonyentertainmentnetwork.com")
                || host.equals("sony.com") || host.endsWith(".sony.com")
                || host.equals("sony.net") || host.endsWith(".sony.net");
    }

    private void openPlayStationApproval(String approvalUrl) {
        try {
            Uri uri = Uri.parse(approvalUrl == null ? "" : approvalUrl.trim());
            if (!"https".equalsIgnoreCase(uri.getScheme()) || !isAllowedPlayStationHost(uri.getHost())) {
                Toast.makeText(this, "PlayStation returned an invalid approval link.", Toast.LENGTH_LONG).show();
                return;
            }
            if (approvalBrowserDialog != null && approvalBrowserDialog.isShowing()) {
                approvalBrowserDialog.dismiss();
            }

            Dialog dialog = new Dialog(this);
            approvalBrowserDialog = dialog;
            LinearLayout page = column();
            page.setBackgroundColor(BG);

            LinearLayout header = new LinearLayout(this);
            header.setGravity(Gravity.CENTER_VERTICAL);
            header.setPadding(dp(16), dp(12), dp(12), dp(12));
            TextView heading = text("PLAYSTATION SIGN-IN", 14, Color.WHITE, true);
            heading.setLetterSpacing(0.08f);
            header.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
            Button close = button("X");
            close.setTextSize(17);
            close.setMinWidth(dp(44));
            close.setMinimumWidth(dp(44));
            close.setMinHeight(dp(42));
            close.setContentDescription("Close PlayStation browser");
            close.setBackground(rounded(0x22FFFFFF, 0x33FFFFFF, 22));
            header.addView(close);
            page.addView(header);

            WebView webView = new WebView(this);
            approvalWebView = webView;
            WebSettings settings = webView.getSettings();
            settings.setJavaScriptEnabled(true);
            settings.setDomStorageEnabled(true);
            settings.setDatabaseEnabled(true);
            settings.setLoadsImagesAutomatically(true);
            settings.setJavaScriptCanOpenWindowsAutomatically(false);
            settings.setSupportMultipleWindows(false);
            settings.setAllowFileAccess(false);
            settings.setAllowContentAccess(false);
            settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
            CookieManager cookies = CookieManager.getInstance();
            cookies.setAcceptCookie(true);
            cookies.setAcceptThirdPartyCookies(webView, true);
            webView.setWebChromeClient(new WebChromeClient());
            webView.setWebViewClient(new WebViewClient() {
                @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                    Uri target = request.getUrl();
                    return !"https".equalsIgnoreCase(target.getScheme())
                            || !isAllowedPlayStationHost(target.getHost());
                }
                @Override public boolean shouldOverrideUrlLoading(WebView view, String url) {
                    Uri target = Uri.parse(url == null ? "" : url);
                    return !"https".equalsIgnoreCase(target.getScheme())
                            || !isAllowedPlayStationHost(target.getHost());
                }
            });
            page.addView(webView, new LinearLayout.LayoutParams(-1, 0, 1));

            close.setOnClickListener(v -> dialog.dismiss());
            dialog.setOnDismissListener(d -> {
                if (approvalWebView == webView) approvalWebView = null;
                try { webView.stopLoading(); webView.loadUrl("about:blank"); webView.destroy(); }
                catch (Exception ignored) {}
                if (approvalBrowserDialog == dialog) approvalBrowserDialog = null;
            });
            dialog.setContentView(page);
            dialog.show();
            if (dialog.getWindow() != null) {
                dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);
                dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
            }
            webView.loadUrl(uri.toString());
        } catch (Exception error) {
            Toast.makeText(this, "Could not open the PlayStation sign-in page inside Nyxian.", Toast.LENGTH_LONG).show();
        }
    }

    public void onQrState(int step, String approvalUrl, String userCode) {
        runOnUiThread(() -> {
            if (isFinishing() || qrDetails == null || qrDialog == null || !qrDialog.isShowing()) return;
            if (step == 0) {
                qrDetails.setText("Preparing secure PlayStation sign-in…");
            } else if (step == 1) {
                if (approvalUrl == null || approvalUrl.trim().isEmpty()) {
                    qrDetails.setText("PlayStation did not return an approval URL.");
                    return;
                }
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
                    qrImage.setVisibility(View.VISIBLE);
                    qrOpenButton.setVisibility(View.VISIBLE);
                    qrOpenButton.setOnClickListener(v -> openPlayStationApproval(approvalUrl));
                    qrDetails.setText("PlayStation sign-in opened inside Nyxian. Complete approval here, or close the browser with X to use the QR code on another device.\n\nApproval code: "
                            + userCode + "\n\nWaiting for approval…");
                    openPlayStationApproval(approvalUrl);
                    status.setText("Waiting for PlayStation approval.");
                } catch (WriterException error) {
                    qrDetails.setText("Could not render the QR code. Use the approval button below.\n\n" + approvalUrl
                            + "\n\nCode: " + userCode);
                    qrOpenButton.setVisibility(View.VISIBLE);
                    qrOpenButton.setOnClickListener(v -> openPlayStationApproval(approvalUrl));
                }
            } else if (step == 2) {
                qrDetails.setText("Approved. Completing PlayStation sign-in…");
                status.setText("PlayStation approved. Signing in…");
            } else if (step == 3) {
                qrDetails.setText("Signed in. Checking your registered PS5 consoles…");
                status.setText("PlayStation account signed in. Finding your PS5…");
            } else if (step == 4) {
                qrDetails.setText(userCode == null || userCode.isEmpty()
                        ? "PlayStation sign-in or console pairing failed. See the detailed result below."
                        : userCode);
            } else if (step == 5) {
                qrDetails.setText("Signed in. Checking PS5 consoles registered to this account…");
            } else if (step == 6) {
                qrDetails.setText("PS5 found. Pairing securely through PlayStation Network…");
                status.setText("Pairing with your PS5 through PlayStation Network…");
            } else if (step == 7) {
                qrDetails.setText("PlayStation Network pairing completed successfully.");
                getSharedPreferences("nyxian", MODE_PRIVATE).edit().putBoolean("paired", true)
                        .putString("connection_mode", savedIp.isEmpty() ? "remote" : connectionMode).apply();
                if (savedIp.isEmpty()) connectionMode = "remote";
                refreshConsole();
            } else if (step >= 8 && step <= 13) {
                String progress = userCode == null || userCode.isEmpty()
                        ? "Registering your Android device with the PS5…"
                        : userCode;
                qrDetails.setText(progress);
                status.setText(progress);
            }
        });
    }

    private String field(String data, String key) {
        for (String line : data.split("\n")) if (line.startsWith(key + "=")) return line.substring(key.length() + 1);
        return "";
    }
    private void saveConsole(String ip, String name) {
        if (!isValidIpv4(ip)) {
            Toast.makeText(this, "Enter a valid IPv4 address with each octet between 0 and 255.", Toast.LENGTH_SHORT).show(); return;
        }
        savedIp = ip; savedName = name;
        android.content.SharedPreferences preferences = getSharedPreferences("nyxian", MODE_PRIVATE);
        // Saving or discovering a local address must not erase an existing PSN
        // pairing. The native engine is authoritative once it has initialized.
        boolean paired = preferences.getBoolean("paired", false);
        if (nativeReady) {
            try { paired = nativeHasPairedConsole(); } catch (Throwable ignored) {}
        }
        preferences.edit().putString("ip", ip).putString("name", name)
                .putBoolean("paired", paired).apply();
        View focused = getCurrentFocus();
        if (focused != null) ((InputMethodManager)getSystemService(Context.INPUT_METHOD_SERVICE)).hideSoftInputFromWindow(focused.getWindowToken(), 0);
        refreshConsole();
        status.setText(paired
                ? "Console address saved. Your PlayStation Network pairing is preserved."
                : "Console saved. Sign in to PSN, pair this PS5, then start Remote Play.");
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
        int seat = (!twoControllerMode || !player2SeatReady || nextGamepadSeat == 0) ? 0 : 1;
        if (twoControllerMode && player2SeatReady && nextGamepadSeat < 2) nextGamepadSeat++;
        gamepadSeats.put(deviceId, seat);
        return seat;
    }

    private void promptForPlayer2Account() {
        final EditText accountId = new EditText(this);
        accountId.setSingleLine(true);
        accountId.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        accountId.setHint("Player 2 PSN Account ID");
        accountId.setPadding(dp(14), dp(12), dp(14), dp(12));
        new AlertDialog.Builder(this)
                .setTitle("Add Player 2")
                .setMessage("Enter the second player's numeric PSN Account ID. The PS5 may request that profile's four-digit console passcode.")
                .setView(accountId)
                .setNegativeButton("NOT NOW", (dialog, which) -> {
                    if (playerStatus != null) playerStatus.setText("Remote Play connected. Player 2 has not been added.");
                })
                .setPositiveButton("ADD PLAYER", (dialog, which) -> {
                    String id = accountId.getText().toString().trim();
                    worker.execute(() -> {
                        String result = nativeAddLocalPlayer(id);
                        runOnUiThread(() -> {
                            player2SeatReady = false;
                            if (playerStatus != null) playerStatus.setText(result + " Waiting for the PS5 to accept Player 2…");
                            if (status != null) status.setText(result + " Waiting for Player 2 seat readiness…");
                            if (result.startsWith("Player 2 join requested.")) {
                                nextGamepadSeat = 0;
                                gamepadSeats.clear();
                                monitorPlayer2SeatReady();
                            } else Toast.makeText(this, result, Toast.LENGTH_LONG).show();
                        });
                    });
                })
                .show();
    }

    private void monitorPlayer2SeatReady() {
        if (seatReadyPoll != null) seatReadyHandler.removeCallbacks(seatReadyPoll);
        final int generation = ++seatReadyPollGeneration;
        seatReadyPoll = new Runnable() {
            @Override public void run() {
                if (generation != seatReadyPollGeneration || isFinishing() || isDestroyed()) return;
                worker.execute(() -> {
                    boolean ready = nativeIsPlayerSeatReady(1);
                    runOnUiThread(() -> {
                        if (generation != seatReadyPollGeneration || isFinishing() || isDestroyed()) return;
                        player2SeatReady = ready;
                        String message = ready
                                ? "Player 2 is connected to the PS5. Co-op control can now be approved."
                                : "Waiting for Player 2 to finish joining on the PS5. Enter the 4-digit profile PIN below if prompted.";
                        if (watchPartyPlayer2Status != null && watchPartyPlayer2Status.isShown())
                            watchPartyPlayer2Status.setText(message);
                        else if (playerStatus != null)
                            playerStatus.setText(message);
                        boolean visible = (watchPartyPlayer2Status != null && watchPartyPlayer2Status.isShown())
                                || (playerStatus != null && playerStatus.isShown());
                        if (!ready && visible && generation == seatReadyPollGeneration)
                            seatReadyHandler.postDelayed(this, 1000);
                    });
                });
            }
        };
        seatReadyHandler.post(seatReadyPoll);
    }


    private void sendGamepadState(int deviceId) {
        int seat = seatForDevice(deviceId);
        int buttons = gamepadButtons.getOrDefault(deviceId, 0);
        int[] axes = gamepadAxes.getOrDefault(deviceId, new int[4]);
        if (watchPartyRtc != null && watchPartyRtcHost
                && watchPartyGuestControlGranted && seat == watchPartyControlSeat) return;
        if (watchPartyRtc != null && !watchPartyRtcHost) {
            sendWatchPartyGuestController(buttons, axes[0], axes[1], axes[2], axes[3]);
            return;
        }
        nativeSendControllerState(seat, buttons, axes[0], axes[1], axes[2], axes[3], 0, 0);
    }

    private void sendTouchControllerState() {
        if (watchPartyRtc != null && watchPartyRtcHost
                && watchPartyGuestControlGranted && watchPartyControlSeat == 0) return;
        if (watchPartyRtc != null && !watchPartyRtcHost) {
            sendWatchPartyGuestController(controllerButtons, leftX, leftY, rightX, rightY);
            return;
        }
        nativeSendControllerState(0, controllerButtons, leftX, leftY, rightX, rightY, touchL2, touchR2);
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

    @Override protected void onDestroy() {
        if (qrSignInInProgress && nativeReady) nativeCancelSignInQr();
        if (seatReadyPoll != null) seatReadyHandler.removeCallbacks(seatReadyPoll);
        chatHandler.removeCallbacks(chatPoll);
        sessionHandler.removeCallbacks(sessionStatusPoll);
        cloudOverlayHandler.removeCallbacks(cloudOverlayPoll);
        cloudOverlayHandler.removeCallbacks(hideCloudOverlayToast);
        cloudBroadcastHandler.removeCallbacks(cloudBroadcastTick);
        WatchPartyRtcService rtc = watchPartyRtc;
        if (rtc != null && watchPartyRtcHost) revokeWatchPartyController(rtc);
        watchPartyRtc = null;
        if (rtc != null) rtc.disconnect();
        if (nativeReady) {
            try { nativeStopRemotePlay(); } catch (Throwable ignored) {}
            try { nativeStopDecoder(); } catch (Throwable ignored) {}
            try { nativeReleaseSurface(); } catch (Throwable ignored) {}
        }
        super.onDestroy();
        cloudFrameWorker.shutdownNow();
        cloudRelayWorker.shutdownNow();
        cloudApiWorker.shutdownNow();
        psnWorker.shutdownNow();
        worker.shutdownNow();
    }
}
