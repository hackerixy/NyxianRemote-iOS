package com.hackerixy.nyxianremote;

import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.BitmapFactory;
import android.util.Base64;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/** Cloud room and chat client shared with the iOS WatchUsParty service. */
final class WatchPartyCloudService {
    private static final String API = "https://watchusparty-api.onrender.com";
    private static final String PREFS = "nyxian_watch_party";
    private static final String TOKEN_KEY = "watchparty_access_token";
    private static final String ROOM_KEY = "room_id";
    private static final String CODE_KEY = "invite_code";
    private static final String GUEST_KEY = "watchparty_guest_key";
    private static final String USER_KEY = "watchparty_guest_username";
    private static volatile boolean authValidated = false;
    private static final Object AUTH_LOCK = new Object();

    private static final class UnauthorizedException extends Exception {
        UnauthorizedException(String message) { super(message); }
    }

    private WatchPartyCloudService() {}

    static JSONObject createRoom(Context context) throws Exception {
        String oldRoom = prefs(context).getString(ROOM_KEY, null);
        if (oldRoom != null) {
            try { leaveRoom(context); }
            catch (Exception ignored) {
                // A stale room must never block creation of a fresh invite.
                prefs(context).edit().remove(ROOM_KEY).remove(CODE_KEY).remove("is_host").apply();
            }
        }
        JSONObject body = new JSONObject();
        body.put("name", "Nyxian Remote Play");
        body.put("visibility", "PRIVATE");
        JSONObject result = request(context, "POST", "/parties", body, true);
        String id = result.optString("id", "");
        String code = result.optString("inviteCode", "");
        if (id.isEmpty() || code.isEmpty()) throw new Exception("Watch Party server did not return a room code.");
        prefs(context).edit().putString(ROOM_KEY, id).putString(CODE_KEY, code)
                .putBoolean("is_host", true).apply();
        return result;
    }

    static JSONObject joinRoom(Context context, String rawCode) throws Exception {
        String code = rawCode == null ? "" : rawCode.trim().toUpperCase(java.util.Locale.US);
        if (code.isEmpty()) throw new Exception("Enter a Watch Party invite code.");
        JSONObject body = new JSONObject();
        body.put("inviteCode", code);
        JSONObject result = request(context, "POST", "/parties/" +
                java.net.URLEncoder.encode(code, "UTF-8") + "/join", body, true);
        String id = result.optString("id", "");
        if (id.isEmpty()) throw new Exception("Could not join that Watch Party.");
        prefs(context).edit().putString(ROOM_KEY, id).putString(CODE_KEY, code)
                .putBoolean("is_host", false).apply();
        return result;
    }

    static JSONArray fetchChat(Context context) throws Exception {
        String id = roomId(context);
        if (id.isEmpty()) throw new Exception("Create or join a cloud room first.");
        return requestArray(context, "GET", "/parties/" + id + "/chat", null);
    }

    static final class CloudFrame {
        final Bitmap bitmap;
        final int sequence;
        CloudFrame(Bitmap bitmap, int sequence) {
            this.bitmap = bitmap;
            this.sequence = sequence;
        }
    }

    static void publishFrame(Context context, Bitmap bitmap, int sequence) throws Exception {
        String id = roomId(context);
        if (id.isEmpty() || bitmap == null) throw new Exception("No active cloud room or video frame.");
        // Match the iOS relay dimensions and preserve aspect ratio. Sending the
        // full-resolution SurfaceView bitmap often exceeded the server 70 KB
        // payload limit, which silently disabled remote/NAT fallback on Android.
        Bitmap relay = Bitmap.createBitmap(480, 270, Bitmap.Config.ARGB_8888);
        try {
            Canvas canvas = new Canvas(relay);
            canvas.drawColor(android.graphics.Color.BLACK);
            float scale = Math.min(480f / bitmap.getWidth(), 270f / bitmap.getHeight());
            float width = bitmap.getWidth() * scale;
            float height = bitmap.getHeight() * scale;
            float left = (480f - width) / 2f;
            float top = (270f - height) / 2f;
            Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
            canvas.drawBitmap(bitmap, null, new RectF(left, top, left + width, top + height), paint);
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            relay.compress(Bitmap.CompressFormat.JPEG, 34, output);
            byte[] jpeg = output.toByteArray();
            if (jpeg.length > 70000) {
                output.reset();
                relay.compress(Bitmap.CompressFormat.JPEG, 16, output);
                jpeg = output.toByteArray();
            }
            if (jpeg.length > 70000)
                throw new Exception("Watch Party frame exceeds the 70 KB limit after 480×270 compression.");
            JSONObject body = new JSONObject();
            body.put("jpegBase64", Base64.encodeToString(jpeg, Base64.NO_WRAP));
            body.put("sequence", sequence);
            request(context, "POST", "/parties/" + id + "/frame", body, true);
        } finally {
            relay.recycle();
        }
    }

    static CloudFrame fetchFrame(Context context, int afterSequence) throws Exception {
        String id = roomId(context);
        if (id.isEmpty()) return null;
        byte[] response = execute(context, "GET",
                "/parties/" + id + "/frame?after=" + Math.max(0, afterSequence), null, true);
        JSONObject json = new JSONObject(new String(response, StandardCharsets.UTF_8));
        String encoded = json.optString("jpegBase64", "");
        int sequence = json.optInt("sequence", afterSequence);
        if (encoded.isEmpty() || sequence <= afterSequence) return null;
        byte[] jpeg = Base64.decode(encoded, Base64.DEFAULT);
        Bitmap bitmap = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.length);
        return bitmap == null ? null : new CloudFrame(bitmap, sequence);
    }

    static boolean isHost(Context context) {
        return prefs(context).getBoolean("is_host", false);
    }

    static void sendChat(Context context, String message) throws Exception {
        String id = roomId(context);
        String text = message == null ? "" : message.trim();
        if (id.isEmpty()) throw new Exception("Create or join a cloud room first.");
        if (text.isEmpty()) throw new Exception("Enter a message.");
        if (text.length() > 512) throw new Exception("Messages are limited to 512 characters.");
        JSONObject body = new JSONObject();
        body.put("message", text);
        request(context, "POST", "/parties/" + id + "/chat", body, true);
    }

    static void leaveRoom(Context context) throws Exception {
        String id = roomId(context);
        try {
            if (!id.isEmpty()) request(context, "DELETE", "/parties/" + id + "/leave", null, true);
        } finally {
            // Clear local state even if the remote room expired or the server is offline.
            prefs(context).edit().remove(ROOM_KEY).remove(CODE_KEY).remove("is_host").apply();
        }
    }

    static String roomId(Context context) {
        return prefs(context).getString(ROOM_KEY, "");
    }

    static String inviteCode(Context context) {
        return prefs(context).getString(CODE_KEY, "");
    }

    private static JSONObject request(Context context, String method, String path,
                                      JSONObject body, boolean auth) throws Exception {
        byte[] bytes = execute(context, method, path, body, auth);
        return bytes.length == 0 ? new JSONObject() :
                new JSONObject(new String(bytes, StandardCharsets.UTF_8));
    }

    private static JSONArray requestArray(Context context, String method, String path,
                                          JSONObject body) throws Exception {
        byte[] bytes = execute(context, method, path, body, true);
        return new JSONArray(new String(bytes, StandardCharsets.UTF_8));
    }

    private static byte[] execute(Context context, String method, String path,
                                  JSONObject body, boolean auth) throws Exception {
        if (auth) ensureAuth(context);
        try {
            return executeOnce(context, method, path, body, auth);
        } catch (UnauthorizedException expired) {
            if (!auth) throw expired;
            synchronized (AUTH_LOCK) { authValidated = false; }
            ensureAuth(context);
            return executeOnce(context, method, path, body, true);
        }
    }

    private static byte[] executeOnce(Context context, String method, String path,
                                      JSONObject body, boolean auth) throws Exception {
        HttpURLConnection connection = (HttpURLConnection)
                new URL(API + path).openConnection();
        try {
            boolean frameRequest = path.contains("/frame");
            boolean chatRequest = path.contains("/chat");
            connection.setRequestMethod(method);
            connection.setConnectTimeout(frameRequest ? 7000 : 15000);
            connection.setReadTimeout(frameRequest ? 12000 : (chatRequest ? 20000 : 45000));
            connection.setUseCaches(false);
            connection.setRequestProperty("Accept", "application/json");
            if (auth) {
                byte[] token = SecureStore.get(context, TOKEN_KEY);
                if (token == null || token.length == 0) throw new Exception("Watch Party sign-in expired.");
                try {
                    connection.setRequestProperty("Authorization",
                            "Bearer " + new String(token, StandardCharsets.UTF_8));
                } finally { java.util.Arrays.fill(token, (byte) 0); }
            }
            if (body != null) {
                connection.setDoOutput(true);
                connection.setRequestProperty("Content-Type", "application/json");
                byte[] payload = body.toString().getBytes(StandardCharsets.UTF_8);
                connection.setFixedLengthStreamingMode(payload.length);
                try (OutputStream out = connection.getOutputStream()) { out.write(payload); }
            }
            int status = connection.getResponseCode();
            InputStream stream = status >= 200 && status < 300
                    ? connection.getInputStream() : connection.getErrorStream();
            byte[] response = stream == null ? new byte[0] : readAll(stream);
            if (status == HttpURLConnection.HTTP_UNAUTHORIZED && auth)
                throw new UnauthorizedException("Watch Party access token expired.");
            if (status < 200 || status >= 300) {
                String detail = new String(response, StandardCharsets.UTF_8);
                throw new Exception(detail.isEmpty()
                        ? "Watch Party request failed (HTTP " + status + ")." : detail);
            }
            return response;
        } finally {
            connection.disconnect();
        }
    }

    private static void ensureAuth(Context context) throws Exception {
        synchronized (AUTH_LOCK) {
        if (authValidated) return;
        byte[] saved = SecureStore.get(context, TOKEN_KEY);
        if (saved != null && saved.length > 0) {
            try {
                HttpURLConnection check = (HttpURLConnection)
                        new URL(API + "/auth/me").openConnection();
                check.setRequestMethod("GET");
                check.setConnectTimeout(15000);
                check.setReadTimeout(30000);
                check.setRequestProperty("Authorization",
                        "Bearer " + new String(saved, StandardCharsets.UTF_8));
                int status = check.getResponseCode();
                check.disconnect();
                if (status == 200) { authValidated = true; return; }
            } catch (Exception ignored) {
                // Obtain a fresh guest token below.
            } finally {
                java.util.Arrays.fill(saved, (byte) 0);
            }
        }
        SharedPreferences p = prefs(context);
        String guestKey = p.getString(GUEST_KEY, null);
        String username = p.getString(USER_KEY, null);
        if (guestKey == null) guestKey = UUID.randomUUID().toString() + UUID.randomUUID();
        if (username == null) username = "nyx" +
                UUID.randomUUID().toString().replace("-", "").substring(0, 8).toLowerCase(java.util.Locale.US);
        p.edit().putString(GUEST_KEY, guestKey).putString(USER_KEY, username).apply();

        JSONObject body = new JSONObject();
        body.put("username", username);
        body.put("guestKey", guestKey);
        byte[] response = execute(context, "POST", "/auth/guest", body, false);
        JSONObject json = new JSONObject(new String(response, StandardCharsets.UTF_8));
        String token = json.optString("accessToken", "");
        if (token.isEmpty()) throw new Exception("Could not start a Watch Party guest session.");
        byte[] tokenBytes = token.getBytes(StandardCharsets.UTF_8);
        boolean savedToken = SecureStore.put(context, TOKEN_KEY, tokenBytes);
        java.util.Arrays.fill(tokenBytes, (byte) 0);
        if (!savedToken) throw new Exception("Could not securely save the Watch Party session.");
        authValidated = true;
        }
    }

    static String accessToken(Context context) throws Exception {
        ensureAuth(context);
        byte[] token = SecureStore.get(context, TOKEN_KEY);
        if (token == null || token.length == 0) throw new Exception("Watch Party sign-in expired.");
        try { return new String(token, StandardCharsets.UTF_8); }
        finally { java.util.Arrays.fill(token, (byte) 0); }
    }

    private static byte[] readAll(InputStream stream) throws Exception {
        try (InputStream in = stream; ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192];
            int count;
            while ((count = in.read(buffer)) != -1) out.write(buffer, 0, count);
            return out.toByteArray();
        }
    }

    private static SharedPreferences prefs(Context context) {
        return context.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }
}
