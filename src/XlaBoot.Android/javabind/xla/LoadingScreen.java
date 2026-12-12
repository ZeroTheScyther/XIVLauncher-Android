package xla;

import android.content.Context;
import android.graphics.Color;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

/**
 * Covers the X screen from launch until the game has something to show, so the Wine desktop, the injector's
 * console, the helper processes starting up and the game's own black frames are never on screen. StartupWatch
 * sets the status line and lifts it.
 */
final class LoadingScreen extends FrameLayout {
    private static final long FADE_MS = 300;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final TextView status;
    private volatile boolean dismissed;

    LoadingScreen(Context context) {
        super(context);
        setBackgroundColor(Color.BLACK);
        // Swallows touches so nothing lands on the Wine desktop underneath.
        setClickable(true);

        LinearLayout column = new LinearLayout(context);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setGravity(Gravity.CENTER_HORIZONTAL);

        int logoId = context.getResources().getIdentifier("appicon_foreground", "mipmap", context.getPackageName());
        if (logoId != 0) {
            ImageView logo = new ImageView(context);
            logo.setImageResource(logoId);
            int size = PerfHud.dp(context, 160);
            column.addView(logo, new LinearLayout.LayoutParams(size, size));
        }

        ProgressBar spinner = new ProgressBar(context);
        spinner.setIndeterminate(true);
        int spinnerSize = PerfHud.dp(context, 36);
        LinearLayout.LayoutParams spinnerParams = new LinearLayout.LayoutParams(spinnerSize, spinnerSize);
        spinnerParams.topMargin = PerfHud.dp(context, 8);
        column.addView(spinner, spinnerParams);

        status = new TextView(context);
        status.setTextColor(0xB3FFFFFF);
        status.setTextSize(14);
        status.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams statusParams = new LinearLayout.LayoutParams(
                LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT);
        statusParams.topMargin = PerfHud.dp(context, 16);
        column.addView(status, statusParams);

        addView(column, new FrameLayout.LayoutParams(
                LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER));
    }

    /** Any thread. */
    void setStatus(String text) {
        if (!dismissed) ui.post(() -> status.setText(text));
    }

    /** Fades out and gets out of the way for good. Any thread; only the first call does anything. */
    void dismiss() {
        if (dismissed) return;
        dismissed = true;
        ui.removeCallbacksAndMessages(null);
        ui.post(() -> animate().alpha(0f).setDuration(FADE_MS).withEndAction(() -> setVisibility(View.GONE)));
    }
}
