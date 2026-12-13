package org.docsgrid.nomediaprobe;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.media.MediaScannerConnection;
import android.os.Bundle;
import android.os.Environment;
import android.provider.MediaStore;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.TreeSet;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

// Disposable emulator only. Never query as shell or as the fixture creator.
public final class Probe extends Activity {
    private static final String[] ROOTS = {"Download", "Documents", "Pictures",
            "Android/media/org.docsgrid.fixture", "DGShared"};
    private final File base = Environment.getExternalStorageDirectory();

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        run(getIntent());
    }
    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        run(intent);
    }

    private void walk(File dir, TreeSet<String> files) throws Exception {
        if (!dir.getCanonicalFile().equals(dir)) throw new Exception("unexpected link");
        File[] children = dir.listFiles();
        if (children == null) throw new Exception("cannot enumerate " + dir);
        for (File f : children) {
            if (f.isDirectory()) walk(f, files);
            else if (f.getName().equals(".nomedia") || f.getName().endsWith(".pdf")) {
                files.add(f.getPath().substring(base.getPath().length() + 1));
            }
        }
    }

    private JSONArray query(String where, String... args) throws Exception {
        TreeSet<String> paths = new TreeSet<>();
        try (Cursor c = getContentResolver().query(
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
                new String[]{"relative_path", "_display_name"}, where, args, null)) {
            if (c == null) throw new Exception("null cursor");
            while (c.moveToNext()) {
                String path = c.getString(0) + c.getString(1);
                for (String root : ROOTS) {
                    if (path.startsWith(root + "/DGProbe/")) paths.add(path);
                }
            }
        }
        return new JSONArray(paths);
    }

    private void run(Intent intent) {
        String id = intent.getStringExtra("id");
        if (id == null || !id.matches("[a-z0-9]+")) return;
        new Thread(() -> {
            JSONObject out = new JSONObject();
            try {
                if (!Environment.isExternalStorageManager()) throw new Exception("no all-files access");
                out.put("uid", android.os.Process.myUid());
                out.put("pid", android.os.Process.myPid());
                out.put("api", android.os.Build.VERSION.SDK_INT);
                TreeSet<String> files = new TreeSet<>();
                for (String root : ROOTS) walk(new File(base, root + "/DGProbe"), files);
                out.put("disk", new JSONArray(files));
                if (id.startsWith("scan")) {
                    String[] paths = new String[files.size()];
                    int i = 0;
                    for (String path : files) paths[i++] = new File(base, path).getPath();
                    CountDownLatch latch = new CountDownLatch(paths.length);
                    MediaScannerConnection.scanFile(this, paths, null,
                            (path, uri) -> latch.countDown());
                    out.put("callbacksComplete", latch.await(90, TimeUnit.SECONDS));
                }
                out.put("markers", query("_display_name = ?", ".nomedia"));
                out.put("pdfs", query("(mime_type = ? OR _display_name LIKE ?) AND is_trashed = 0",
                        "application/pdf", "%.pdf"));
            } catch (Throwable e) {
                try { out.put("error", e.toString()); } catch (Exception ignored) {}
            }
            try {
                File temp = new File(getFilesDir(), id + ".tmp");
                try (FileOutputStream stream = new FileOutputStream(temp)) {
                    stream.write(out.toString().getBytes(StandardCharsets.UTF_8));
                }
                if (!temp.renameTo(new File(getFilesDir(), id))) throw new Exception("publish");
            } catch (Exception e) { throw new RuntimeException(e); }
        }).start();
    }
}
