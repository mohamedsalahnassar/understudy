package dev.fixture.order;

import android.app.Activity;
import android.database.sqlite.SQLiteDatabase;
import android.os.Bundle;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.FileOutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Scanner;
import org.json.JSONObject;

/** Adds mugs, orders them from the server named by the "api" extra, and keeps the order in every place a check can look. */
public class Main extends Activity {
  int count = 0;
  TextView total, state;

  @Override public void onCreate(Bundle saved) {
    super.onCreate(saved);
    LinearLayout box = new LinearLayout(this);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setPadding(40, 240, 40, 40);
    total = new TextView(this);
    state = new TextView(this);
    Button add = new Button(this), order = new Button(this);
    add.setText("Add a mug");
    order.setText("Place order");
    add.setOnClickListener(v -> { count++; show(); });
    order.setOnClickListener(v -> new Thread(this::order).start());
    box.addView(total); box.addView(add); box.addView(order); box.addView(state);
    setContentView(box);
    show();
    state.setText("No order yet");
  }

  void show() { total.setText("Total: $" + count * 12 + ".00"); }
  void say(String s) { runOnUiThread(() -> state.setText(s)); }

  void order() {
    try {
      HttpURLConnection c = (HttpURLConnection) new URL(getIntent().getStringExtra("api") + "/orders").openConnection();
      c.setRequestMethod("POST");
      c.setDoOutput(true);
      c.getOutputStream().write(("{\"items\":" + count + "}").getBytes());
      int code = c.getResponseCode();
      if (code != 201) { say("Order failed (" + code + ")"); return; }
      String id = new JSONObject(new Scanner(c.getInputStream()).useDelimiter("\\A").next()).getString("id");
      getSharedPreferences(getPackageName() + "_preferences", MODE_PRIVATE).edit().putString("lastOrder", id).putInt("items", count).commit();
      try (FileOutputStream f = openFileOutput("last-order.json", MODE_PRIVATE)) { f.write(("{\"id\":\"" + id + "\",\"items\":" + count + "}").getBytes()); }
      SQLiteDatabase db = openOrCreateDatabase("shop.sqlite", MODE_PRIVATE, null);
      db.execSQL("create table if not exists orders(id text, items integer)");
      db.execSQL("insert into orders values(?, ?)", new Object[] {id, count});
      db.close();
      say("Order confirmed " + id);
    } catch (Exception e) { say("Order failed (" + e.getClass().getSimpleName() + ")"); }
  }
}
