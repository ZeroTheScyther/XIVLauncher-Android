package xla;

import android.os.SystemClock;
import android.util.Log;

import com.winlator.renderer.GPUImage;
import com.winlator.renderer.Texture;
import com.winlator.xserver.Drawable;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.FileWriter;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.function.BooleanSupplier;

/**
 * Decides what the loading screen says and when it goes away.
 *
 * The game presents black frames for up to a minute before its title screen, so the first frame is no sign that
 * there is anything to see: the screen lifts on the first frame with a picture in it. What it says comes from the
 * game's own threads in /proc (the guest runs under our uid), so it works with the Wine log off.
 *
 * A Wine error dialog or crash window must never stay hidden behind it. It therefore also lifts when the game never
 * starts, goes away, sits idle (a dialog waiting for a tap), or has been at it for MAX_MS.
 */
final class StartupWatch {
    private static final String TAG = "XlaStartup";
    private static final String GAME_COMM = "ffxiv_dx11.exe";

    private static final long POLL_MS = 1000;
    private static final long NO_GAME_MS = 3 * 60 * 1000;
    private static final long GAME_GONE_MS = 10 * 1000;
    private static final long IDLE_MS = 60 * 1000;
    private static final long MAX_MS = 10 * 60 * 1000;
    private static final long PROBE_MS = 250;
    /** Shorter changes are noise: compiling comes in bursts. */
    private static final long STATUS_HOLD_MS = 2000;

    /** Fractions of one core. */
    private static final double COMPILING_CORES = 0.5;
    private static final double IDLE_CORES = 0.05;

    private static final int GRID_X = 32, GRID_Y = 18;
    private static final int LIT_LEVEL = 24;
    private static final int LIT_POINTS = GRID_X * GRID_Y / 10;

    private final LoadingScreen screen;
    private final File dalamudLog;
    private final File launcherLog;
    private final BooleanSupplier crashWindow;
    private final long startedAt = SystemClock.uptimeMillis();
    private final long startedWall = System.currentTimeMillis();
    private volatile boolean stopped;
    private volatile boolean firstFrame;
    private long lastProbe;

    StartupWatch(LoadingScreen screen, File filesDir, BooleanSupplier crashWindow) {
        this.screen = screen;
        this.dalamudLog = new File(filesDir, "xlroaming/logs/dalamud.log");
        this.launcherLog = new File(filesDir, "launcher.log");
        this.crashWindow = crashWindow;
    }

    void start() {
        Thread t = new Thread(this::run, "xla-startup");
        t.setDaemon(true);
        t.start();
    }

    void stop() {
        stopped = true;
    }

    boolean isDone() {
        return stopped;
    }

    /** One presented frame of the game's window, on the X server thread while the frame's buffer is held. */
    void onGameFrame(Drawable frame) {
        if (stopped) return;
        long now = SystemClock.uptimeMillis();
        if (!firstFrame) {
            firstFrame = true;
            note("first frame");
        }
        if (now - lastProbe < PROBE_MS) return;
        lastProbe = now;
        int lit = litPoints(frame);
        if (lit < 0) lift("frames can't be read");
        else if (lit >= LIT_POINTS) lift("picture");
    }

    /**
     * Into launcher.log (AppLog.cs, same line format), one line per stage as it happens: the player may exit at any
     * point, and that is when the timings matter.
     */
    private synchronized void note(String what) {
        String line = "Startup " + (SystemClock.uptimeMillis() - startedAt) / 1000 + " s: " + what;
        Log.i(TAG, line);
        String time = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.ROOT).format(new Date());
        try (FileWriter out = new FileWriter(launcherLog, true)) {
            out.write(time + " " + line + "\n");
        } catch (IOException e) {
            Log.w(TAG, "launcher log unavailable", e);
        }
    }

    private void lift(String why) {
        if (stopped) return;
        stopped = true;
        note("loading screen lifted, " + why);
        screen.dismiss();
    }

    /** How many points of a coarse grid are not black, or -1 when the frame isn't readable from the CPU. */
    private static int litPoints(Drawable frame) {
        if (frame == null) return -1;
        Texture texture = frame.getTexture();
        ByteBuffer data = texture instanceof GPUImage ? ((GPUImage) texture).getVirtualData() : frame.getData();
        if (data == null || frame.width <= 0 || frame.height <= 0) return -1;
        // Buffers shared with the GPU are created with their stride as the width.
        int stride = frame.width * 4;
        if (data.capacity() < stride * frame.height) return -1;
        int lit = 0;
        for (int y = 0; y < GRID_Y; y++) {
            int row = (2 * y + 1) * frame.height / (2 * GRID_Y) * stride;
            for (int x = 0; x < GRID_X; x++) {
                int at = row + (2 * x + 1) * frame.width / (2 * GRID_X) * 4;
                if ((data.get(at) & 0xFF) > LIT_LEVEL || (data.get(at + 1) & 0xFF) > LIT_LEVEL
                        || (data.get(at + 2) & 0xFF) > LIT_LEVEL) lit++;
            }
        }
        return lit;
    }

    private void run() {
        int pid = -1;
        long goneSince = 0, idleSince = 0, lastAt = 0, lastGame = 0, lastShader = 0;
        String shown = null, next = null;
        long nextSince = 0;

        while (!stopped) {
            long now = SystemClock.uptimeMillis();
            if (pid < 0 || !GAME_COMM.equals(comm("/proc/" + pid))) {
                boolean had = pid >= 0;
                pid = findGame();
                lastAt = 0;
                idleSince = 0;
                if (pid >= 0) goneSince = 0;
                else if (had) goneSince = now;
            }

            String status;
            if (pid < 0) {
                status = "starting_wine";
                if (goneSince != 0 ? now - goneSince > GAME_GONE_MS : now - startedAt > NO_GAME_MS) {
                    lift("no game process");
                    return;
                }
            } else {
                long game = ticks("/proc/" + pid);
                long shader = 0;
                boolean graphicsUp = false;
                File[] threads = new File("/proc/" + pid + "/task").listFiles();
                if (threads != null) for (File thread : threads) {
                    String name = comm(thread.getPath());
                    if (!name.startsWith("dxvk-")) continue;
                    if (name.startsWith("dxvk-shader")) {
                        graphicsUp = true;
                        shader += ticks(thread.getPath());
                    }
                }
                // Clock ticks are 10 ms on every Android kernel.
                double seconds = lastAt == 0 ? 0 : (now - lastAt) / 1000.0;
                double shaderCores = seconds == 0 ? 0 : (shader - lastShader) / 100.0 / seconds;
                double gameCores = seconds == 0 ? 1 : (game - lastGame) / 100.0 / seconds;
                lastAt = now;
                lastGame = game;
                lastShader = shader;

                if (gameCores >= IDLE_CORES) idleSince = 0;
                else if (idleSince == 0) idleSince = now;
                else if (now - idleSince > IDLE_MS) {
                    lift("game idle");
                    return;
                }

                boolean dalamud = dalamudLog.lastModified() >= startedWall;
                if (shaderCores >= COMPILING_CORES) status = "compiling_shaders";
                else if (!graphicsUp) status = dalamud ? "loading_dalamud" : "starting_game";
                else if (firstFrame && dalamud) status = "loading_dalamud";
                else status = "loading_game_data";
            }

            if (now - startedAt > MAX_MS) {
                lift("took too long");
                return;
            }
            if (crashWindow.getAsBoolean()) {
                lift("crash window");
                return;
            }

            if (!status.equals(next)) {
                next = status;
                nextSince = now;
            }
            if (!status.equals(shown) && (shown == null || now - nextSince >= STATUS_HOLD_MS)) {
                shown = status;
                note(status);
                screen.setStatus(UiText.get(status));
            }

            try { Thread.sleep(POLL_MS); }
            catch (InterruptedException e) { return; }
        }
    }

    /** The game's pid, or -1. By process name: the arguments of start.exe and explorer carry the game's path too. */
    private static int findGame() {
        File[] entries = new File("/proc").listFiles();
        if (entries == null) return -1;
        for (File entry : entries) {
            String name = entry.getName();
            if (!Character.isDigit(name.charAt(0))) continue;
            if (GAME_COMM.equals(comm(entry.getPath()))) return Integer.parseInt(name);
        }
        return -1;
    }

    private static String comm(String proc) {
        String line = firstLine(proc + "/comm");
        return line == null ? "" : line;
    }

    /** User + system CPU time of a process or thread, in clock ticks. */
    private static long ticks(String proc) {
        String stat = firstLine(proc + "/stat");
        if (stat == null) return 0;
        // The name in parentheses may contain spaces; the fields after it don't.
        String[] fields = stat.substring(stat.lastIndexOf(')') + 2).split(" ");
        return fields.length > 12 ? Long.parseLong(fields[11]) + Long.parseLong(fields[12]) : 0;
    }

    private static String firstLine(String path) {
        try (BufferedReader reader = new BufferedReader(new FileReader(path))) {
            return reader.readLine();
        } catch (Exception e) {
            return null; // gone already
        }
    }
}
