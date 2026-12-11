package com.hackerixy.nyxianremote;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.PrintWriter;
import java.io.StringWriter;

/**
 * Minimal crash-diagnostic launcher. It deliberately avoids loading the large
 * Remote Play Activity until the user taps Open App, and persists Java crash
 * details so they can be read after Android restarts the process.
 */
public final class LaunchActivity extends Activity {
    private static final String PREFS = "nyxian_startup_diagnostics";
    private static final String KEY_STAGE = "stage";
    private static final String KEY_CRASH = "java_crash";

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        installCrashRecorder();
        render();
    }

    private void installCrashRecorder() {
        final Thread.UncaughtExceptionHandler previous =
                Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler((thread, error) -> {
            try {
                StringWriter buffer = new StringWriter();
                error.printStackTrace(new PrintWriter(buffer));
                getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                        .putString(KEY_CRASH, "Thread: " + thread.getName()
                                + "\nStage: " + getSharedPreferences(PREFS, MODE_PRIVATE)
                                    .getString(KEY_STAGE, "unknown")
                                + "\n" + buffer)
                        .putString(KEY_STAGE, "Java exception recorded")
                        .commit();
            } catch (Throwable ignored) { }
            if (previous != null) previous.uncaughtException(thread, error);
        });
    }

    private void render() {
        int bg = Color.rgb(9, 12, 22);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setGravity(Gravity.CENTER_HORIZONTAL);
        page.setPadding(dp(24), dp(28), dp(24), dp(24));
        page.setBackgroundColor(bg);

        TextView title = new TextView(this);
        title.setText("NYXIAN REMOTE");
        title.setTextColor(Color.WHITE);
        title.setTextSize(23);
        title.setGravity(Gravity.CENTER);
        title.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        page.addView(title, new LinearLayout.LayoutParams(-1, -2));

        TextView subtitle = new TextView(this);
        subtitle.setText("Startup diagnostic launcher");
        subtitle.setTextColor(0xFF9DA8C0);
        subtitle.setTextSize(14);
        subtitle.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(-1, -2);
        subLp.topMargin = dp(8);
        page.addView(subtitle, subLp);

        var prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        String stage = prefs.getString(KEY_STAGE, "No previous launch recorded.");
        String crash = prefs.getString(KEY_CRASH, "");
        TextView report = new TextView(this);
        report.setText(crash.isEmpty()
                ? "Last startup stage: " + stage
                    + "\n\nNo Java exception has been captured yet. Tap Open App to launch the full interface."
                : "LAST CRASH REPORT\n\n" + crash
                    + "\n\nTap Copy Report and send the copied text.");
        report.setTextColor(0xFFE4EAF5);
        report.setTextSize(12);
        report.setTextIsSelectable(true);
        report.setPadding(dp(14), dp(14), dp(14), dp(14));
        report.setBackgroundColor(0xFF172344);
        LinearLayout.LayoutParams reportLp = new LinearLayout.LayoutParams(-1, 0, 1);
        reportLp.topMargin = dp(24);
        page.addView(report, reportLp);

        Button open = new Button(this);
        open.setText("OPEN NYXIAN REMOTE");
        open.setAllCaps(false);
        open.setOnClickListener(v -> {
            prefs.edit().putString(KEY_STAGE, "MainActivity launch requested").commit();
            try {
                startActivity(new Intent(this, MainActivity.class));
            } catch (Throwable error) {
                StringWriter buffer = new StringWriter();
                error.printStackTrace(new PrintWriter(buffer));
                prefs.edit().putString(KEY_CRASH, buffer.toString())
                        .putString(KEY_STAGE, "MainActivity launch threw an exception").commit();
                render();
            }
        });
        LinearLayout.LayoutParams openLp = new LinearLayout.LayoutParams(-1, dp(54));
        openLp.topMargin = dp(18);
        page.addView(open, openLp);

        Button copy = new Button(this);
        copy.setText("COPY CRASH REPORT");
        copy.setAllCaps(false);
        copy.setOnClickListener(v -> {
            String text = prefs.getString(KEY_CRASH, "");
            if (text.isEmpty()) text = "No Java exception captured. Last stage: "
                    + prefs.getString(KEY_STAGE, "unknown");
            ClipboardManager clipboard = (ClipboardManager)
                    getSystemService(Context.CLIPBOARD_SERVICE);
            clipboard.setPrimaryClip(ClipData.newPlainText("Nyxian startup report", text));
        });
        LinearLayout.LayoutParams copyLp = new LinearLayout.LayoutParams(-1, dp(48));
        copyLp.topMargin = dp(8);
        page.addView(copy, copyLp);

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.addView(page);
        setContentView(scroll);
    }

    private int dp(float value) {
        return (int) (value * getResources().getDisplayMetrics().density + 0.5f);
    }
}
