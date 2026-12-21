using System.Drawing.Drawing2D;
using System.Drawing.Text;

namespace AIUsage;

sealed partial class MainForm
{
    sealed partial class SettingsWindow
    {
        Color accent, line;
        static Color Hex(int rgb) => Color.FromArgb(255, Color.FromArgb(rgb));
        static void Box(Graphics g, RectangleF r, float radius, Color fill, Color? border = null, float weight = 1)
        {
            using var path = new GraphicsPath();
            float d = Math.Min(radius * 2, Math.Min(r.Height, r.Width));
            path.AddArc(r.Left, r.Top, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            using var bg = new SolidBrush(fill);
            g.FillPath(bg, path);
            if (border is Color edge) { using var pen = new Pen(edge, weight); g.DrawPath(pen, path); }
        }
        static void Letter(Graphics g, string text, Font font, Color color, RectangleF r, bool center = false)
        {
            using var ink = new SolidBrush(color);
            using var format = new StringFormat
            {
                Alignment = center ? StringAlignment.Center : StringAlignment.Near,
                LineAlignment = StringAlignment.Center,
                Trimming = StringTrimming.EllipsisCharacter,
                FormatFlags = StringFormatFlags.NoWrap
            };
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.DrawString(text, font, ink, r, format);
        }
        // Line icons share a 20-unit grid.
        static void Glyph(Graphics g, int id, float x, float y, float size, Color tint)
        {
            var state = g.Save();
            g.TranslateTransform(x, y);
            g.ScaleTransform(size / 20, size / 20);
            using var pen = new Pen(tint, 1.65f) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
            void L(params PointF[] points) => g.DrawLines(pen, points);
            void R(int x, int y, int w, int h) => Box(g, new Rectangle(x, y, w, h), 2, Color.Transparent, tint, 1.6f);
            switch (id)
            {
                case 0:
                    for (int i = 0; i < 3; i++) { int j = i == 1 ? 12 : 6, k = 4 + 6 * i; g.DrawLine(pen, 2, k, j - 2, k); g.DrawLine(pen, j + 2, k, 18, k); g.DrawEllipse(pen, j - 2, k - 2, 4, 4); }
                    break;
                case 1: R(1, 3, 18, 14); g.DrawLine(pen, 2, 12, 18, 12); g.DrawLine(pen, 5, 14.5f, 7, 14.5f); break;
                case 2:
                    g.DrawArc(pen, 1, 1, 18, 18, 90, 269);
                    g.DrawBezier(pen, 19, 10, 19, 16, 9, 9, 11, 16); g.DrawLine(pen, 11, 16, 10, 19);
                    using (var b = new SolidBrush(tint)) foreach (PointF p in new PointF[] { new(5, 9), new(9, 5), new(14, 6) }) g.FillEllipse(b, p.X - 1.4f, p.Y - 1.4f, 2.8f, 2.8f); break;
                case 3: R(2, 2, 6, 16); R(11, 2, 7, 6); R(11, 11, 7, 7); break;
                case 4: L(new(2, 8), new(2, 2), new(8, 2)); L(new(12, 18), new(18, 18), new(18, 12)); L(new(3, 3), new(8, 8)); L(new(12, 12), new(17, 17)); break;
                case 5: g.DrawArc(pen, 4, 2, 12, 12, 180, 180); L(new(4, 8), new(4, 11), new(2, 15), new(18, 15), new(16, 11), new(16, 8)); g.DrawArc(pen, 8, 15, 4, 4, 25, 130); break;
                case 6: L(new(2, 15), new(8, 9), new(11, 12), new(18, 4)); L(new(12, 4), new(18, 4), new(18, 10)); break;
                case 7: R(5, 7, 10, 8); L(new(7, 3), new(7, 7)); L(new(13, 3), new(13, 7)); L(new(10, 15), new(10, 19)); break;
                case 8: R(2, 9, 3, 9); R(8, 2, 3, 16); R(14, 5, 3, 13); break;
                case 9: L(new(5, 5), new(15, 15)); L(new(15, 5), new(5, 15)); break;
                case 10: L(new(4, 10), new(16, 10)); break;
                case 11: L(new(5, 8), new(10, 13), new(15, 8)); break;
                case 12: L(new(4, 10), new(8, 14), new(16, 6)); break;
                case 13: R(2, 3, 16, 12); L(new(10, 15), new(10, 18)); L(new(6, 18), new(14, 18)); break;
                case 14: g.DrawEllipse(pen, 6, 6, 8, 8); for (int i = 0; i < 8; i++) { g.DrawLine(pen, 10, 1, 10, 3); g.TranslateTransform(10, 10); g.RotateTransform(45); g.TranslateTransform(-10, -10); } break;
                case 15: g.DrawArc(pen, 2, 2, 16, 16, 5, 255); g.DrawBezier(pen, 8.6f, 2.1f, 7, 8, 12, 13, 18, 10.7f); break;
                case 16: R(1, 2, 18, 16); R(6, 6, 10, 9); break;
                case 17: R(1, 3, 18, 14); g.DrawEllipse(pen, 12, 10, 4, 4); break;
            }
            g.Restore(state);
        }

        sealed class Tile(SettingsWindow ui) : Button
        {
            public int Symbol = -1, Bar = -1;
            public bool Selected, Side, Quiet, Primary, Picker, Segment;
            bool hover, down;
            protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hover = true; Invalidate(); }
            protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = down = false; Invalidate(); }
            protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); down = true; Invalidate(); }
            protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); down = false; Invalidate(); }
            protected override void OnPaint(PaintEventArgs e)
            {
                var g = e.Graphics;
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Parent!.BackColor);
                int d(int n) => ui.D(n);
                var area = new RectangleF(d(1), d(1), Width - d(2), Height - d(2));
                var fill = Primary ? Hex(0x6154DF) : Selected ? ui.active : Side || Quiet ? Color.Transparent : ui.surface;
                var ink = Primary ? Color.White : Selected ? ui.accent : Side || Quiet ? ui.secondary : ui.ForeColor;
                if (!Enabled) ink = Color.FromArgb(100, ui.secondary);
                Color? edge = Selected && !Side ? ui.accent : Side || Quiet || Primary || Segment ? null : ui.line;
                if (Focused && ShowFocusCues) edge = ui.accent;
                Box(g, area, d(Segment ? 8 : 11), fill, edge, Selected ? 1.5f : 1);
                if (hover && Enabled) Box(g, area, d(10), Color.FromArgb(down ? 38 : 18, ui.accent));
                if (Side && Symbol >= 0)
                {
                    Glyph(g, Symbol, d(14), Height / 2 - d(9), d(18), ink);
                    Letter(g, Text.Trim(), Font, ink, new RectangleF(d(42), 0, Width - d(44), Height));
                }
                else if (Quiet && Symbol >= 0) Glyph(g, Symbol, Width / 2 - d(10), Height / 2 - d(10), d(20), ink);
                else if (Picker)
                {
                    Letter(g, Text, Font, ink, new RectangleF(d(12), 0, Width - d(46), Height));
                    Glyph(g, 11, Width - d(29), Height / 2 - d(8), d(16), ui.secondary);
                }
                else if (Bar >= 0)
                {
                    Design.Quota(g, Bar, new RectangleF(d(17), d(19), Width - d(34), d(6)), 64, ui.accent, Color.FromArgb(44, ui.ForeColor));
                    Letter(g, Text, Font, ink, new RectangleF(0, d(32), Width, Height - d(34)), true);
                }
                else if (Symbol >= 0)
                {
                    Glyph(g, Symbol, Width / 2 - d(11), d(11), d(22), Selected ? ui.accent : ui.secondary);
                    Letter(g, Text, Font, ink, new RectangleF(0, d(35), Width, Height - d(38)), true);
                    if (Selected) Glyph(g, 12, Width - d(24), d(7), d(16), ink);
                }
                else Letter(g, Text, Font, ink, ClientRectangle, true);
            }
        }
        sealed class Switch(SettingsWindow ui) : CheckBox
        {
            public string Detail = "";
            public Pane? Provider;
            protected override void OnPaint(PaintEventArgs e)
            {
                var g = e.Graphics;
                g.Clear(Parent!.BackColor);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                int d(int i) => ui.D(i);
                int x = Width - d(43), top = (Height - d(21)) / 2;
                if (Provider is Pane p && p != Pane.Sessions) Design.Mark(g, p, d(3), Height / 2 - d(9), d(18), !ui.dark);
                int left = Provider is null ? 0 : d(28);
                Letter(g, Text, Font, Enabled ? ui.ForeColor : ui.secondary, new RectangleF(left, 0, x - left - d(6), Height));
                if (Detail != "") Letter(g, Detail, Font, ui.secondary, new RectangleF(d(158), 0, x - d(160), Height));
                Box(g, new RectangleF(x, top, d(40), d(21)), d(11), !Enabled ? ui.line : Checked ? Hex(0x7163F4) : ui.dark ? Hex(0x4A5063) : Hex(0xBCC3D3));
                g.FillEllipse(Brushes.White, x + d(Checked ? 22 : 3), top + d(3), d(15), d(15));
                if (Focused && ShowFocusCues) Box(g, new RectangleF(x - d(2), top - d(2), d(44), d(25)), d(13), Color.Transparent, ui.accent);
            }
        }
    }
}
