package com.silarah.app;

import static org.junit.Assert.*;

import android.app.Activity;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.Context;
import android.content.Intent;
import android.graphics.Rect;
import android.os.Build;
import android.os.SystemClock;
import android.view.View;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.WindowInsets;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.filters.SdkSuppress;
import androidx.test.platform.app.InstrumentationRegistry;

import java.util.concurrent.FutureTask;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Fresh English staging install only. Never advance through onboarding. */
@RunWith(AndroidJUnit4.class)
@SdkSuppress(minSdkVersion = 35)
public class FirstLaunchInsetsTest {
    @Test public void languageScreenClearsBarsAndCutout() throws Exception {
        Instrumentation test = InstrumentationRegistry.getInstrumentation();
        Context app = test.getTargetContext();
        assertEquals("com.silarah.app.staging", app.getPackageName());
        assertTrue(app.getApplicationInfo().targetSdkVersion >= 35);
        UiAutomation automation = test.getUiAutomation();
        Intent intent = new Intent(Intent.ACTION_MAIN)
            .setClassName(app, "com.silarah.app.MainActivity")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        Activity activity = test.startActivitySync(intent);
        try {
            Rect title = new Rect();
            Rect next = new Rect();
            long deadline = SystemClock.elapsedRealtime() + 30000;
            do {
                SystemClock.sleep(300);
                AccessibilityNodeInfo root = automation.getRootInActiveWindow();
                if (root == null || !app.getPackageName().equals(root.getPackageName())) continue;
                title.setEmpty();
                next.setEmpty();
                readVisibleControls(root, title, next);
                if (!title.isEmpty() && !next.isEmpty()) break;
            } while (SystemClock.elapsedRealtime() < deadline);
            assertFalse("First-launch heading missing", title.isEmpty());
            assertFalse("Continue button missing", next.isEmpty());
            FutureTask<Void> layout = new FutureTask<>(() -> {
                View decor = activity.getWindow().getDecorView();
                WindowInsets window = decor.getRootWindowInsets();
                assertNotNull(window);
                android.graphics.Insets insets = window.getInsets(
                    WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                assertTrue("Expected a visible status bar or camera cutout", insets.top > 0);
                int[] offset = new int[2];
                decor.getLocationOnScreen(offset);
                Rect safe = new Rect(insets.left, insets.top, decor.getWidth() - insets.right,
                    decor.getHeight() - insets.bottom);
                safe.offset(offset[0], offset[1]);
                assertTrue("Title outside safe area " + title + " in " + safe, safe.contains(title));
                assertTrue("Button outside safe area " + next + " in " + safe, safe.contains(next));
                assertTrue("Controls overlap", title.bottom < next.top);
                android.util.Log.i("SilarahInsets", "API " + Build.VERSION.SDK_INT
                    + " safe=" + safe + " title=" + title + " next=" + next);
            }, null);
            test.runOnMainSync(layout);
            layout.get();
        } finally {
            test.runOnMainSync(activity::finish);
            test.waitForIdleSync();
        }
    }

    private static void readVisibleControls(AccessibilityNodeInfo node, Rect title, Rect next) {
        if (!node.isVisibleToUser()) return;
        String text = node.getText() + " " + node.getContentDescription();
        if (text.contains("Choose your language")) node.getBoundsInScreen(title);
        if (text.contains("Continue") && node.isClickable()) node.getBoundsInScreen(next);
        for (int i = 0; i < node.getChildCount(); ++i) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null) readVisibleControls(child, title, next);
        }
    }
}
