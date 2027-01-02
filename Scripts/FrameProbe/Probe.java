package dev.island.frameprobe;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;

// A repeatable vsync-driven workload. Motion follows elapsed time even when throttled.
public final class Probe extends Activity {
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        setContentView(new View(this) {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final long start = System.nanoTime();

            @Override protected void onDraw(Canvas canvas) {
                double t = (System.nanoTime() - start) * 1e-9;
                canvas.drawColor(0xff081728);
                canvas.translate(getWidth() / 2f, getHeight() / 2f);
                float unit = Math.min(getWidth(), getHeight()) / 40f;
                for (int ring = 1; ring <= 12; ring++) {
                    paint.setColor(ring % 2 == 0 ? 0xff62e4ce : 0xffffac63);
                    double phase = (ring % 2 == 0 ? t : -t) * (1 + ring * 0.05);
                    float radius = unit * 1.5f * ring;
                    for (int i = 0; i < ring * 4; i++) {
                        double angle = phase + i * Math.PI / (2 * ring);
                        canvas.drawCircle((float)Math.cos(angle) * radius,
                            (float)Math.sin(angle) * radius, unit * 0.45f, paint);
                    }
                }
                postInvalidateOnAnimation();
            }
        });
    }
}
