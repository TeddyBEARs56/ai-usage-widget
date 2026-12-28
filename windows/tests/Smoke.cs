// Compiled only by the disposable Windows CI runner. Do not run against a real user's registry.
namespace AIUsage;
sealed partial class MainForm
{
    [STAThread]
    public static int Main()
    {
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
        if(Environment.GetEnvironmentVariable("GITHUB_ACTIONS")!="true") return 2;
        Directory.CreateDirectory("shots");
        using var mutex=new Mutex(false);
        using var app=new MainForm(mutex,false);
        app.showClaude=app.showCodex=app.showGemini=app.showModels=true;
        app.claudeSnap.Windows.AddRange([new("s",300,10,null),new("w",10080,40,null),new("f",10080,92,null,"Fable")]);
        app.codexSnap.Windows.Add(new("w",10080,0,null));
        app.geminiSnap.Windows.AddRange([new("s",300,11,null),new("w",10080,5,null),new("a",300,36,null,"Claude·GPT",true),new("b",10080,3,null,"Claude·GPT",true)]);
        void Check(bool success) { if(!success) throw new Exception("UI assertion failed"); }
        foreach(var lang in L10n.Codes)
        {
            L10n.Choose(lang);
            Check(app.GaugeGroups().SelectMany(p=>p.Rings).Select(r=>r.Label).SequenceEqual(["Fable","7d","C+G 5h"]));
        }
        Settings.Pin(Pane.Claude,"300:");
        Check(app.GaugeGroups().First().Rings.Single() is { Warning:true, Label:"5h", Left:90 });
        Settings.Pin(Pane.Claude,"missing");
        Check(app.GaugeGroups().First().Rings.Single().Label=="Fable");
        Settings.Save(Design.All,1,0);
        var groups=app.GaugeGroups();
        Check(groups.Sum(p=>p.Rings.Count)==8);
        foreach(int style in Design.Style.Values)
        foreach(int meter in Design.Meter.Values)
        foreach(float scale in new[]{.75f,1f,1.5f,2f})
        {
            var strip=new GaugeStrip(groups,1,scale,style,meter);
            Check(strip.Hits.Count==9 && strip.Hits.All(h=>new Rectangle(Point.Empty,strip.Size).Contains(h.Bounds)));
            using var bmp=new Bitmap(strip.Size.Width,strip.Size.Height);
            using var g=Graphics.FromImage(bmp);
            g.Clear(Color.Black);
            strip.Paint(g,false);
            strip.Paint(g,true);
        }
        foreach(int theme in new[]{1,2})
        {
            L10n.Choose(theme==1?"en":"ko");
            Settings.Save(Design.Theme,theme,0);
            Settings.Save(Design.All,theme-1,0);
            Settings.Save(Design.Style,theme==1?5:4,0);
            app.OpenSettings();
            var form=app.preferences!;
            var nav=form.Controls[0];
            int n=0;
            foreach(var name in nav.Controls.OfType<Button>().Where(b=>b.Text.StartsWith("  ")).Select(b=>b.Text).ToArray())
            {
                nav.Controls.OfType<Button>().Single(b=>b.Text==name).PerformClick();
                Application.DoEvents();
                using var image=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(image,new Rectangle(Point.Empty,image.Size));
                image.Save($"shots/{theme}-{n++}.png",System.Drawing.Imaging.ImageFormat.Png);
            }
            Check(n==9);
            form.Close();
            Application.DoEvents();
        }
        // 설정 창을 열어 둔 채 다른 곳에서 순서를 바꾼 뒤 설정 창에서 옮겨도 칸이 사라지거나 겹치지 않는다
        app.ChooseOrder(Settings.StandardOrder.ToArray());
        app.OpenSettings();
        var ui=app.preferences!;
        ui.Controls[0].Controls.OfType<Button>().Where(b=>b.Text.StartsWith("  ")).ElementAt(3).PerformClick();
        Application.DoEvents();
        Button Up(int row) => ui.Controls[1].Controls.OfType<Button>().Where(b=>b.Text=="↑").ElementAt(row);
        var stale=Up(3);
        app.ChooseOrder([Pane.Gemini,Pane.Sessions,Pane.Claude,Pane.Codex]);
        stale.PerformClick();
        Application.DoEvents();
        Check(app.order.SequenceEqual([Pane.Gemini,Pane.Sessions,Pane.Claude,Pane.Codex]));
        using(var menu=app.OrderMenu()) menu.DropDownItems[4].PerformClick();
        Up(3).PerformClick();
        Application.DoEvents();
        Check(app.order.SequenceEqual([Pane.Gemini,Pane.Sessions,Pane.Claude,Pane.Codex]));  // Codex 가 위로 갔다가(메뉴) Claude 가 다시 위로(설정 창)
        app.ChooseOrder(Settings.StandardOrder.ToArray());
        ui.Close();
        Application.DoEvents();
        app.ChooseAppearance(Settings.DisplayMode,2);
        Check(!app.Visible && app.notification.Visible && Settings.Read(Settings.DisplayMode)==2);
        app.OpenSettings();
        app.preferences!.Close();
        Application.DoEvents();
        Check(!app.IsDisposed && app.notification.Visible);
        app.notification.Dispose();
        return 0;
    }
}
