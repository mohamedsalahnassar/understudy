package companion;

import android.accessibilityservice.AccessibilityService;
import android.graphics.Rect;
import android.os.Bundle;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;
import android.content.res.Resources;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;

/**
 * Reads the screen for the test engine. Protocol: see companion/android/README.md.
 * Text of password fields is never sent: only a mask of the same length.
 */
public class TreeService extends AccessibilityService {
    static final int VERSION = Integer.parseInt("@VERSION@");
    static volatile TreeService instance;
    private Server server;
    private long seq;
    private volatile long lastChangeMs = SystemClock.uptimeMillis();
    private volatile long changeCount;

    @Override protected void onServiceConnected() {
        instance = this;
        if (server == null) { server = new Server(this); server.start(); }
    }

    @Override public void onAccessibilityEvent(AccessibilityEvent e) {
        lastChangeMs = SystemClock.uptimeMillis();
        changeCount++;
    }

    @Override public void onInterrupt() { }

    @Override public boolean onUnbind(android.content.Intent i) {
        instance = null;
        if (server != null) { server.shutdown(); server = null; }
        return super.onUnbind(i);
    }

    // ---- requests (called from the server thread) ----

    JSONObject handle(JSONObject req) throws JSONException {
        String op = req.optString("op");
        JSONObject out = new JSONObject();
        switch (op) {
            case "ping":
                return out.put("ok", true).put("version", VERSION).put("sdk", android.os.Build.VERSION.SDK_INT)
                        .put("pkg", getPackageName());
            case "events":
                long now = SystemClock.uptimeMillis();
                return out.put("ok", true).put("nowMs", now).put("lastChangeMs", lastChangeMs)
                        .put("quietMs", now - lastChangeMs).put("count", changeCount);
            case "tree": return tree(out);
            case "click": case "setText": case "scroll": return act(op, req, out);
            case "back": return out.put("ok", performGlobalAction(GLOBAL_ACTION_BACK));
            default: return out.put("ok", false).put("err", "unknown op " + op);
        }
    }

    private JSONObject tree(JSONObject out) throws JSONException {
        long t0 = SystemClock.uptimeMillis();
        List<AccessibilityWindowInfo> windows = new ArrayList<>(getWindows());
        // Topmost first: a dialog or permission prompt comes before the app window under it.
        Collections.sort(windows, new Comparator<AccessibilityWindowInfo>() {
            @Override public int compare(AccessibilityWindowInfo a, AccessibilityWindowInfo b) { return b.getLayer() - a.getLayer(); }
        });
        JSONArray list = new JSONArray();
        int index = 0, hidden = 0;
        for (AccessibilityWindowInfo w : windows) {
            int type = w.getType();
            // What `uiautomator dump` shows: app windows (dialogs and permission prompts are windows of their own). System bars,
            // the keyboard and overlays are left out, unless a system window holds the input focus (an ANR or alert dialog).
            if (type != AccessibilityWindowInfo.TYPE_APPLICATION && !(type == AccessibilityWindowInfo.TYPE_SYSTEM && (w.isActive() || w.isFocused()))) { index++; continue; }
            AccessibilityNodeInfo root = w.getRoot();
            if (root == null) { android.util.Log.w("companion", "window " + index + " type " + type + " has no root"); hidden++; index++; continue; }
            JSONObject o = new JSONObject();
            o.put("w", index).put("type", type).put("layer", w.getLayer()).put("active", w.isActive()).put("focused", w.isFocused());
            o.put("pkg", String.valueOf(root.getPackageName()));
            o.put("root", node(root, 0));
            list.put(o);
            root.recycle();
            index++;
        }
        Resources r = getResources();
        out.put("ok", true).put("seq", ++seq).put("rotation", rotation())
                .put("widthPx", r.getDisplayMetrics().widthPixels).put("heightPx", r.getDisplayMetrics().heightPixels)
                .put("windows", list).put("hidden", hidden).put("ms", SystemClock.uptimeMillis() - t0);
        return out;
    }

    private int rotation() {
        android.hardware.display.DisplayManager dm = (android.hardware.display.DisplayManager) getSystemService(DISPLAY_SERVICE);
        android.view.Display d = dm.getDisplay(android.view.Display.DEFAULT_DISPLAY);
        return d == null ? 0 : d.getRotation();
    }

    private static final int MAX_DEPTH = 80;

    private JSONObject node(AccessibilityNodeInfo n, int depth) throws JSONException {
        if (!n.isVisibleToUser()) return new JSONObject().put("hid", true);  // not drawn (scrolled away, covered): `uiautomator dump` skips these too
        return read(n, depth);
    }

    private JSONObject read(AccessibilityNodeInfo n, int depth) throws JSONException {
        JSONObject o = new JSONObject();
        Rect b = new Rect();
        n.getBoundsInScreen(b);
        String cls = String.valueOf(n.getClassName());
        boolean pw = n.isPassword();
        o.put("c", cls);
        CharSequence text = n.getText();
        if (pw) { o.put("pw", true); o.put("t", mask(text)); }
        else if (text != null && !n.isShowingHintText()) o.put("t", text.toString());
        CharSequence d = n.getContentDescription();
        if (d != null) o.put("d", d.toString());
        String id = n.getViewIdResourceName();
        if (id != null) o.put("r", id);
        CharSequence h = n.getHintText();
        if (h != null) o.put("h", h.toString());
        o.put("b", new JSONArray(new int[] { b.left, b.top, b.right, b.bottom }));
        if (n.isClickable() || n.isLongClickable()) o.put("clk", true);
        if (n.isScrollable()) o.put("scr", true);
        if (n.isCheckable()) o.put("chk", true);
        if (n.isChecked()) o.put("chd", true);
        if (!n.isEnabled()) o.put("dis", true);
        if (n.isFocused()) o.put("foc", true);
        if (n.isSelected()) o.put("sel", true);
        JSONArray kids = new JSONArray();
        if (depth < MAX_DEPTH) {
            for (int i = 0; i < n.getChildCount(); i++) {
                AccessibilityNodeInfo c = n.getChild(i);
                if (c == null) { kids.put(JSONObject.NULL); continue; }  // keeps child indices aligned with the path
                kids.put(node(c, depth + 1));
                c.recycle();
            }
            openWrappers(n, kids, depth);
        }
        if (kids.length() > 0) o.put("k", kids);
        return o;
    }

    /**
     * Compose can say that the wrapper around an ordinary View (AndroidView) is not visible while the View inside is on
     * screen, and says so itself (seen with a fragment host in a Scaffold: the whole page was missing). Such a wrapper is
     * read after all, unless something visible beside it lies over it: then it may really be covered.
     */
    private void openWrappers(AccessibilityNodeInfo parent, JSONArray kids, int depth) throws JSONException {
        for (int i = 0; i < kids.length(); i++) {
            JSONObject k = kids.optJSONObject(i);
            if (k == null || !k.optBoolean("hid")) continue;
            AccessibilityNodeInfo c = parent.getChild(i);
            if (c == null) continue;
            if (String.valueOf(c.getClassName()).endsWith(".AndroidViewHolder") && !covered(c, kids)) {
                JSONObject o = read(c, depth + 1);
                if (o.has("k")) kids.put(i, o);
            }
            c.recycle();
        }
    }

    private static boolean covered(AccessibilityNodeInfo n, JSONArray siblings) throws JSONException {
        Rect b = new Rect();
        n.getBoundsInScreen(b);
        if (b.isEmpty()) return true;
        for (int i = 0; i < siblings.length(); i++) {
            JSONObject s = siblings.optJSONObject(i);
            JSONArray r = s == null ? null : s.optJSONArray("b");
            if (r != null && Rect.intersects(b, new Rect(r.getInt(0), r.getInt(1), r.getInt(2), r.getInt(3)))) return true;
        }
        return false;
    }

    private static String mask(CharSequence s) {
        if (s == null) return "";
        StringBuilder m = new StringBuilder();
        for (int i = 0; i < s.length(); i++) m.append('\u2022');
        return m.toString();
    }

    // ---- node actions ----

    /** Finds the node at "w.i.j.k" (window index, then child indices) and checks it is still the one the caller saw. */
    private AccessibilityNodeInfo find(JSONObject req) throws JSONException {
        String[] path = req.getString("path").split("\\.");
        List<AccessibilityWindowInfo> windows = new ArrayList<>(getWindows());
        Collections.sort(windows, new Comparator<AccessibilityWindowInfo>() {
            @Override public int compare(AccessibilityWindowInfo a, AccessibilityWindowInfo b) { return b.getLayer() - a.getLayer(); }
        });
        int w = Integer.parseInt(path[0]);
        if (w >= windows.size()) return null;
        AccessibilityNodeInfo cur = windows.get(w).getRoot();
        for (int i = 1; i < path.length && cur != null; i++) {
            int k = Integer.parseInt(path[i]);
            cur = k < cur.getChildCount() ? cur.getChild(k) : null;
        }
        if (cur == null) return null;
        JSONArray want = req.optJSONArray("b");
        if (want != null) {
            Rect b = new Rect();
            cur.getBoundsInScreen(b);
            if (b.left != want.getInt(0) || b.top != want.getInt(1) || b.right != want.getInt(2) || b.bottom != want.getInt(3)) return null;
        }
        String cls = req.optString("c", null);
        if (cls != null && !cls.equals(String.valueOf(cur.getClassName()))) return null;
        return cur;
    }

    private JSONObject act(String op, JSONObject req, JSONObject out) throws JSONException {
        AccessibilityNodeInfo n = find(req);
        if (n == null) return out.put("ok", false).put("err", "stale");
        long t0 = SystemClock.uptimeMillis();
        long before = changeCount;
        boolean ok;
        if (op.equals("click")) {
            AccessibilityNodeInfo target = n;
            while (target != null && !target.isClickable()) target = target.getParent();
            if (target == null) return out.put("ok", false).put("err", "notClickable");
            ok = target.performAction(AccessibilityNodeInfo.ACTION_CLICK);
        } else if (op.equals("setText")) {
            n.performAction(AccessibilityNodeInfo.ACTION_FOCUS);
            Bundle args = new Bundle();
            args.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, req.optString("text", ""));
            ok = n.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args);
            if (!ok) return out.put("ok", false).put("err", "setTextRefused");
            // Read the field back without another tree: the node refreshes itself.
            n.refresh();
            CharSequence now = n.getText();
            boolean showingHint = n.isShowingHintText();
            out.put("text", n.isPassword() ? mask(now) : (showingHint || now == null ? "" : now.toString()));
            out.put("length", now == null || showingHint ? 0 : now.length());
        } else {
            boolean forward = !"backward".equals(req.optString("direction"));
            AccessibilityNodeInfo target = n;
            while (target != null && !target.isScrollable()) target = target.getParent();
            if (target == null) return out.put("ok", false).put("err", "notScrollable");
            ok = target.performAction(forward ? AccessibilityNodeInfo.ACTION_SCROLL_FORWARD : AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD);
        }
        out.put("ok", ok).put("ms", SystemClock.uptimeMillis() - t0).put("changes", changeCount - before);
        if (!ok) out.put("err", "refused");
        return out;
    }
}
