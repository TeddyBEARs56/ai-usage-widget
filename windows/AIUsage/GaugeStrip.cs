using System.Drawing.Drawing2D;
using System.Drawing.Text;
using static AIUsage.L10n;

namespace AIUsage;

// Measured once for both hit testing and drawing. Settings can wrap at service boundaries.
sealed class GaugeStrip
{
    readonly record struct Cell(int X, int Width, Pane? Provider, TaskbarGauge.Ring Item, string Label);
    readonly List<Cell> cells = [];
    readonly List<int> separators = [];
    readonly int style, meter;
    readonly float scale;
    readonly bool badge;
    public readonly Size Size;
    public readonly List<(Rectangle Bounds, string Tip)> Hits = [];
    int Px(float n) => (int)Math.Round(n * scale);

    public GaugeStrip(IReadOnlyList<TaskbarGauge.Group> groups, int waiting, float scale, int style, int meter)
    {
        this.style = style; this.meter = meter; this.scale = scale;
        int x = Px(5), h = Px(30);
        badge = waiting > 0;
        if (badge)
        {
            Hits.Add((new Rectangle(x, 0, Px(20), h), T("입력이 필요한 세션 {0}개", waiting)));
            x += Px(26);
        }
        foreach (var group in groups)
        {
            if (cells.Count > 0) { separators.Add(x + Px(6)); x += Px(13); }
            bool first = true;
            foreach (var r in group.Rings)
            {
                bool mark = first || style == 2;
                string label = style == 5 && group.Rings.Count == 1 ? "" : r.Label;
                int period = label.Length == 0 ? 0 : Math.Max(20, label.Length * 7 + 4);
                int w = Px((style == 1 ? 12 : 4) + (mark ? 24 : 0) + (style == 4 && meter == 3 ? Math.Max(period, 36) : period + 36) + (style == 4 ? 12 : 0));
                if (!first) x += Px(6);
                cells.Add(new(x, w, mark ? group.Provider : null, r, label));
                Hits.Add((new Rectangle(x, 0, w, h), r.Tip));
                x += w; first = false;
            }
        }
        Size = new Size(x + Px(5), h);
    }

    public void Paint(Graphics g, bool light)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        using var font = new Font("Segoe UI", 13 * scale, FontStyle.Bold, GraphicsUnit.Pixel);
        using var small = new Font("Segoe UI", (style == 4 && meter == 3 ? 10 : 11) * scale, GraphicsUnit.Pixel);
        using var center = new StringFormat(StringFormat.GenericTypographic)
        { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap };
        Color ink = light ? Color.FromArgb(25, 29, 38) : Palette.Text;
        using var text = new SolidBrush(ink);
        using var muted = new SolidBrush(Color.FromArgb(185, ink));
        using var track = new SolidBrush(Color.FromArgb(55, ink));
        using var orange = new SolidBrush(Color.Orange);
        float cy = Size.Height / 2f;
        if (badge)
        {
            var box = new RectangleF(Px(5), cy - Px(9), Px(18), Px(18));
            g.FillEllipse(orange, box);
            g.DrawString("!", font, Brushes.Black, box, center);
        }
        foreach (int x in separators) g.FillRectangle(track, x, cy - Px(8), Math.Max(1, Px(1)), Px(16));
        foreach (var c in cells)
        {
            int value = c.Item.Left ?? 0;
            Color tint = c.Item.Left == null ? muted.Color : !light ? Palette.Status(value) :
                value < 20 ? Color.Firebrick : value < 50 ? Color.FromArgb(149, 91, 0) : Color.FromArgb(0, 105, 81);
            using var accent = new SolidBrush(tint);
            if (style == 1) MainForm.FillCapsule(g, track, c.X, cy - Px(12), c.Width, Px(24));
            int pad = Px(style == 1 ? 6 : 2), x = c.X + pad;
            if (c.Provider is Pane p)
            {
                if (style == 2)
                {
                    var circle = new RectangleF(x + scale, cy - 9 * scale, 18 * scale, 18 * scale);
                    using var pen = new Pen(track, 2 * scale);
                    g.DrawEllipse(pen, circle);
                    pen.Color = tint;
                    if (value > 0) g.DrawArc(pen, circle, -90, value * 3.6f);
                }
                float d = (style == 2 ? 12 : 17) * scale;
                Design.Mark(g, p, x + 10 * scale - d / 2, cy - d / 2, d, light);
                x += Px(24);
            }
            int end = c.X + c.Width - pad - (style == 4 ? Px(12) : 0);
            bool stacked = style == 4 && meter == 3;
            int left = stacked ? x : end - Px(36);
            if (c.Label.Length > 0) g.DrawString(c.Label, small, muted, stacked ?
                new RectangleF(x, 0, end - x, Px(14)) : new RectangleF(x, 0, left - x, Size.Height), center);
            g.DrawString(c.Item.Left is int n ? $"{n}%" : "–", font,
                style is 0 or 1 or 5 || value < 20 ? accent : text,
                new RectangleF(left, stacked ? Px(12) : 0, end - left, stacked ? Px(17) : Size.Height), center);
            if (style == 3)
            {
                g.FillRectangle(track, left, cy + Px(9), end - left, Px(2));
                if (value > 0) g.FillRectangle(accent, left, cy + Px(9), (end - left) * value / 100f, Px(2));
            }
            if (style == 4)
            {
                float width = (meter == 0 ? 4 : 8) * scale, mx = end + 3 * scale, bottom = cy + 10 * scale;
                if (meter == 1)
                {
                    for (int i = 0; i < 5; i++) g.FillRectangle(value > 20 * i ? accent : track, mx, bottom - (4 * i + 3) * scale, width, 3 * scale);
                }
                else
                {
                    g.FillRectangle(track, mx, bottom - 20 * scale, width, 20 * scale);
                    float fill = .2f * value * scale;
                    if (fill > 0) g.FillRectangle(accent, mx, bottom - fill, width, fill);
                    if (meter == 2)
                    {
                        using var pen = new Pen(muted, scale);
                        g.DrawRectangle(pen, mx - scale, bottom - 21 * scale, width + 2 * scale, 22 * scale);
                    }
                }
            }
            if (c.Item.Warning) g.FillEllipse(orange, c.X + c.Width - Px(5), 0, Px(5), Px(5));
        }
    }
}
