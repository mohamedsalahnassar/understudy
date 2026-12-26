package companion;

import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.system.Os;
import android.system.OsConstants;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

/**
 * Line-delimited JSON over an abstract unix socket named after the package: nothing listens on the network, and no
 * permission is needed. The host reaches it with `adb forward tcp:0 localabstract:<package>`.
 */
final class Server extends Thread {
    private final TreeService service;
    private volatile LocalServerSocket listener;
    private volatile boolean stopped;

    Server(TreeService service) { this.service = service; setName("companion-server"); setDaemon(true); }

    private final Set<LocalSocket> clients = Collections.synchronizedSet(new HashSet<LocalSocket>());

    /**
     * Hangs up on everyone too. The system replaces the service whenever `uiautomator` ran; the old instance sees no window
     * ever again, so a host left connected to it would be told that the screen is empty.
     */
    void shutdown() {
        stopped = true;
        try { if (listener != null) { Os.shutdown(listener.getFileDescriptor(), OsConstants.SHUT_RDWR); listener.close(); } } catch (Exception ignored) { }
        synchronized (clients) { for (LocalSocket c : clients) hangUp(c); }
    }

    private static void hangUp(LocalSocket c) {
        try { c.shutdownInput(); c.shutdownOutput(); } catch (IOException ignored) { }
        try { c.close(); } catch (IOException ignored) { }
    }

    @Override public void run() {
        while (!stopped) {
            try {
                listener = new LocalServerSocket(service.getPackageName());
                while (!stopped) {
                    final LocalSocket client = listener.accept();
                    clients.add(client);
                    if (stopped) { hangUp(client); return; }
                    Thread t = new Thread(new Runnable() { @Override public void run() { serve(client); } }, "companion-client");
                    t.setDaemon(true);
                    t.start();
                }
            } catch (IOException e) {
                if (stopped) return;
                try { Thread.sleep(500); } catch (InterruptedException ignored) { return; }  // the name may still be held by an old instance
            }
        }
    }

    private void serve(LocalSocket client) {
        try {
            BufferedReader in = new BufferedReader(new InputStreamReader(client.getInputStream(), "UTF-8"));
            OutputStream out = client.getOutputStream();
            String line;
            while ((line = in.readLine()) != null) {
                JSONObject reply;
                try {
                    reply = service.handle(new JSONObject(line));
                } catch (Throwable t) {
                    reply = new JSONObject().put("ok", false).put("err", String.valueOf(t.getClass().getSimpleName()));
                }
                out.write((reply.toString() + "\n").getBytes("UTF-8"));
                out.flush();
            }
        } catch (Exception ignored) {
        } finally {
            clients.remove(client);
            try { client.close(); } catch (IOException ignored) { }
        }
    }
}
