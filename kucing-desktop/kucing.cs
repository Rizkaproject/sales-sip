// Kucing desktop: kucing oranye yang jalan-jalan di atas taskbar Windows,
// ikut "mengetik" saat Anda mengetik, bisa dielus, diajak kejar-kejaran dan main bola.
// Ditulis dengan C# 5 supaya bisa dikompilasi oleh PowerShell 5.1 bawaan Windows (Add-Type).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

// ---------------------------------------------------------------- pose (posisi tubuh)
public class Pose
{
    public string kind = "stand";   // stand, sit, loaf, crouch, jump
    public double walk;             // fase langkah (radian)
    public double stride;           // 0 diam, 1 jalan, 1.7 lari
    public double bob;              // naik-turun badan / napas
    public double tail;             // fase ayunan ekor
    public double blink = 1;        // 1 mata terbuka, 0 tertutup
    public int eyes;                // 0 biasa, 1 tidur, 2 senang (^^), 3 kaget
    public double lookX, lookY;     // arah lirikan -1..1
    public bool mouth;              // mulut terbuka (meong)
    public bool laptop;             // sedang mengetik
    public double tapL, tapR;       // angkat kaki saat mengetik 0..1
    public double wiggle;           // goyang pantat sebelum menerkam
    public double tilt;             // kemiringan badan (derajat)
    public double headTilt;
}

// ---------------------------------------------------------------- gambar kucing
public static class CatArt
{
    public const float W = 260, H = 200, GY = 192;   // kanvas & garis lantai

    delegate void Part(Graphics g, float d, Brush ov);

    static readonly Color OL = Color.FromArgb(104, 48, 16);
    static readonly Color ORA = Color.FromArgb(244, 146, 48);
    static readonly Color ORA_T = Color.FromArgb(253, 186, 96);
    static readonly Color ORA_D = Color.FromArgb(214, 116, 38);
    static readonly Color STRIPE = Color.FromArgb(200, 202, 96, 22);
    static readonly Color CREAM = Color.FromArgb(255, 245, 228);
    static readonly Color PINK = Color.FromArgb(246, 152, 164);

    static Brush bOra, bOraD, bCream, bOL, bPink;

    // Gambar grup bagian tubuh: dulu semua bagian diperbesar dengan warna garis luar,
    // lalu diisi warnanya. Hasilnya garis luar menyatu tanpa garis di sambungan.
    static void Group(Graphics g, params Part[] parts)
    {
        foreach (Part p in parts) if (p != null) p(g, 2.3f, bOL);
        foreach (Part p in parts) if (p != null) p(g, 0f, null);
    }

    static void Circ(Graphics g, float d, Brush ov, Brush b, float cx, float cy, float r)
    {
        g.FillEllipse(ov ?? b, cx - r - d, cy - r - d, 2 * (r + d), 2 * (r + d));
    }

    static void Ell(Graphics g, float d, Brush ov, Brush b, float cx, float cy, float rx, float ry, float deg)
    {
        GraphicsState st = g.Save();
        g.TranslateTransform(cx, cy);
        g.RotateTransform(deg);
        g.FillEllipse(ov ?? b, -rx - d, -ry - d, 2 * (rx + d), 2 * (ry + d));
        g.Restore(st);
    }

    static void Cap(Graphics g, float d, Brush ov, Brush b, float x1, float y1, float x2, float y2, float r)
    {
        using (Pen pen = new Pen(ov ?? b, 2 * (r + d)))
        {
            pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round;
            g.DrawLine(pen, x1, y1, x2, y2);
        }
    }

    static void Poly(Graphics g, float d, Brush ov, Brush b, PointF[] pts)
    {
        g.FillPolygon(ov ?? b, pts);
        using (Pen pen = new Pen(ov ?? b, 2 * d + 1.2f))
        {
            pen.LineJoin = LineJoin.Round;
            g.DrawPolygon(pen, pts);
        }
    }

    static PointF[] P(float ox, float oy, params float[] xy)
    {
        PointF[] r = new PointF[xy.Length / 2];
        for (int i = 0; i < r.Length; i++) r[i] = new PointF(ox + xy[2 * i], oy + xy[2 * i + 1]);
        return r;
    }

    public static void Draw(Graphics g, Pose p)
    {
        bOra = new LinearGradientBrush(new PointF(0, 80), new PointF(0, 195), ORA_T, ORA);
        bOraD = new SolidBrush(ORA_D);
        bCream = new SolidBrush(CREAM);
        bOL = new SolidBrush(OL);
        bPink = new SolidBrush(PINK);
        try
        {
            GraphicsState st = g.Save();
            if (p.tilt != 0) { g.TranslateTransform(125, 165); g.RotateTransform((float)p.tilt); g.TranslateTransform(-125, -165); }
            // bayangan
            using (Brush sh = new SolidBrush(Color.FromArgb(p.kind == "jump" ? 0 : 45, 0, 0, 0)))
                g.FillEllipse(sh, 62, GY - 6, 140, 10);
            if (p.kind == "sit") Sit(g, p);
            else if (p.kind == "loaf") Loaf(g, p);
            else Stand(g, p);
            g.Restore(st);
        }
        finally
        {
            bOra.Dispose(); bOraD.Dispose(); bCream.Dispose(); bOL.Dispose(); bPink.Dispose();
        }
    }

    // ---------- ekor: deretan lingkaran bulat sepanjang lengkung, belang tiap beberapa ruas
    static Part Tail(PointF[] pts, float r0, float r1)
    {
        return delegate (Graphics g, float d, Brush ov)
        {
            for (int i = 0; i < pts.Length; i++)
            {
                float t = i / (float)(pts.Length - 1);
                Brush b = (i % 6 == 3 || i % 6 == 4) ? bOraD : bOra;
                Circ(g, d, ov, b, pts[i].X, pts[i].Y, r0 + (r1 - r0) * t);
            }
        };
    }

    static Part Leg(float tx, float ty, float fx, float fy, float r, bool far)
    {
        return delegate (Graphics g, float d, Brush ov)
        {
            Cap(g, d, ov, far ? bOraD : bOra, tx, ty, fx, fy - 2, r);
            Ell(g, d, ov, bCream, fx + 2, fy, r + 2.5f, r * 0.72f, 0);
        };
    }

    // ---------- berdiri / jalan / lari / menerkam / lompat
    static void Stand(Graphics g, Pose p)
    {
        float b = (float)p.bob;
        bool crouch = p.kind == "crouch", jump = p.kind == "jump";
        float frontY = crouch ? 12 : 0, hipY = crouch ? 2 : 0;
        float wig = (float)(Math.Sin(p.wiggle) * (crouch ? 3 : 0));
        float sx = 155, hx = 90 + wig;             // bahu & pinggul
        float sy = 149 + b + frontY, hy = 149 + b + hipY;

        // ekor
        float sway = (float)Math.Sin(p.tail);
        int n = 22;
        PointF[] tp = new PointF[n];
        for (int i = 0; i < n; i++)
        {
            float t = i / (float)(n - 1);
            float tx, ty;
            if (crouch) { tx = hx - 22 - 40 * t; ty = hy - 10 - 22 * t * t + 5 * (float)Math.Sin(t * 4 + p.wiggle * 2) * t; }
            else if (jump) { tx = hx - 22 - 42 * t; ty = hy - 8 - 30 * t * t; }
            else
            {
                tx = hx - 22 - 16 * (float)Math.Sin(t * 1.9) + sway * t * t * 12 + 12 * t * t * t * t;
                ty = hy - 14 - 74 * t + 4 * t * t * t;
            }
            tp[i] = new PointF(tx, ty);
        }

        // kaki: (bahu/pinggul, fase)
        float L = GY - 6;
        Func<float, float, double, bool, Part> mkLeg = delegate (float topX, float topY, double off, bool far)
        {
            float fx, fy;
            if (jump)
            {
                double a = (topX > 120 ? 0.9 : -0.9) * Math.Min(1, p.stride);
                fx = topX + (float)(Math.Sin(a) * 30); fy = topY + (float)(Math.Cos(a) * 30);
            }
            else
            {
                double ph = p.walk + off;
                double a = p.stride * 0.45 * Math.Sin(ph);
                float lift = (float)(Math.Min(1.2, p.stride) * Math.Max(0, Math.Cos(ph)) * 8);
                fx = topX + (float)(Math.Sin(a) * (L - topY)); fy = L - lift;
            }
            return Leg(topX, topY, fx, fy, far ? 6.5f : 7.5f, far);
        };

        Part farF = mkLeg(sx - 10, sy, Math.PI, true);
        Part farB = mkLeg(hx - 8, hy, 0, true);
        Part nearF = mkLeg(sx, sy + 2, 0, false);
        Part nearB = mkLeg(hx + 2, hy + 2, Math.PI, false);

        Group(g, Tail(tp, 8.5f, 9.5f), farF, farB);

        Part body = delegate (Graphics gg, float d, Brush ov)
        {
            Circ(gg, d, ov, bOra, hx, hy - 8, 27);
            Ell(gg, d, ov, bOra, (sx + hx) / 2, (sy + hy) / 2 - 8, 50, 26, (float)((sy - hy) * 0.5));
            Circ(gg, d, ov, bOra, sx + 2, sy - 12, 25);
            // bulu dada
            Poly(gg, d, ov, bCream, P(sx + 10, sy + 2, 0, -8, 10, 6, 2, 3, 4, 12, -6, 6, -10, 12, -12, 0));
        };
        Part belly = delegate (Graphics gg, float d, Brush ov)
        {
            if (ov != null) return;
            Ell(gg, 0, null, bCream, (sx + hx) / 2 + 4, (sy + hy) / 2 + 10, 34, 10, 0);
            Circ(gg, 0, null, bCream, sx + 10, sy - 8, 15);
        };
        Group(g, body, nearB, nearF, belly);

        // belang badan
        using (GraphicsPath clip = new GraphicsPath())
        {
            clip.AddEllipse(hx - 27, hy - 35, 54, 54);
            clip.AddEllipse((sx + hx) / 2 - 50, (sy + hy) / 2 - 34, 100, 52);
            GraphicsState st = g.Save();
            g.SetClip(clip);
            using (Pen sp = new Pen(STRIPE, 6.5f))
            {
                sp.StartCap = LineCap.Round; sp.EndCap = LineCap.Round;
                for (int i = 0; i < 4; i++)
                {
                    float x0 = hx - 6 + i * 20;
                    float y0 = hy - 38 + (sy - hy) * i / 4f;
                    g.DrawBezier(sp, x0, y0, x0 - 4, y0 + 10, x0 - 8, y0 + 16, x0 - 14, y0 + 22);
                }
            }
            g.Restore(st);
        }

        float hdx = sx + 18, hdy = sy - 42 + (crouch ? 6 : 0);
        Head(g, p, hdx, hdy, (float)p.headTilt + (crouch ? 4 : 0));
    }

    // ---------- duduk (juga untuk mengetik & dielus)
    static void Sit(Graphics g, Pose p)
    {
        float b = (float)p.bob;
        float sway = (float)Math.Sin(p.tail);
        int n = 20;
        PointF[] tp = new PointF[n];
        for (int i = 0; i < n; i++)
        {
            float t = i / (float)(n - 1);
            float lift = t > 0.7f ? (t - 0.7f) * (t - 0.7f) * 260 * (0.55f + 0.45f * sway) : 0;
            tp[i] = new PointF(84 + 92 * t, GY - 8 - 6 * (float)Math.Sin(t * 3.1) - lift);
        }

        Part farLeg, nearLeg;
        if (p.laptop)
        {
            farLeg = Leg(141, 150 + b, 168, 179 - (float)p.tapL * 10, 5.8f, true);
            nearLeg = Leg(151, 152 + b, 180, 181 - (float)p.tapR * 10, 6.5f, false);
        }
        else
        {
            farLeg = Leg(141, 150 + b, 143, GY - 5, 6.5f, true);
            nearLeg = Leg(151, 152 + b, 154, GY - 5, 7.5f, false);
        }

        Group(g, Tail(tp, 8f, 8.5f), p.laptop ? null : farLeg);

        Part body = delegate (Graphics gg, float d, Brush ov)
        {
            Ell(gg, d, ov, bOra, 108, 166 + b * 0.5f, 34, 25, 0);              // paha belakang
            Ell(gg, d, ov, bOra, 131, 138 + b, 27, 40, 14);                    // badan tegak
            Ell(gg, d, ov, bCream, 124, GY - 4, 15, 5, 0);                     // telapak belakang
            Poly(gg, d, ov, bCream, P(150, 160 + b, 0, -10, 8, 0, 2, 2, 4, 10, -4, 6, -8, 10, -10, 0));
        };
        Part chest = delegate (Graphics gg, float d, Brush ov)
        {
            if (ov != null) return;
            Ell(gg, 0, null, bCream, 145, 140 + b, 13, 26, 14);
        };
        if (p.laptop) Group(g, body, chest);
        else Group(g, body, nearLeg, chest);

        // belang paha
        using (GraphicsPath clip = new GraphicsPath())
        {
            clip.AddEllipse(74, 141 + b * 0.5f, 68, 50);
            GraphicsState st = g.Save();
            g.SetClip(clip);
            using (Pen sp = new Pen(STRIPE, 6))
            {
                sp.StartCap = LineCap.Round; sp.EndCap = LineCap.Round;
                for (int i = 0; i < 3; i++)
                    g.DrawArc(sp, 86 + i * 7, 150 + i * 7 + b * 0.5f, 44 - i * 10, 36 - i * 8, 190, 120);
            }
            g.Restore(st);
        }

        if (p.laptop) Laptop(g);
        if (p.laptop) Group(g, farLeg, nearLeg);

        Head(g, p, 150, 92 + b, (float)p.headTilt);
    }

    static void Laptop(Graphics g)
    {
        using (Brush dark = new SolidBrush(Color.FromArgb(70, 74, 92)))
        using (Brush top = new SolidBrush(Color.FromArgb(178, 184, 200)))
        using (Brush keys = new SolidBrush(Color.FromArgb(120, 126, 145)))
        using (Pen scr = new Pen(Color.FromArgb(70, 74, 92), 5))
        using (Pen lit = new Pen(Color.FromArgb(150, 170, 220, 255), 2.5f))
        {
            scr.StartCap = LineCap.Round; scr.EndCap = LineCap.Round;
            g.DrawLine(scr, 228, GY - 4, 240, 140);
            g.DrawLine(lit, 225, GY - 8, 236, 144);
            g.FillPolygon(dark, new PointF[] { new PointF(160, GY - 7), new PointF(232, GY - 7), new PointF(234, GY), new PointF(158, GY) });
            g.FillPolygon(top, new PointF[] { new PointF(162, GY - 9), new PointF(230, GY - 9), new PointF(232, GY - 6), new PointF(160, GY - 6) });
            for (int i = 0; i < 6; i++) g.FillRectangle(keys, 168 + i * 10, GY - 8.5f, 7, 1.6f);
        }
    }

    // ---------- tidur meringkuk
    static void Loaf(Graphics g, Pose p)
    {
        float b = (float)p.bob;
        int n = 20;
        PointF[] tp = new PointF[n];
        for (int i = 0; i < n; i++)
        {
            float t = i / (float)(n - 1);
            tp[i] = new PointF(74 + 100 * t, GY - 7 - 4 * (float)Math.Sin(t * 3.1));
        }
        Group(g, Tail(tp, 7.5f, 8f));
        Part body = delegate (Graphics gg, float d, Brush ov)
        {
            Ell(gg, d, ov, bOra, 118, 167 - b, 56, 24 + b, 0);
            Ell(gg, d, ov, bCream, 168, GY - 5, 13, 5.5f, 0);
        };
        Group(g, body);
        using (GraphicsPath clip = new GraphicsPath())
        {
            clip.AddEllipse(62, 143 - 2 * b, 112, 48 + 2 * b);
            GraphicsState st = g.Save();
            g.SetClip(clip);
            using (Pen sp = new Pen(STRIPE, 6.5f))
            {
                sp.StartCap = LineCap.Round; sp.EndCap = LineCap.Round;
                for (int i = 0; i < 4; i++)
                {
                    float x0 = 84 + i * 20;
                    g.DrawBezier(sp, x0, 140, x0 - 3, 150, x0 - 6, 156, x0 - 10, 162);
                }
            }
            g.Restore(st);
        }
        Head(g, p, 168, 160 - b * 0.5f, 10 + (float)p.headTilt);
    }

    // ---------- kepala (sedikit menghadap ke depan supaya kedua mata terlihat)
    static void Head(Graphics g, Pose p, float x, float y, float tiltDeg)
    {
        GraphicsState st = g.Save();
        g.TranslateTransform(x, y);
        g.RotateTransform(tiltDeg);

        Part shape = delegate (Graphics gg, float d, Brush ov)
        {
            Poly(gg, d, ov, bOra, P(0, 0, -31, -10, -25, -44, -5, -24));
            Poly(gg, d, ov, bOra, P(0, 0, 6, -25, 27, -44, 32, -9));
            Ell(gg, d, ov, bOra, 0, 0, 34, 28, 0);
            Poly(gg, d, ov, bOra, P(0, 0, -30, 0, -41, 7, -31, 9, -39, 17, -25, 17));
            Poly(gg, d, ov, bOra, P(0, 0, 30, 0, 41, 7, 31, 9, 39, 17, 25, 17));
        };
        Part face = delegate (Graphics gg, float d, Brush ov)
        {
            if (ov != null) return;
            Ell(gg, 0, null, bCream, 3, 14, 16, 10.5f, 0);
            Ell(gg, 0, null, bCream, 3, 21, 11, 6, 0);
            gg.FillPolygon(bPink, P(0, 0, -25, -16, -22, -36, -11, -23));
            gg.FillPolygon(bPink, P(0, 0, 11, -23, 24, -36, 27, -14));
        };
        Group(g, shape, face);

        using (Pen sp = new Pen(STRIPE, 3.6f))
        {
            sp.StartCap = LineCap.Round; sp.EndCap = LineCap.Round;
            g.DrawLine(sp, -9, -25, -7, -16);
            g.DrawLine(sp, 0, -27, 0, -18);
            g.DrawLine(sp, 9, -25, 7, -16);
            g.DrawLine(sp, -31, -4, -22, -2);
            g.DrawLine(sp, 32, -4, 23, -2);
        }

        using (Brush blush = new SolidBrush(Color.FromArgb(p.eyes == 2 ? 150 : 80, 255, 120, 140)))
        {
            g.FillEllipse(blush, -27, 5, 12, 7);
            g.FillEllipse(blush, 20, 5, 12, 7);
        }

        Eye(g, p, -11, -2);
        Eye(g, p, 15, -2);

        // hidung, mulut, kumis
        using (Brush nose = new SolidBrush(Color.FromArgb(236, 112, 128)))
            g.FillPolygon(nose, P(0, 0, -0.5f, 7, 7.5f, 7, 3.5f, 11.5f));
        using (Pen mp = new Pen(OL, 1.4f))
        {
            mp.StartCap = LineCap.Round; mp.EndCap = LineCap.Round;
            if (p.mouth)
            {
                using (Brush m = new SolidBrush(Color.FromArgb(150, 50, 50)))
                    g.FillEllipse(m, -1, 13, 9, 9);
                using (Brush tg = new SolidBrush(PINK))
                    g.FillEllipse(tg, 0.5f, 17, 6, 4.5f);
            }
            else
            {
                g.DrawLine(mp, 3.5f, 11.5f, 3.5f, 14);
                g.DrawArc(mp, -2.5f, 11, 6, 5, 0, 160);
                g.DrawArc(mp, 3.5f, 11, 6, 5, 20, 160);
            }
        }
        using (Pen wp = new Pen(Color.FromArgb(150, OL), 1))
        {
            g.DrawLine(wp, -8, 13, -36, 8);
            g.DrawLine(wp, -8, 16, -36, 18);
            g.DrawLine(wp, 15, 13, 44, 8);
            g.DrawLine(wp, 15, 16, 44, 18);
        }
        g.Restore(st);
    }

    static void Eye(Graphics g, Pose p, float cx, float cy)
    {
        using (Pen lid = new Pen(OL, 2.2f))
        {
            lid.StartCap = LineCap.Round; lid.EndCap = LineCap.Round;
            if (p.eyes == 1) { g.DrawArc(lid, cx - 6, cy - 4, 12, 8, 20, 140); return; }   // tidur
            if (p.eyes == 2) { g.DrawArc(lid, cx - 6, cy - 3, 12, 9, 200, 140); return; }  // senang ^^
            if (p.blink < 0.25) { g.DrawLine(lid, cx - 6, cy + 1, cx + 6, cy + 1); return; }
        }
        float big = p.eyes == 3 ? 1.15f : 1f;
        float rx = 7.5f * big, ry = 9f * (float)p.blink * big;
        using (Brush ol = new SolidBrush(OL)) g.FillEllipse(ol, cx - rx - 1.6f, cy - ry - 1.6f, 2 * rx + 3.2f, 2 * ry + 3.2f);
        using (Brush ir = new LinearGradientBrush(new PointF(0, cy - ry - 1), new PointF(0, cy + ry + 1),
               Color.FromArgb(120, 176, 40), Color.FromArgb(196, 228, 90)))
            g.FillEllipse(ir, cx - rx, cy - ry, 2 * rx, 2 * ry);
        float px = cx + (float)p.lookX * 2.8f, py = cy + (float)p.lookY * 2.6f;
        float prx = p.eyes == 3 ? 4.5f : 3.6f, pry = 6.5f * (float)p.blink * big;
        using (Brush pu = new SolidBrush(Color.FromArgb(34, 28, 22))) g.FillEllipse(pu, px - prx, py - pry, 2 * prx, 2 * pry);
        using (Brush hl = new SolidBrush(Color.White))
        {
            g.FillEllipse(hl, cx - 5f, cy - 6f * (float)p.blink, 4.6f, 4.6f * (float)Math.Max(0.4, p.blink));
            g.FillEllipse(hl, cx + 1.5f, cy + 2f, 2f, 2f);
        }
    }
}

// ---------------------------------------------------------------- jendela tembus pandang (alpha per titik)
public class LayeredForm : Form
{
    [StructLayout(LayoutKind.Sequential)] struct PT { public int x, y; public PT(int a, int b) { x = a; y = b; } }
    [StructLayout(LayoutKind.Sequential)] struct SZ { public int cx, cy; public SZ(int a, int b) { cx = a; cy = b; } }
    [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BLEND { public byte op, flags, alpha, format; }
    [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, ref PT pos, ref SZ size, IntPtr src, ref PT srcPos, int key, ref BLEND bl, int flags);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);

    public LayeredForm()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        TopMost = true;
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x80000 | 0x80 | 0x08000000 | 0x8;   // LAYERED, TOOLWINDOW, NOACTIVATE, TOPMOST
            return cp;
        }
    }

    bool win32 = true;

    public void Tampilkan(Bitmap bmp, int x, int y)
    {
        if (!win32) return;
        try { TampilkanWin32(bmp, x, y); }
        catch (EntryPointNotFoundException) { win32 = false; }
        catch (DllNotFoundException) { win32 = false; }
    }

    void TampilkanWin32(Bitmap bmp, int x, int y)
    {
        IntPtr screen = GetDC(IntPtr.Zero);
        IntPtr mem = CreateCompatibleDC(screen);
        IntPtr hb = IntPtr.Zero, old = IntPtr.Zero;
        try
        {
            hb = bmp.GetHbitmap(Color.FromArgb(0));
            old = SelectObject(mem, hb);
            PT pos = new PT(x, y), src = new PT(0, 0);
            SZ size = new SZ(bmp.Width, bmp.Height);
            BLEND bl = new BLEND(); bl.op = 0; bl.flags = 0; bl.alpha = 255; bl.format = 1;
            UpdateLayeredWindow(Handle, screen, ref pos, ref size, mem, ref src, 0, ref bl, 2);
        }
        finally
        {
            if (old != IntPtr.Zero) SelectObject(mem, old);
            if (hb != IntPtr.Zero) DeleteObject(hb);
            DeleteDC(mem);
            ReleaseDC(IntPtr.Zero, screen);
        }
    }

    public void PalingAtas()
    {
        try { SetWindowPos(Handle, new IntPtr(-1), 0, 0, 0, 0, 0x1 | 0x2 | 0x10); }
        catch (Exception) { }
    }
}

// ---------------------------------------------------------------- bola benang
public class BolaForm : LayeredForm
{
    public double x, y, vx, vy, spin;   // x,y = titik tengah bola (layar)
    public double r;
    public bool dipegang;
    readonly Bitmap bmp;
    readonly float s;
    readonly List<PointF> jejak = new List<PointF>();
    readonly List<int> jejakT = new List<int>();
    Point offset;

    public BolaForm(float scale)
    {
        s = scale;
        r = 13 * s;
        int size = (int)Math.Ceiling(34 * s);
        bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        MouseDown += delegate (object o, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            dipegang = true; vx = vy = 0;
            offset = new Point(Cursor.Position.X - (int)x, Cursor.Position.Y - (int)y);
            jejak.Clear(); jejakT.Clear();
        };
        MouseMove += delegate (object o, MouseEventArgs e)
        {
            if (!dipegang) return;
            x = Cursor.Position.X - offset.X; y = Cursor.Position.Y - offset.Y;
            jejak.Add(new PointF((float)x, (float)y)); jejakT.Add(Environment.TickCount);
            if (jejak.Count > 6) { jejak.RemoveAt(0); jejakT.RemoveAt(0); }
        };
        MouseUp += delegate (object o, MouseEventArgs e)
        {
            if (!dipegang) return;
            dipegang = false;
            if (jejak.Count >= 2)
            {
                double dt = Math.Max(1, jejakT[jejakT.Count - 1] - jejakT[0]) / 33.0;   // dalam tick
                vx = (jejak[jejak.Count - 1].X - jejak[0].X) / dt;
                vy = (jejak[jejak.Count - 1].Y - jejak[0].Y) / dt;
                double max = 30 * s;
                vx = Math.Max(-max, Math.Min(max, vx)); vy = Math.Max(-max, Math.Min(max, vy));
            }
        };
    }

    public void Gambar()
    {
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Transparent);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.ScaleTransform(s, s);
            g.TranslateTransform(17, 17);
            g.RotateTransform((float)spin);
            using (Brush ol = new SolidBrush(Color.FromArgb(120, 30, 60))) g.FillEllipse(ol, -14.5f, -14.5f, 29, 29);
            using (Brush f = new LinearGradientBrush(new PointF(0, -13), new PointF(0, 13), Color.FromArgb(255, 150, 190), Color.FromArgb(226, 80, 140)))
                g.FillEllipse(f, -13, -13, 26, 26);
            using (Pen ln = new Pen(Color.FromArgb(200, 255, 205, 225), 1.6f))
            {
                g.DrawArc(ln, -16, -9, 26, 20, 280, 140);
                g.DrawArc(ln, -9, -16, 20, 28, 330, 120);
                g.DrawArc(ln, -4, -12, 22, 26, 120, 130);
                g.DrawArc(ln, -14, -2, 26, 18, 190, 110);
            }
            using (Pen th = new Pen(Color.FromArgb(226, 80, 140), 1.6f))
                g.DrawBezier(th, 10, 9, 15, 13, 13, 16, 16, 17);
        }
        int size = bmp.Width;
        Tampilkan(bmp, (int)(x - size / 2.0), (int)(y - size / 2.0));
    }
}

// ---------------------------------------------------------------- partikel (hati, zz, !, nada)
class Partikel
{
    public float x, y, vx, vy; public int life, max; public string jenis;
}

// ---------------------------------------------------------------- jendela kucing
public class KucingForm : LayeredForm
{
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUT li);

    const int TICK = 33;                 // ±30 gambar per detik
    readonly float s;                    // skala layar
    readonly Bitmap canvas;
    readonly Timer timer = new Timer();
    readonly Random rnd = new Random();
    readonly NotifyIcon tray = new NotifyIcon();
    readonly Pose pose = new Pose();
    readonly List<Partikel> partikel = new List<Partikel>();

    string state = "fall";
    int dir = 1, left, tick, stateTick;
    double x, y, vx, vy;
    double blinkT = 1; int nextBlink = 60;

    // fitur
    bool ikutKetik = true;
    int kejarSampai;                     // mode kejar kursor sampai waktu ini
    BolaForm bola;
    string bubble = ""; int bubbleSampai;

    // ketikan: hanya membaca WAKTU input terakhir, bukan tombol apa yang ditekan
    uint lastInput; Point lastCursor; int lastKey = -100000; int tapCount; double tap;

    // drag & elus
    bool mouseDown, moved; Point downScreen; Point downOffset;
    int lastMX = int.MinValue, lastSign; readonly List<int> elusT = new List<int>(); int elusSampai;

    public static void Mulai()
    {
        try { SetProcessDPIAware(); } catch { }
        Application.EnableVisualStyles();
        Application.Run(new KucingForm());
    }

    public KucingForm()
    {
        float dpi = 96f;
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) dpi = g.DpiX;
        s = (float)Math.Round(dpi / 96f * 0.85, 2);
        canvas = new Bitmap((int)(CatArt.W * s), (int)(CatArt.H * s), PixelFormat.Format32bppArgb);

        Text = "Kucing";
        Size = canvas.Size;
        MouseDown += OnDown;
        MouseMove += OnMove;
        MouseUp += OnUp;
        ContextMenuStrip = BuatMenu(true);
        tray.ContextMenuStrip = BuatMenu(false);
        tray.Text = "Kucing desktop (klik kanan untuk menu)";
        tray.Icon = BuatIkon();
        tray.Visible = true;
        tray.MouseDoubleClick += delegate { Panggil(); };

        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        x = wa.Left + rnd.Next(Math.Max(1, wa.Width - Width));
        y = wa.Top - Height;
        Location = new Point((int)x, (int)y);

        lastInput = WaktuInput();
        lastCursor = Cursor.Position;

        timer.Interval = TICK;
        timer.Tick += OnTick;
        timer.Start();
    }

    Icon BuatIkon()
    {
        using (Bitmap b = new Bitmap(64, 64, PixelFormat.Format32bppArgb))
        using (Graphics g = Graphics.FromImage(b))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.ScaleTransform(0.55f, 0.55f);
            g.TranslateTransform(-90, -58);
            Pose ip = new Pose(); ip.kind = "sit";
            CatArt.Draw(g, ip);
            return Icon.FromHandle(b.GetHicon());
        }
    }

    ContextMenuStrip BuatMenu(bool utama)
    {
        ContextMenuStrip m = new ContextMenuStrip();
        ToolStripMenuItem kejar = new ToolStripMenuItem("Main kejar-kejaran (kursor)", null, delegate { ToggleKejar(); });
        ToolStripMenuItem bl = new ToolStripMenuItem("Main bola benang", null, delegate { ToggleBola(); });
        ToolStripMenuItem kt = new ToolStripMenuItem("Ikut mengetik", null, delegate { ikutKetik = !ikutKetik; });
        m.Items.Add(kejar);
        m.Items.Add(bl);
        m.Items.Add(new ToolStripSeparator());
        m.Items.Add("Jalan", null, delegate { Ganti("walk"); });
        m.Items.Add("Duduk", null, delegate { Ganti("sit"); });
        m.Items.Add("Tidur", null, delegate { Ganti("sleep"); });
        m.Items.Add(kt);
        if (!utama) m.Items.Add("Panggil ke sini", null, delegate { Panggil(); });
        m.Items.Add(new ToolStripSeparator());
        m.Items.Add("Keluar", null, delegate { Keluar(); });
        m.Opening += delegate
        {
            kejar.Checked = Environment.TickCount < kejarSampai;
            bl.Checked = bola != null;
            kt.Checked = ikutKetik;
        };
        return m;
    }

    void Keluar()
    {
        timer.Stop();
        tray.Visible = false;
        tray.Dispose();
        if (bola != null) bola.Close();
        Application.Exit();
    }

    void Panggil()
    {
        Rectangle wa = Screen.FromPoint(Cursor.Position).WorkingArea;
        x = Math.Max(wa.Left, Math.Min(wa.Right - Width, Cursor.Position.X - Width / 2));
        y = wa.Top - Height; vx = vy = 0;
        state = "fall";
    }

    void ToggleKejar()
    {
        if (Environment.TickCount < kejarSampai) { kejarSampai = 0; Ganti("sit"); return; }
        kejarSampai = Environment.TickCount + 60000;
        Bicara("Ayo main!", 1500);
        Ganti("walk");
    }

    void ToggleBola()
    {
        if (bola != null) { bola.Close(); bola = null; Ganti("sit"); return; }
        bola = new BolaForm(s);
        bola.x = CatX() + dir * 70 * s;
        bola.y = y + 20 * s;
        bola.vx = dir * 3 * s; bola.vy = -6 * s;
        bola.Show();
        bola.Gambar();
        bola.MouseUp += delegate { Ganti("bola"); };
        Ganti("bola");
    }

    // ------------------------------------------------ posisi
    double CatX() { return x + 130 * s; }                          // tengah badan
    double FrontX() { return x + (dir > 0 ? 205 : 55) * s; }       // ujung hidung
    Rectangle Area() { return Screen.FromPoint(new Point((int)CatX(), (int)(y + Height / 2))).WorkingArea; }
    double Lantai() { return Area().Bottom - (CatArt.GY + 1) * s; }

    void Ganti(string st)
    {
        state = st; stateTick = 0;
        if (st == "walk") { left = 60 + rnd.Next(200); if (rnd.Next(2) == 0) dir = -dir; }
        else if (st == "sit") left = 60 + rnd.Next(200);
        else if (st == "sleep") left = 300 + rnd.Next(700);
        else left = 0;
    }

    void Pilih()
    {
        if (Environment.TickCount < kejarSampai) { Ganti("kejar"); return; }
        if (bola != null) { Ganti("bola"); return; }
        int r = rnd.Next(100);
        if (r < 50) Ganti("walk");
        else if (r < 85) Ganti("sit");
        else Ganti("sleep");
    }

    void Bicara(string teks, int ms) { bubble = teks; bubbleSampai = Environment.TickCount + ms; }

    void Tambah(string jenis, float px, float py)
    {
        Partikel p = new Partikel();
        p.jenis = jenis; p.x = px; p.y = py;
        p.vx = (float)(rnd.NextDouble() - 0.5) * 0.6f; p.vy = -0.9f - (float)rnd.NextDouble() * 0.5f;
        p.max = p.life = jenis == "z" ? 55 : 40;
        partikel.Add(p);
    }

    // ------------------------------------------------ deteksi mengetik
    bool ketikBisa = true;

    uint WaktuInput()
    {
        if (!ketikBisa) return 0;
        try
        {
            LASTINPUT li = new LASTINPUT(); li.cbSize = (uint)Marshal.SizeOf(li);
            return GetLastInputInfo(ref li) ? li.dwTime : lastInput;
        }
        catch (Exception) { ketikBisa = false; return 0; }   // fitur ketik dimatikan, kucing tetap jalan
    }

    void CekKetik(int now)
    {
        uint t = WaktuInput();
        if (!ketikBisa) return;
        Point c = Cursor.Position;
        if (t != lastInput)
        {
            // Ada input baru. Kalau kursor tidak bergerak dan tombol mouse tidak ditekan, berarti keyboard.
            if (c == lastCursor && Control.MouseButtons == MouseButtons.None)
            {
                lastKey = now; tapCount++; tap = 1;
            }
            lastInput = t;
        }
        lastCursor = c;
    }

    bool SedangMengetik(int now) { return ikutKetik && now - lastKey < 2500; }

    // ------------------------------------------------ satu langkah animasi
    void OnTick(object sender, EventArgs e)
    {
        int now = Environment.TickCount;
        tick++; stateTick++;
        if (tick % 60 == 0) { PalingAtas(); if (bola != null) bola.PalingAtas(); }
        CekKetik(now);
        UpdateBola();

        // pose dasar
        Pose p = pose;
        p.laptop = false; p.mouth = now < bubbleSampai && bubble.StartsWith("Meo"); p.eyes = 0; p.tilt = 0; p.headTilt = 0; p.wiggle = 0;
        p.tail += 0.07;
        tap *= 0.78;

        // kedip
        if (--nextBlink <= 0) { blinkT = 0; nextBlink = 80 + rnd.Next(160); }
        blinkT = Math.Min(1, blinkT + 0.22);
        p.blink = blinkT < 0.5 ? 1 - blinkT * 2 : (blinkT - 0.5) * 2;
        if (p.blink < 0.05) p.blink = 0.05;

        // mata melirik kursor
        Point c = Cursor.Position;
        double hx = x + (dir > 0 ? 170 : 90) * s, hy = y + 100 * s;
        double dx = (c.X - hx) * dir, dy = c.Y - hy, dl = Math.Max(60, Math.Sqrt(dx * dx + dy * dy));
        p.lookX = dx / dl; p.lookY = dy / dl;

        bool lantai = state != "fall" && state != "jump" && state != "drag";
        if (lantai) y = Lantai();

        // mengetik punya prioritas (kecuali sedang dipegang / melompat / dielus)
        if (SedangMengetik(now) && lantai && state != "elus" && state != "ketik") Ganti("ketik");

        switch (state)
        {
            case "walk":
                p.kind = "stand"; p.stride = Lerp(p.stride, 1, 0.15); p.walk += 0.26; p.bob = Math.Abs(Math.Sin(p.walk)) * 1.2;
                Jalan(1.5 * s);
                if (--left <= 0) Pilih();
                break;

            case "sit":
                p.kind = "sit"; p.stride = 0; p.bob = Math.Sin(tick * 0.06) * 0.6;
                if (--left <= 0) Pilih();
                break;

            case "sleep":
                p.kind = "loaf"; p.eyes = 1; p.bob = Math.Sin(tick * 0.05) * 1.5; p.tail -= 0.05;
                if (tick % 40 == 0) Tambah("z", dir > 0 ? 200 : 60, 120);
                if (--left <= 0) Pilih();
                break;

            case "ketik":
                p.kind = "sit"; p.laptop = true; p.bob = 0; p.lookX = 1; p.lookY = 0.75; p.headTilt = 8;
                p.tapL = (tapCount % 2 == 0) ? tap : 0; p.tapR = (tapCount % 2 == 1) ? tap : 0;
                p.tail -= 0.04;
                if (!SedangMengetik(now)) { Ganti("sit"); left = 90; }
                break;

            case "elus":
                p.kind = "sit"; p.eyes = 2; p.bob = Math.Sin(tick * 0.2) * 0.8; p.headTilt = Math.Sin(tick * 0.1) * 6 - 6;
                if (tick % 10 == 0) Tambah("hati", 130 + (float)rnd.Next(-25, 25), 60);
                if (now > elusSampai) { Ganti("sit"); left = 120; Bicara("Purrr...", 1200); }
                break;

            case "kejar":
                if (now > kejarSampai) { Ganti("sit"); Bicara("Capek...", 1500); break; }
                Kejar(c.X, c.Y, false);
                break;

            case "bola":
                if (bola == null) { Ganti("sit"); break; }
                KejarBola();
                break;

            case "crouch":
                p.kind = "crouch"; p.stride = 0; p.wiggle = stateTick * 0.9; p.lookY = -0.5;
                if (stateTick >= left) Lompat();
                break;

            case "jump":
            case "fall":
                p.kind = state == "jump" ? "jump" : "jump"; p.stride = state == "jump" ? 1 : 0.2;
                p.tilt = state == "jump" ? Math.Max(-25, Math.Min(25, vy / s * 2.2)) * -dir * -1 : 0;
                p.eyes = state == "fall" ? 3 : 0;
                vy += 1.0 * s; x += vx; y += vy;
                Rectangle a = Area();
                if (x < a.Left - 40 * s) { x = a.Left - 40 * s; vx = -vx * 0.5; }
                if (x + Width > a.Right + 40 * s) { x = a.Right + 40 * s - Width; vx = -vx * 0.5; }
                if (vy > 0 && y >= Lantai())
                {
                    y = Lantai(); vx = vy = 0;
                    if (Environment.TickCount < kejarSampai) { Ganti("sit"); left = 18; }
                    else if (bola != null) { Ganti("sit"); left = 12; }
                    else { Ganti("sit"); left = 80; }
                }
                break;

            case "drag":
                p.kind = "jump"; p.stride = 0; p.eyes = 3; p.tilt = 0; p.lookY = 0.5;
                break;
        }

        Render(now);
    }

    static double Lerp(double a, double b, double t) { return a + (b - a) * t; }

    void Jalan(double speed)
    {
        Rectangle a = Area();
        x += dir * speed;
        if (x <= a.Left - 50 * s) { x = a.Left - 50 * s; dir = 1; }
        if (x + Width >= a.Right + 50 * s) { x = a.Right + 50 * s - Width; dir = -1; }
    }

    // kejar target (kursor). Kalau sudah dekat: siap-siap lalu menerkam.
    void Kejar(double tx, double ty, bool bolaMode)
    {
        Pose p = pose;
        double dxc = tx - CatX();
        double floorFeet = Area().Bottom;
        double tinggi = floorFeet - ty;
        if (Math.Abs(dxc) > 150 * s || tinggi > 420 * s)
        {
            if (Math.Abs(dxc) > 30 * s) dir = dxc > 0 ? 1 : -1;
            if (Math.Abs(dxc) < 40 * s) { p.kind = "sit"; p.stride = 0; p.lookY = -1; return; }   // di bawah kursor, mendongak
            p.kind = "stand"; p.stride = Lerp(p.stride, 1.7, 0.2); p.walk += 0.45; p.bob = Math.Abs(Math.Sin(p.walk)) * 2;
            Jalan(5.5 * s);
        }
        else
        {
            dir = dxc > 0 ? 1 : -1;
            Ganti("crouch"); left = 14 + rnd.Next(14);
        }
    }

    void Lompat()
    {
        Point c = Cursor.Position;
        double tx = c.X, ty = c.Y;
        if (bola != null && Environment.TickCount >= kejarSampai) { tx = bola.x; ty = bola.y; }
        double g = 1.0 * s;
        double feet = y + CatArt.GY * s;
        double h = Math.Max(35 * s, Math.Min(380 * s, feet - ty));
        vy = -Math.Sqrt(2 * g * h);
        double tUp = -vy / g;
        vx = Math.Max(-14 * s, Math.Min(14 * s, (tx - FrontX() + dir * 10 * s) / tUp));
        state = "jump"; stateTick = 0;
        Bicara(rnd.Next(2) == 0 ? "Hap!" : "Nyaa!", 600);
    }

    void KejarBola()
    {
        Pose p = pose;
        double dxb = bola.x - CatX();
        double dist = bola.x - FrontX();
        bool diam = Math.Abs(bola.vx) < 0.5 * s && Math.Abs(bola.vy) < 0.5 * s;
        bool diLantai = bola.y >= BolaLantai() - 2;

        if (bola.dipegang)
        {
            dir = dxb > 0 ? 1 : -1;
            p.kind = "sit"; p.stride = 0; p.lookX = 0.6; p.lookY = -0.8;
            return;
        }
        if (diLantai && Math.Abs(dist) < 18 * s + bola.r && Math.Sign(dist) == dir || (Math.Abs(dxb) < 70 * s && diLantai))
        {
            // tendang!
            dir = dxb > 0 ? 1 : -1;
            bola.vx = dir * (7 + rnd.NextDouble() * 9) * s;
            bola.vy = -(4 + rnd.NextDouble() * 9) * s;
            Ganti("sit"); left = 20 + rnd.Next(30);
            if (rnd.Next(3) == 0) Bicara("Meong!", 700);
            return;
        }
        if (!diLantai && Math.Abs(dxb) < 120 * s && bola.vy > 0 && bola.y > Area().Bottom - 260 * s && rnd.Next(12) == 0)
        {
            dir = dxb > 0 ? 1 : -1;
            Ganti("crouch"); left = 6;
            return;
        }
        if (diam && stateTick > 1 && rnd.Next(400) == 0)
        {
            Ganti("sit"); left = 150;
            return;
        }
        dir = dxb > 0 ? 1 : -1;
        p.kind = "stand"; p.stride = Lerp(p.stride, 1.7, 0.2); p.walk += 0.45; p.bob = Math.Abs(Math.Sin(p.walk)) * 2;
        Jalan(5 * s);
    }

    double BolaLantai()
    {
        Rectangle a = Screen.FromPoint(new Point((int)bola.x, (int)bola.y)).WorkingArea;
        return a.Bottom - bola.r;
    }

    void UpdateBola()
    {
        if (bola == null) return;
        if (!bola.dipegang)
        {
            Rectangle a = Screen.FromPoint(new Point((int)bola.x, (int)Math.Min(bola.y, Area().Bottom - 5))).WorkingArea;
            bola.vy += 0.9 * s;
            bola.x += bola.vx; bola.y += bola.vy;
            double fl = a.Bottom - bola.r;
            if (bola.y > fl)
            {
                bola.y = fl;
                bola.vy = Math.Abs(bola.vy) > 3 * s ? -bola.vy * 0.55 : 0;
                bola.vx *= 0.94;
                if (Math.Abs(bola.vx) < 0.15 * s) bola.vx = 0;
            }
            if (bola.y < a.Top + bola.r) { bola.y = a.Top + bola.r; bola.vy = Math.Abs(bola.vy) * 0.5; }
            if (bola.x < a.Left + bola.r) { bola.x = a.Left + bola.r; bola.vx = Math.Abs(bola.vx) * 0.7; }
            if (bola.x > a.Right - bola.r) { bola.x = a.Right - bola.r; bola.vx = -Math.Abs(bola.vx) * 0.7; }
            bola.spin += bola.vx / s * 3;
        }
        bola.Gambar();
    }

    // ------------------------------------------------ gambar ke layar
    void Render(int now)
    {
        using (Graphics g = Graphics.FromImage(canvas))
        {
            g.Clear(Color.Transparent);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.ScaleTransform(s, s);
            GraphicsState st = g.Save();
            if (dir < 0) { g.TranslateTransform(CatArt.W, 0); g.ScaleTransform(-1, 1); }
            CatArt.Draw(g, pose);
            g.Restore(st);
            GambarPartikel(g);
            if (now < bubbleSampai) GambarBubble(g);
        }
        Tampilkan(canvas, (int)Math.Round(x), (int)Math.Round(y));
    }

    void GambarPartikel(Graphics g)
    {
        for (int i = partikel.Count - 1; i >= 0; i--)
        {
            Partikel p = partikel[i];
            p.x += p.vx; p.y += p.vy; p.life--;
            if (p.life <= 0) { partikel.RemoveAt(i); continue; }
            int a = (int)(255 * Math.Min(1, p.life / 15.0));
            if (p.jenis == "hati")
            {
                using (Brush b = new SolidBrush(Color.FromArgb(a, 255, 90, 130)))
                {
                    float r = 4.5f;
                    g.FillEllipse(b, p.x - r * 2, p.y - r, r * 2, r * 2);
                    g.FillEllipse(b, p.x, p.y - r, r * 2, r * 2);
                    g.FillPolygon(b, new PointF[] { new PointF(p.x - r * 2 + 0.3f, p.y + 0.5f), new PointF(p.x + r * 2 - 0.3f, p.y + 0.5f), new PointF(p.x, p.y + r * 2.4f) });
                }
            }
            else
            {
                float size = 10 + (p.max - p.life) * 0.15f;
                using (Font f = new Font("Segoe UI", size, FontStyle.Bold, GraphicsUnit.Pixel))
                using (Brush b = new SolidBrush(Color.FromArgb(a, 90, 110, 170)))
                    g.DrawString("z", f, b, p.x, p.y);
            }
        }
    }

    void GambarBubble(Graphics g)
    {
        using (Font f = new Font("Segoe UI", 15, FontStyle.Bold, GraphicsUnit.Pixel))
        {
            SizeF sz = g.MeasureString(bubble, f);
            float bx = dir > 0 ? 150 : 110 - sz.Width - 14, by = 6;
            float w = sz.Width + 14, h = sz.Height + 6;
            using (GraphicsPath gp = new GraphicsPath())
            {
                float r = 9;
                gp.AddArc(bx, by, r * 2, r * 2, 180, 90);
                gp.AddArc(bx + w - r * 2, by, r * 2, r * 2, 270, 90);
                gp.AddArc(bx + w - r * 2, by + h - r * 2, r * 2, r * 2, 0, 90);
                gp.AddArc(bx, by + h - r * 2, r * 2, r * 2, 90, 90);
                gp.CloseFigure();
                using (Brush wb = new SolidBrush(Color.FromArgb(245, 255, 255, 255))) g.FillPath(wb, gp);
                using (Pen pn = new Pen(Color.FromArgb(104, 48, 16), 1.8f)) g.DrawPath(pn, gp);
            }
            using (Brush tb = new SolidBrush(Color.FromArgb(104, 48, 16)))
                g.DrawString(bubble, f, tb, bx + 7, by + 3);
        }
    }

    // ------------------------------------------------ mouse: klik, tarik, elus
    void OnDown(object sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left) return;
        mouseDown = true; moved = false;
        downScreen = Cursor.Position;
        downOffset = new Point(Cursor.Position.X - (int)x, Cursor.Position.Y - (int)y);
    }

    void OnMove(object sender, MouseEventArgs e)
    {
        Point c = Cursor.Position;
        if (mouseDown)
        {
            if (!moved && Math.Abs(c.X - downScreen.X) + Math.Abs(c.Y - downScreen.Y) < 5) return;
            moved = true;
            state = "drag";
            x = c.X - downOffset.X; y = c.Y - downOffset.Y;
            return;
        }
        // elus: mouse digosok bolak-balik di atas kucing
        if (lastMX != int.MinValue)
        {
            int d = c.X - lastMX;
            if (Math.Abs(d) >= 2)
            {
                int sign = Math.Sign(d);
                if (lastSign != 0 && sign != lastSign) elusT.Add(Environment.TickCount);
                lastSign = sign;
            }
        }
        lastMX = c.X;
        int now = Environment.TickCount;
        elusT.RemoveAll(delegate (int t) { return now - t > 1500; });
        if (elusT.Count >= 4 && state != "drag" && state != "jump" && state != "fall")
        {
            if (state != "elus") { Ganti("elus"); }
            elusSampai = now + 1800;
        }
    }

    void OnUp(object sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left || !mouseDown) return;
        mouseDown = false;
        if (moved) { state = "fall"; vx = vy = 0; return; }
        // klik biasa
        if (state == "sleep") { Ganti("sit"); Bicara("!", 800); return; }
        Bicara(rnd.Next(3) == 0 ? "Meong?" : "Meong!", 900);
        if (state == "walk") { Ganti("sit"); }
    }
}
