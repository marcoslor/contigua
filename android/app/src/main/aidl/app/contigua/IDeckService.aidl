package app.contigua;

import android.app.PendingIntent;
import android.os.ParcelFileDescriptor;
import app.contigua.IDeckCallback;

/**
 * The privileged half of Contigua, running inside the Shizuku user service as
 * shell (UID 2000). The app process owns all UI, persistence and NSD
 * advertising; this only owns the socket, the virtual displays and injection.
 *
 * When Shizuku was started as root the user service runs as UID 0 instead,
 * which owns no package (issue #287). That service is then only a shim: the
 * app calls routeShell first, the shim starts a UID-2000 child through `su`,
 * and the child's own IDeckService reaches the app through ShellAdoptProvider.
 * Every other method is then called on the child.
 */
interface IDeckService {

    /** Reserved destroy method required by the Shizuku user-service host. */
    void destroy() = 16777114;

    /**
     * Start the TCP server if it is not already running. Idempotent: returns the
     * port the server is listening on.
     */
    int startServer() = 1;

    /** Stop the TCP server and tear down any active session/windows. */
    void stopServer() = 2;

    /** Install (or clear, with null) the callback used to reach the app process. */
    void setCallback(IDeckCallback cb) = 3;

    /**
     * Replace the paired-client set and identity the server should serve.
     * The app process owns persistence; the JSON is
     * {"deviceId":..,"deviceName":..,"clients":[{"clientId":..,"name":..,"macFp":..}],
     * "self":{"certPem":..,"keyP8":..}} (docs/design/e2ee.md §2/§6).
     */
    void setPairedClients(String json) = 4;

    /** Answer a pending pairing prompt shown to the user. */
    void respondPairing(String requestId, boolean allow) = 5;

    /** Human-readable diagnostics (uid/pid/server state). */
    String status() = 6;

    /**
     * Battery state pushed by the app process: the shell process' context cannot
     * receive ACTION_BATTERY_CHANGED, so the app relays it (and owns the value
     * that goes into `welcome` and the initial `state`).
     */
    void setBatteryState(int percent, boolean charging) = 7;

    /**
     * Keyguard state pushed by the app process, used only when the shell process
     * has no hidden window-manager listener (its broadcast fallback would not be
     * delivered either).
     */
    void setLockedState(boolean locked) = 8;

    /**
     * Share text with the Mac `mac` (its paired client id) and no other
     * (`share.text`, SHARE-39); null is for the only one connected. Blocks until
     * queued; returns a ShareStatus code (0 ok, 1 no session, 2 too large, 3 failed).
     */
    int shareText(String text, String mac) = 9;

    /**
     * Share a file with one Mac, named as in shareText (`share.file` + SHARE_DATA + `share.end`),
     * read from `data` until EOF. Blocks until the last byte is queued; returns a
     * ShareStatus code. The service closes its copy of `data`.
     */
    int shareFile(String name, String mime, in ParcelFileDescriptor data, String mac) = 10;

    /**
     * The phone's notification-listener grant. The Mac's `notify.enable` is the
     * only person-facing switch; this is the phone-side ability to honour it.
     * The app pushes it here whenever the grant changes, so the session answers
     * `notify.state` at once (a later grant turns forwarding on without another
     * Mac toggle).
     */
    void listenerAccess(boolean granted) = 11;

    /**
     * The notification listener, running in the app process, pushes what it
     * reads. `json` is one {"t":"notify.post"|"notify.remove"|"media.state"}
     * style map as built by NotifyEvents; dropped unless both gates are on.
     * `mac` is the client id of the one Mac it is for (the active set it asked
     * for, NOTIFY-32); null sends it to every Mac whose switch is on.
     */
    void pushDeviceEvent(String json, String mac) = 12;

    /**
     * The app's two connection gates (docs/PROTOCOL.md "Error codes"). The
     * server applies them before it starts listening and again on every
     * change; `allowConnections=false` drops the live session immediately.
     */
    void setGates(boolean allowConnections, boolean allowPairings) = 14;

    /**
     * Send a forwarded notification's own action on `displayId` (0 = the
     * phone's screen). The app process owns the id -> PendingIntent map and
     * passes the token here; `intent` is null for an unknown id. The shell
     * UID sends it because it owns the virtual display and may start
     * activities from the background (docs/design/notify.md).
     */
    void openNotification(String id, int displayId, in PendingIntent intent) = 15;

    /**
     * A staged drop's bytes for the trampoline (SHARE-17): an fd opened by the
     * shell for a bare name it staged for a pending SEND, or null for anything
     * else. The app cannot open the staged path itself.
     */
    ParcelFileDescriptor openStaged(String name) = 17;

    /**
     * The app's answer to `onClipImage` (SHARE-2/16): true only when its own
     * clipboard now holds the image. The server sends `clip.image.done` from it,
     * and answers false when no app is registered or none answers in 3 s.
     */
    void clipImageDone(String id, boolean ok) = 18;

    /**
     * Where the app's session is served (issue #287). Returns a RouteResult
     * code: 0 (SELF) when this service runs as shell and serves itself; 1
     * (ADOPTED) when this root service's UID-2000 child handed its binder to
     * the app's ShellAdoptProvider under `nonce`, which the app generated for
     * this call; 2-7 a closed refusal (no su, su refused, wrong uid, not
     * adopted, timeout, no APK). The nonce is never logged. A service built
     * before this method answers 0, which is right for one that runs as shell.
     */
    int routeShell(String nonce) = 19;

    /**
     * The "Send Page to Mac" Quick Settings tile (SHARE-24): read the webpage in
     * front on the phone's own screen (display 0) from its task's assist content,
     * check it (PageUrl) and send it as `share.text`. Refused while the phone is
     * locked or its screen is off; nothing is read while no Mac is connected.
     * Returns a PageShareStatus code (0 ok, 1 no session, 2 no page, 3 locked,
     * 4 failed). With several Macs connected it sends nothing and answers 6
     * (choose): `page[0]` is then the address for the app to send with
     * shareText to the Mac the person picks (SHARE-39). Logs only the code and
     * the time.
     */
    int shareFrontPage(out String[] page) = 20;

    /**
     * The home's "Share open webpage" switch (SHARE-25, PHONE-31): whether a
     * Mac's `page.front` may read the page in front on the phone's own screen.
     * Off until the app pushes its stored value (at bind, with the gates, and on
     * every flip). A live session hears `page.state` when the value changes.
     */
    void setPageReading(boolean on) = 21;

    /** The connected Macs' client ids, the one used last first (SHARE-39). */
    String[] connectedMacs() = 22;

    /**
     * PATH-56: one browser's connection, which the app made and proved. `end` is
     * this service's end of a socket pair that carries the session's plain bytes;
     * `fingerprint` is the browser's pin and `exporter` the 32 bytes its pairing
     * code is made from, null when it is not here to pair.
     */
    void handOver(in ParcelFileDescriptor end, in byte[] fingerprint, in byte[] exporter) = 23;
}
