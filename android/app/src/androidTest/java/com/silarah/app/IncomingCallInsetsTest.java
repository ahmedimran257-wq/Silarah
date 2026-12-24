package com.silarah.app;

import static org.junit.Assert.*;

import android.app.Instrumentation;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Rect;
import android.os.Build;
import android.os.SystemClock;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ScrollView;

import androidx.core.app.NotificationCompat;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;

import com.silarah.calls.CallNotifier;
import com.silarah.calls.IncomingCallActivity;

import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.FutureTask;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Runs on the separate staging package. No caller, endpoint, photo or call credentials. */
@RunWith(AndroidJUnit4.class)
public class IncomingCallInsetsTest {
    private static final String CHANNEL = "staging_ring_layout";
    private final Instrumentation device = InstrumentationRegistry.getInstrumentation();
    private final Context app = device.getTargetContext();

    @Test public void lightRing() throws Exception { checkRing(false); }
    @Test public void darkRing() throws Exception { checkRing(true); }

    private void checkRing(boolean dark) throws Exception {
        assertEquals("com.silarah.app.staging", app.getPackageName());
        String request = UUID.randomUUID().toString();
        int id = CallNotifier.INSTANCE.ringId(request);
        NotificationManager manager = app.getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(new NotificationChannel(
                CHANNEL, "Staging layout check", NotificationManager.IMPORTANCE_MIN));
        }
        try {
            // The real ring screen rejects expired calls and missing notifications.
            Notification notice = new NotificationCompat.Builder(app, CHANNEL)
                .setSmallIcon(android.R.drawable.sym_call_incoming).setSilent(true)
                .setTimeoutAfter(60000).setContentTitle("Staging layout check").build();
            manager.notify(id, notice);
            long deadline = SystemClock.elapsedRealtime() + 5000;
            while (!CallNotifier.INSTANCE.isRingShowing(app, request)) {
                assertTrue("Staging needs notification permission", SystemClock.elapsedRealtime() < deadline);
                SystemClock.sleep(50);
            }
            Map<String, Object> args = new HashMap<>();
            args.put("requestId", request);
            args.put("callerName", "Staging layout test");
            args.put("ringStatus", "Incoming call");
            args.put("ringPrivateNote", "Staging only");
            args.put("answerLabel", "Answer");
            args.put("declineLabel", "Decline");
            args.put("ringDark", dark);
            Map<String, Integer> colors = new HashMap<>();
            for (String key : new String[]{"text", "secondaryText", "accent", "avatarBorder",
                    "avatarFill", "decline", "onDecline", "answer", "onAnswer"}) {
                colors.put(key, dark ? Color.WHITE : Color.BLACK);
            }
            colors.put("background", dark ? Color.BLACK : Color.WHITE);
            args.put("ringColors", colors);
            Intent intent = IncomingCallActivity.Companion.intent(
                app, args, System.currentTimeMillis() + 60000, false);
            assertNotNull(intent);
            IncomingCallActivity activity = (IncomingCallActivity) device.startActivitySync(intent);
            try {
                device.waitForIdleSync();
                // Report assertion failures to JUnit and still clean up the notification.
                FutureTask<Void> check = new FutureTask<>(() -> verifyLayout(activity, dark), null);
                device.runOnMainSync(check);
                check.get();
            } finally {
                device.runOnMainSync(activity::finish);
                device.waitForIdleSync();
            }
        } finally {
            manager.cancel(id);
            if (Build.VERSION.SDK_INT >= 26) manager.deleteNotificationChannel(CHANNEL);
        }
    }

    private void verifyLayout(IncomingCallActivity activity, boolean dark) {
        ViewGroup content = activity.findViewById(android.R.id.content);
        ViewGroup root = (ViewGroup) content.getChildAt(0);
        WindowInsetsControllerCompat icons = WindowCompat.getInsetsController(activity.getWindow(), root);
        assertEquals(!dark, icons.isAppearanceLightStatusBars());
        if (Build.VERSION.SDK_INT >= 26) assertEquals(!dark, icons.isAppearanceLightNavigationBars());
        WindowInsetsCompat actual = ViewCompat.getRootWindowInsets(root);
        assertNotNull(actual);
        int bars = WindowInsetsCompat.Type.systemBars();
        int cutout = WindowInsetsCompat.Type.displayCutout();
        assertActions(root, actual.getInsets(bars | cutout));
        // Short landscape viewport, camera on one side and buttons on the other.
        // Reapply and then reverse sides to catch accumulated or stale padding.
        if (Build.VERSION.SDK_INT < 30) return;
        float density = root.getResources().getDisplayMetrics().density;
        for (int left : new int[]{96, 96, 0}) {
            Insets camera = Insets.of(left, 0, 96 - left, 0);
            Insets navigation = Insets.of(left == 0 ? 120 : 0, 42, left == 0 ? 0 : 120, 48);
            WindowInsetsCompat fake = new WindowInsetsCompat.Builder()
                .setInsets(bars, navigation).setInsets(cutout, camera).build();
            ViewCompat.dispatchApplyWindowInsets(root, fake);
            int width = Math.round(640 * density);
            int height = Math.round(320 * density);
            root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                         View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY));
            root.layout(0, 0, width, height);
            Insets expected = Insets.max(camera, navigation);
            assertEquals((int) (24 * density) + expected.left, root.getPaddingLeft());
            assertEquals((int) (24 * density) + expected.right, root.getPaddingRight());
            assertEquals((int) (16 * density) + expected.top, root.getPaddingTop());
            assertEquals((int) (32 * density) + expected.bottom, root.getPaddingBottom());
            assertActions(root, expected);
            assertTrue(((ScrollView) root.getChildAt(0)).canScrollVertically(1));
        }
    }

    private void assertActions(ViewGroup root, Insets safe) {
        ViewGroup actions = (ViewGroup) root.getChildAt(1);
        assertEquals(2, actions.getChildCount());
        Rect bounds = new Rect(safe.left, safe.top, root.getWidth() - safe.right,
                               root.getHeight() - safe.bottom);
        for (int i = 0; i < actions.getChildCount(); i++) {
            ViewGroup action = (ViewGroup) actions.getChildAt(i);
            assertTrue(action.getChildAt(0).isClickable());
            Rect rect = new Rect();
            action.getDrawingRect(rect);
            root.offsetDescendantRectToMyCoords(action, rect);
            assertTrue("Action outside safe area: " + rect + " in " + bounds,
                       !rect.isEmpty() && bounds.contains(rect));
        }
    }
}
