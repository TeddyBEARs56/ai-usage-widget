using System.Drawing.Drawing2D;
using System.Drawing.Text;
using static AIUsage.L10n;

namespace AIUsage;

static class Design
{
    public static readonly string[] Styles = ["Numbers", "Capsules", "Rings", "Underline", "Vertical", "Compact"];
    public static readonly string[] Meters = ["Slim", "Segmented", "Outlined", "Stacked"];
    public static string[] Bars => [T("둥근 선"), T("10칸 블록"), T("20칸 눈금"), T("위치 표시점"), T("배터리"), T("점선"), T("사선 패턴"), T("기준선")];
    public static readonly Settings.PetSetting Style = new("MenuStyle", 1, [0, 1, 2, 3, 4, 5]),
        Meter = new("VerticalStyle", 1, [0, 1, 2, 3]), Bar = new("WidgetBar", 3, [0, 1, 2, 3, 4, 5, 6, 7]),
        All = new("AllGauges", 0, [0, 1]), Warn = new("WarnOtherLimits", 1, [0, 1]),
        Theme = new("SettingsTheme", 0, [0, 1, 2]), Button = new("ShowTaskbarButton", 1, [0, 1]);
    public static Settings.PetSetting Hide(Pane p) => new("HideGauge" + p, 0, [0, 1]);
    public static string Id(LimitWindow w) => $"{w.Minutes}:{w.Name}";
    public static string Short(LimitWindow w)
    {
        int m = w.Minutes;
        var period = m <= 0 ? "Limit" : m % 1440 == 0 ? $"{m / 1440}d" : m % 60 == 0 ? $"{m / 60}h" : $"{m}m";
        if (w.Name is not string name) return period;
        if (!w.Qualify) return name[..Math.Min(9, name.Length)];
        return (name == GeminiQuota.OtherModels ? "C+G" : name[..Math.Min(6, name.Length)]) + " " + period;
    }

    static Bitmap Logo(bool light)
    {
        using var stream = typeof(Design).Assembly.GetManifestResourceStream("OpenAI.png")!;
        using var original = new Bitmap(stream);
        var result = new Bitmap(original.Width, original.Height);
        for (int y = 0; y < original.Height; y++)
            for (int x = 0; x < original.Width; x++)
                result.SetPixel(x, y, Color.FromArgb(original.GetPixel(x, y).A, light ? Color.Black : Color.White));
        return result;
    }
    static readonly Bitmap black = Logo(true), white = Logo(false);
    public static void Mark(Graphics g, Pane p, float x, float y, float d, bool light)
    {
        if (p == Pane.Codex) { g.DrawImage(light ? black : white, x, y, d, d); return; }
        using var ink = new SolidBrush(Palette.Of(p));
        float cx = x + d / 2, cy = y + d / 2;
        if (p == Pane.Gemini)
        {
            using var path = new GraphicsPath();
            path.AddBezier(cx, y, cx, cy - .2f * d, cx + .2f * d, cy, x + d, cy);
            path.AddBezier(x + d, cy, cx + .2f * d, cy, cx, cy + .2f * d, cx, y + d);
            path.AddBezier(cx, y + d, cx, cy + .2f * d, cx - .2f * d, cy, x, cy);
            path.AddBezier(x, cy, cx - .2f * d, cy, cx, cy - .2f * d, cx, y);
            g.FillPath(ink, path);
            return;
        }
        using var pen = new Pen(ink, d * .105f);
        for (int i = 0; i < 6; i++)
        {
            float a = i * MathF.PI / 6 + .12f, dx = MathF.Cos(a) * d * .46f, dy = MathF.Sin(a) * d * .46f;
            g.DrawLine(pen, cx - dx, cy - dy, cx + dx, cy + dy);
        }
    }

    public static void Quota(Graphics g, int style, RectangleF r, int percent, Color color, Color track)
    {
        using var bg = new SolidBrush(track);
        using var fg = new SolidBrush(color);
        float h = r.Height, w = r.Width, x = r.X, y = r.Y, fill = w * percent / 100;
        if (style is 1 or 2 or 5)
        {
            int count = style == 1 ? 10 : style == 2 ? 20 : Math.Max(2, (int)(w / (h * 1.5f)));
            float step = w / count, width = style == 5 ? Math.Min(h, step * .8f) : step * .78f;
            for (int i = 0; i < count; i++)
            {
                var brush = i * 100 < count * percent ? fg : bg;
                if (style == 5) g.FillEllipse(brush, x + i * step, y + (h - width) / 2, width, width);
                else g.FillRectangle(brush, x + i * step, y, width, h);
            }
            return;
        }
        if (style == 4)
        {
            using var pen = new Pen(track, Math.Max(1, h / 5));
            g.DrawRectangle(pen, x, y - h * .25f, w - h * .5f, h * 1.5f);
            g.FillRectangle(bg, r.Right - h * .4f, y, h * .4f, h);
            if (percent > 0) g.FillRectangle(fg, x + h * .2f, y, Math.Max(0, w - h * .9f) * percent / 100, h);
            return;
        }
        MainForm.FillCapsule(g, bg, x, y, w, h);
        if (percent > 0) MainForm.FillCapsule(g, fg, x, y, fill, h);
        if (style == 3) g.FillEllipse(fg, x + fill - h * .8f, y - h * .3f, h * 1.6f, h * 1.6f);
        if (style == 6 && fill > 0)
        {
            using var hatch = new HatchBrush(HatchStyle.ForwardDiagonal, Color.FromArgb(115, track), Color.Transparent);
            MainForm.FillCapsule(g, hatch, x, y, fill, h);
        }
        if (style == 7) g.FillRectangle(fg, x + w * .5f, y - h * .5f, Math.Max(1, h * .25f), h * 2);
    }
}
