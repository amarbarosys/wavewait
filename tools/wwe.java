// wwe: energy rails of a phone without root, through the public power monitor service (Android 15+; the shell user
// holds ACCESS_FINE_POWER_MONITORS). Battery sysfs is closed to shell on the xiaomi; this reads the PMIC meters.
//   CLASSPATH=wwe.dex app_process /system/bin Wwe PERIOD_MS COUNT
// stdout TSV: header `ts_ms NAME:TYPE...` (monitor names), then one row per sample: boot ms of the reading, uWs per monitor.
// Build: javac -cp android.jar, then d8 (scripts/ww-energy does both).
import android.os.Bundle;
import android.os.IBinder;
import android.os.Parcelable;
import android.os.ResultReceiver;

class Wwe {  // not public: the file keeps the tools/ww*.EXT lowercase name
  static Bundle call(Object svc, String m, Class<?>[] sig, Object[] head) throws Exception {
    final Bundle[] out = new Bundle[1];
    ResultReceiver rr = new ResultReceiver(null) {
      @Override protected void onReceiveResult(int code, Bundle d) { synchronized (out) { out[0] = d == null ? new Bundle() : d; out.notify(); } }
    };
    Object[] args = new Object[head.length + 1];
    System.arraycopy(head, 0, args, 0, head.length); args[head.length] = rr;
    Class.forName("android.os.IPowerStatsService").getMethod(m, sig).invoke(svc, args);
    synchronized (out) { if (out[0] == null) out.wait(5000); }
    if (out[0] == null) { System.err.println("FAIL " + m + ": no reply in 5 s"); System.exit(1); }
    return out[0];
  }

  public static void main(String[] a) throws Exception {
    int period = a.length > 0 ? Integer.parseInt(a[0]) : 500, count = a.length > 1 ? Integer.parseInt(a[1]) : 1;
    IBinder b = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "powerstats");
    if (b == null) { System.err.println("FAIL service: powerstats not found"); System.exit(1); }
    Object svc = Class.forName("android.os.IPowerStatsService$Stub").getMethod("asInterface", IBinder.class).invoke(null, b);
    Bundle mb = call(svc, "getSupportedPowerMonitors", new Class<?>[] {ResultReceiver.class}, new Object[0]);
    Parcelable[] mons = mb.getParcelableArray("monitors");
    if (mons == null || mons.length == 0) { System.err.println("FAIL monitors: none (keys " + mb.keySet() + ")"); System.exit(1); }
    int[] idx = new int[mons.length];
    StringBuilder h = new StringBuilder("ts_ms");
    for (int i = 0; i < mons.length; i++) {
      Class<?> c = mons[i].getClass();
      idx[i] = c.getField("index").getInt(mons[i]);
      h.append('\t').append(c.getMethod("getName").invoke(mons[i])).append(':').append(c.getMethod("getType").invoke(mons[i]));
    }
    System.out.println(h);
    for (int n = 0; n < count; n++) {
      Bundle r = call(svc, "getPowerMonitorReadings", new Class<?>[] {int[].class, ResultReceiver.class}, new Object[] {idx});
      long[] e = r.getLongArray("energy"), t = r.getLongArray("timestamps");
      if (e == null || t == null) { System.err.println("FAIL readings: keys " + r.keySet()); System.exit(1); }
      StringBuilder s = new StringBuilder(Long.toString(t[0]));
      for (long v : e) s.append('\t').append(v);
      System.out.println(s); System.out.flush();
      if (n + 1 < count) Thread.sleep(period);
    }
    System.exit(0);
  }
}
