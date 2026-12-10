package com.hackerixy.nyxianremote;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * Small encrypted blob store for native Chiaki persistence.
 *
 * Values are encrypted with an AES-256-GCM key held by Android Keystore.
 * Only ciphertext and the per-write IV are stored in app-private preferences.
 */
final class SecureStore {
    private static final String PREFS = "nyxian_secure_v1";
    private static final String KEY_ALIAS = "nyxian_chiaki_store_v1";
    private static final String ANDROID_KEYSTORE = "AndroidKeyStore";
    private static final int GCM_TAG_BITS = 128;
    private static final Object LOCK = new Object();

    private SecureStore() {}

    private static SecretKey getOrCreateKey() throws Exception {
        KeyStore keyStore = KeyStore.getInstance(ANDROID_KEYSTORE);
        keyStore.load(null);
        java.security.Key existing = keyStore.getKey(KEY_ALIAS, null);
        if (existing instanceof SecretKey) return (SecretKey) existing;

        KeyGenerator generator = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE);
        generator.init(new KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build());
        return generator.generateKey();
    }

    static boolean put(Context context, String name, byte[] plaintext) {
        if (context == null || name == null || name.isEmpty() || plaintext == null)
            return false;
        synchronized (LOCK) {
            try {
                Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
                cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey());
                cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
                byte[] encrypted = cipher.doFinal(plaintext);
                byte[] iv = cipher.getIV();
                byte[] packed = new byte[1 + iv.length + encrypted.length];
                packed[0] = (byte) iv.length;
                System.arraycopy(iv, 0, packed, 1, iv.length);
                System.arraycopy(encrypted, 0, packed, 1 + iv.length, encrypted.length);
                return prefs(context).edit()
                        .putString(name, Base64.encodeToString(packed, Base64.NO_WRAP))
                        .commit();
            } catch (Exception error) {
                return false;
            }
        }
    }

    static byte[] get(Context context, String name) {
        if (context == null || name == null || name.isEmpty()) return null;
        synchronized (LOCK) {
            try {
                String encoded = prefs(context).getString(name, null);
                if (encoded == null) return null;
                byte[] packed = Base64.decode(encoded, Base64.NO_WRAP);
                if (packed.length < 1 + 12 + 16) return null;
                int ivLength = packed[0] & 0xff;
                if (ivLength != 12 || packed.length <= 1 + ivLength + 16) return null;
                byte[] iv = new byte[ivLength];
                byte[] encrypted = new byte[packed.length - 1 - ivLength];
                System.arraycopy(packed, 1, iv, 0, ivLength);
                System.arraycopy(packed, 1 + ivLength, encrypted, 0, encrypted.length);

                Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
                cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(),
                        new GCMParameterSpec(GCM_TAG_BITS, iv));
                cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
                return cipher.doFinal(encrypted);
            } catch (Exception error) {
                return null;
            }
        }
    }

    /** Verifies that this installation can create, encrypt, decrypt and delete
     * a Keystore-backed record without leaving test material behind. */
    static boolean selfTest(Context context) {
        final String testName = "__keystore_self_test_v1";
        final byte[] challenge = new byte[] {
                0x4e, 0x59, 0x58, 0x49, 0x41, 0x4e, 0x01, 0x7f
        };
        try {
            if (!put(context, testName, challenge)) return false;
            byte[] recovered = get(context, testName);
            boolean valid = recovered != null
                    && java.security.MessageDigest.isEqual(challenge, recovered);
            if (recovered != null) java.util.Arrays.fill(recovered, (byte) 0);
            return valid;
        } finally {
            delete(context, testName);
            java.util.Arrays.fill(challenge, (byte) 0);
        }
    }

    static boolean contains(Context context, String name) {
        if (context == null || name == null || name.isEmpty()) return false;
        synchronized (LOCK) { return prefs(context).contains(name); }
    }

    static boolean delete(Context context, String name) {
        if (context == null || name == null || name.isEmpty()) return false;
        synchronized (LOCK) {
            return prefs(context).edit().remove(name).commit();
        }
    }

    private static SharedPreferences prefs(Context context) {
        return context.getApplicationContext()
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }
}
