// Kucing desktop: kucing pixel art yang jalan-jalan di atas taskbar Windows.
// Ditulis dengan C# 5 supaya bisa dikompilasi oleh PowerShell 5.1 bawaan Windows (Add-Type).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class KucingForm : Form
{
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10;

    static readonly Color KEY = Color.FromArgb(255, 0, 255);   // warna "tembus pandang"
    const int GW = 44, GH = 30;                                  // ukuran gambar asli

    readonly Dictionary<string, Bitmap> kanan = new Dictionary<string, Bitmap>();
    readonly Dictionary<string, Bitmap> kiri = new Dictionary<string, Bitmap>();
    readonly PictureBox pb = new PictureBox();
    readonly Timer timer = new Timer();
    readonly Random rnd = new Random();
    readonly NotifyIcon tray = new NotifyIcon();

    string state = "walk";       // walk, sit, sleep, fall, drag
    int dir = 1;                 // 1 = ke kanan, -1 = ke kiri
    int tick, left;              // left = sisa waktu gaya sekarang (dalam tick)
    double x, y, vy, speed;
    int scale;
    bool mouseDown, moved;
    Point downScreen, downOffset;
    string lastFrame = "";

    public static void Mulai(string folder)
    {
        try { SetProcessDPIAware(); } catch { }
        Application.EnableVisualStyles();
        Application.Run(new KucingForm(folder));
    }

    public KucingForm(string folder)
    {
        float dpi = 96f;
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) dpi = g.DpiX;
        scale = Math.Max(2, (int)Math.Round(3 * dpi / 96f));
        speed = scale * 0.9;

        string[] names = { "walk0", "walk1", "walk2", "walk3", "sit0", "sit1", "sit2", "sleep0", "sleep1" };
        foreach (string n in names)
        {
            Bitmap r = Siapkan(Path.Combine(folder, n + ".png"));
            Bitmap l = (Bitmap)r.Clone();
            l.RotateFlip(RotateFlipType.RotateNoneFlipX);
            kanan[n] = r; kiri[n] = l;
        }

        Text = "Kucing";
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = KEY;
        TransparencyKey = KEY;
        ClientSize = new Size(GW * scale, GH * scale);

        pb.Dock = DockStyle.Fill;
        pb.BackColor = KEY;
        pb.SizeMode = PictureBoxSizeMode.Normal;
        pb.MouseDown += OnDown;
        pb.MouseMove += OnMove;
        pb.MouseUp += OnUp;
        Controls.Add(pb);

        ContextMenuStrip menu = BuatMenu();
        pb.ContextMenuStrip = menu;
        tray.ContextMenuStrip = BuatMenu();
        tray.Text = "Kucing desktop (klik kanan untuk menu)";
        tray.Icon = Icon.FromHandle(kanan["sit0"].GetHicon());
        tray.Visible = true;

        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        x = wa.Left + rnd.Next(Math.Max(1, wa.Width - Width));
        y = wa.Top;                      // jatuh dari atas saat mulai
        state = "fall"; vy = 0;
        Location = new Point((int)x, (int)y);
        Tampil("sit0");

        timer.Interval = 90;
        timer.Tick += OnTick;
        timer.Start();
    }

    // Gambar asli (44x30) diperbesar tanpa blur, di atas warna tembus pandang.
    Bitmap Siapkan(string path)
    {
        Bitmap bmp = new Bitmap(GW * scale, GH * scale);
        using (Bitmap src = new Bitmap(path))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.Clear(KEY);
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.CompositingMode = CompositingMode.SourceOver;
            g.DrawImage(src, new Rectangle(0, 0, bmp.Width, bmp.Height), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel);
        }
        return bmp;
    }

    ContextMenuStrip BuatMenu()
    {
        ContextMenuStrip m = new ContextMenuStrip();
        m.Items.Add("Jalan", null, delegate { Ganti("walk"); });
        m.Items.Add("Duduk", null, delegate { Ganti("sit"); });
        m.Items.Add("Tidur", null, delegate { Ganti("sleep"); });
        m.Items.Add(new ToolStripSeparator());
        m.Items.Add("Keluar", null, delegate { Keluar(); });
        return m;
    }

    void Keluar()
    {
        timer.Stop();
        tray.Visible = false;
        tray.Dispose();
        Application.Exit();
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x80;          // WS_EX_TOOLWINDOW: tidak muncul di Alt+Tab
            cp.ExStyle |= 0x08000000;    // WS_EX_NOACTIVATE: tidak mencuri fokus ketikan
            return cp;
        }
    }

    Rectangle Area()
    {
        Point tengah = new Point((int)x + Width / 2, (int)y + Height / 2);
        return Screen.FromPoint(tengah).WorkingArea;
    }

    double Lantai() { return Area().Bottom - Height; }

    void Ganti(string s)
    {
        state = s;
        tick = 0;
        if (s == "walk") { left = 40 + rnd.Next(120); if (rnd.Next(2) == 0) dir = -dir; }
        else if (s == "sit") left = 30 + rnd.Next(90);
        else if (s == "sleep") left = 150 + rnd.Next(350);
    }

    void Pilih()
    {
        int r = rnd.Next(100);
        if (r < 55) Ganti("walk");
        else if (r < 88) Ganti("sit");
        else Ganti("sleep");
    }

    void Tampil(string frame)
    {
        string key = frame + (dir > 0 ? "R" : "L");
        if (key == lastFrame) return;
        lastFrame = key;
        pb.Image = dir > 0 ? kanan[frame] : kiri[frame];
    }

    void OnTick(object sender, EventArgs e)
    {
        tick++;
        if (tick % 50 == 0)
            SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);

        if (state == "drag") { Tampil("sit1"); return; }

        if (state == "fall")
        {
            vy += scale * 0.8;
            y += vy;
            double fl = Lantai();
            if (y >= fl) { y = fl; vy = 0; Ganti("sit"); }
            Tampil("sit0");
            Pindah();
            return;
        }

        y = Lantai();   // ikut kalau taskbar pindah/berubah tinggi

        if (state == "walk")
        {
            Rectangle a = Area();
            x += dir * speed;
            if (x <= a.Left) { x = a.Left; dir = 1; }
            if (x + Width >= a.Right) { x = a.Right - Width; dir = -1; }
            Tampil("walk" + ((tick / 2) % 4));
        }
        else if (state == "sit")
        {
            int t = tick % 40;
            Tampil(t == 10 ? "sit1" : (t >= 25 && t < 29) ? "sit2" : "sit0");
        }
        else if (state == "sleep")
        {
            Tampil((tick / 10) % 2 == 0 ? "sleep0" : "sleep1");
        }

        Pindah();
        if (--left <= 0) Pilih();
    }

    void Pindah()
    {
        Point p = new Point((int)Math.Round(x), (int)Math.Round(y));
        if (Location != p) Location = p;
    }

    void OnDown(object sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left) return;
        mouseDown = true; moved = false;
        downScreen = Cursor.Position;
        downOffset = new Point(Cursor.Position.X - Left, Cursor.Position.Y - Top);
    }

    void OnMove(object sender, MouseEventArgs e)
    {
        if (!mouseDown) return;
        Point c = Cursor.Position;
        if (!moved && Math.Abs(c.X - downScreen.X) + Math.Abs(c.Y - downScreen.Y) < 4) return;
        moved = true;
        state = "drag";
        x = c.X - downOffset.X;
        y = c.Y - downOffset.Y;
        Pindah();
    }

    void OnUp(object sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left || !mouseDown) return;
        mouseDown = false;
        if (moved) { state = "fall"; vy = 0; return; }
        // Klik biasa: kucing yang tidur bangun, yang jalan berhenti dan duduk.
        if (state == "sleep" || state == "walk") Ganti("sit");
        else Ganti("walk");
    }
}
