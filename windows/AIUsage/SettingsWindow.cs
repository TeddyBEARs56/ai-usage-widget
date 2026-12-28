using Microsoft.Win32;
using System.Runtime.InteropServices;
using static AIUsage.L10n;

namespace AIUsage;

sealed partial class MainForm
{
    SettingsWindow? preferences;
    void OpenSettings()
    {
        if (preferences == null || preferences.IsDisposed)
        {
            preferences = new SettingsWindow(this);
            preferences.FormClosed += (_, _) => preferences = null;
            preferences.Show();
        }
        else
        {
            preferences.WindowState = FormWindowState.Normal;
            preferences.Rebuild();
        }
        preferences?.Activate();
    }

    sealed partial class SettingsWindow : Form
    {
        readonly MainForm app;
        readonly Panel nav = new(), page = new() { AutoScroll = true };
        readonly System.Windows.Forms.Timer systemTimer = new() { Interval = 1500 };
        readonly Font heading, title;
        readonly ToolTip help = new();
        int current, y, example;
        bool dark;
        Color surface, active, secondary;
        Panel? preview;
        int D(int value) => (int)Math.Round(value * DeviceDpi / 96.0);
        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

        [DllImport("user32.dll")] static extern bool ReleaseCapture();
        [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr w, IntPtr l);
        void DragTitle(object? sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left || PointToClient(Cursor.Position).Y > D(75)) return;
            ReleaseCapture();
            SendMessage(Handle, 0xA1, 2, 0);
        }
        public SettingsWindow(MainForm app)
        {
            this.app = app;
            Icon = app.Icon;
            Font = new Font("Segoe UI", 10);
            heading = new Font(Font, FontStyle.Bold);
            title = new Font(Font.FontFamily, 17, FontStyle.Bold);
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.None;
            MaximizeBox = false;
            Controls.AddRange([nav, page]);
            KeyPreview = true;
            KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Close(); };
            nav.MouseDown += DragTitle;
            page.MouseDown += DragTitle;
            nav.Paint += (_, e) =>
            {
                var g = e.Graphics;
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                Box(g, new RectangleF(D(21), D(26), D(36), D(36)), D(11), Hex(0x6958F2));
                for (int i = 0; i < 3; i++)
                    Box(g, new RectangleF(D(29 + 7 * i), D(45 - i * 5), D(5), D(9 + 5 * i)), D(2), Color.White);
            };
            Load += (_, _) => { Rebuild(); CenterToScreen(); systemTimer.Start(); };
            DpiChanged += (_, _) => BeginInvoke(Rebuild);
            systemTimer.Tick += (_, _) => { if (dark != IsDark()) Rebuild(); };
        }
        protected override void Dispose(bool disposing)
        {
            if (disposing) { systemTimer.Dispose(); help.Dispose(); heading.Dispose(); title.Dispose(); }
            base.Dispose(disposing);
        }
        static bool IsDark()
        {
            int mode = Settings.Read(Design.Theme);
            if (mode != 0) return mode == 2;
            try
            {
                return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { return false; }
        }
        void Change(Action act)
        {
            act();
            if (!IsDisposed && !app.IsDisposed) BeginInvoke(Rebuild);
        }
        void Set(Settings.PetSetting setting, int value)
        {
            int saved = Settings.Save(setting, value, Settings.Read(setting));
            if (setting == Design.Button)
            {
                app.ShowInTaskbar = saved == 1;
                app.notification.Visible = app.NeedsTray || app.balloons.Busy;
            }
            if (setting == Design.Bar) app.widgetBar = saved;
            app.Redraw();
            if (app.IsHandleCreated) app.SyncTaskbar();
        }
        TControl Add<TControl>(TControl c, int x, int top, int w, int h, bool side = false) where TControl : Control
        {
            c.SetBounds(D(x), D(top), D(w), D(h));
            (side ? nav : page).Controls.Add(c);
            return c;
        }
        Label LabelAt(string label, int x, int top, int width, int height, Font? font = null, bool side = false) =>
            Add(new Label
            {
                Text = label,
                Font = font ?? Font,
                TextAlign = ContentAlignment.MiddleLeft,
                UseMnemonic = false,
                AutoEllipsis = true
            }, x, top, width, height, side);
        Tile Btn(string label, int x, int top, int width, Action run, bool selected = false, bool side = false, int height = 34)
        {
            var b = Add(new Tile(this)
            {
                Text = label,
                Selected = selected,
                Side = side,
                FlatStyle = FlatStyle.Flat,
                Cursor = Cursors.Hand,
                Font = selected ? heading : Font,
                UseMnemonic = false
            }, x, top, width, height, side);
            b.FlatAppearance.BorderSize = 0;
            b.Click += (_, _) => { if (!b.Picker) { if (b.Quiet && b.Symbol == 10) run(); else Change(run); } };
            help.SetToolTip(b, label);
            return b;
        }
        void Section(string label) { LabelAt(label, 24, y, 612, 34, heading); y += 38; }
        void Note(string label)
        {
            int h = Math.Max(34, (int)Math.Ceiling(TextRenderer.MeasureText(label, Font, new Size(D(600), 9999), TextFormatFlags.WordBreak).Height * 96.0 / DeviceDpi) + 10);
            LabelAt(label, 24, y, 608, h).ForeColor = secondary; y += h + 6;
        }
        Switch Toggle(string label, bool on, Action act, bool enabled = true)
        {
            var box = Add(new Switch(this) { Cursor = Cursors.Hand, Text = label, Checked = on, Enabled = enabled, AutoEllipsis = true, UseMnemonic = false }, 24, y, 606, 34);
            box.Click += (_, _) => Change(act);
            y += 46;
            return box;
        }
        void Options(string[] names, int chosen, Action<int> run, int columns = 0, bool bars = false)
        {
            if (columns == 0) columns = names.Length;
            bool modes = current == 0;
            int stride = 616 / columns, h = bars ? 78 : modes ? 84 : 46;
            for (int i = 0; i < names.Length; i++)
            {
                int k = i;
                var btn = Btn(names[k], 24 + (k % columns) * stride, y + (k / columns) * h, stride - (bars || modes ? 10 : 6), () => run(k), k == chosen, false, h - 8);
                if (bars) btn.Bar = k;
                else if (modes) btn.Symbol = new[] { 16, 1, 17 }[k];
                else btn.Segment = true;
            }
            y += h * ((names.Length + columns - 1) / columns) + 8;
        }
        void Choose(string label, string[] names, int selected, Action<int> run, bool enabled = true)
        {
            LabelAt(label, 24, y, 275, 34);
            var b = Btn(names[Math.Max(0, selected)], 304, y, 326, () => { }, false, false, 38);
            b.Picker = true;
            b.Enabled = enabled;
            b.AccessibleName = label + " " + b.Text;
            var menu = new ContextMenuStrip { BackColor = surface, ForeColor = ForeColor, Font = Font, ShowImageMargin = false, ShowCheckMargin = false };
            b.Disposed += (_, _) => menu.Dispose();
            for (int i = 0; i < names.Length; i++)
            {
                int k = i;
                menu.Items.Add(new ToolStripMenuItem(names[i], null, (_, _) => Change(() => run(k)))
                {
                    AutoSize = false,
                    Width = b.Width,
                    Height = D(35),
                    BackColor = i == selected ? active : surface,
                    ForeColor = i == selected ? accent : ForeColor
                });
            }
            b.Click += (_, _) => menu.Show(b, 0, b.Height);
            y += 52;
        }
        void Row(string label, Action run) { Btn(label, 24, y, 606, run, false, false, 42); y += 52; }
        void Theme()
        {
            LabelAt(T("설정창 모양"), 24, y, 150, 38, heading);
            string[] themes = [T("시스템 설정 따르기"), T("라이트 모드"), T("다크 모드")];
            for (int i = 0; i < 3; i++)
            {
                int k = i;
                var option = Btn(themes[k], 174 + k * 154, y, 148, () => Set(Design.Theme, k), Settings.Read(Design.Theme) == k, false, 38);
                option.Segment = true;
            }
            y += 54;
        }
        void All() => Toggle("All gauges", Settings.Read(Design.All) == 1, () => Set(Design.All, 1 - Settings.Read(Design.All)));
        public void UpdatePreview() { if (preview is { IsDisposed: false }) preview.Invalidate(); }
        void Preview(bool vertical = false, bool sample = false)
        {
            var box = Add(new Panel(), 24, y, 606, !sample && Settings.Read(Design.All) == 1 ? 124 : 82);
            if (!sample) preview = box;
            box.Paint += (_, e) =>
            {
                e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                Box(e.Graphics, new RectangleF(1, 1, box.Width - 2, box.Height - 2), D(15), Hex(0x151925), dark ? this.line : Hex(0x151925));
                int style = vertical ? 4 : Settings.Read(Design.Style), meter = Settings.Read(Design.Meter);
                var groups = app.GaugeGroups();
                if (sample)
                {
                    int[][] values = [[8, 36, 86], [0, 10, 100], [64, 72, 24]];
                    groups = new[] { Pane.Claude, Pane.Codex, Pane.Gemini }.Select((p, i) => new TaskbarGauge.Group(p,
                        [new("", values[example][i], i == 1 ? "7d" : "5h")])).ToList();
                }
                float scale = DeviceDpi / 96f * app.taskbarSize / 100;
                var line = new GaugeStrip(groups, 0, scale, style, meter);
                GaugeStrip[] rows = line.Size.Width < D(590) ? [line] : groups.Select(group => new GaugeStrip([group], 0, scale, style, meter)).ToArray();
                int rowHeight = Math.Min(D(38), box.Height / rows.Length);
                int top = (box.Height - rowHeight * rows.Length) / 2;
                int widest = rows.Max(row => row.Size.Width);
                float fit = Math.Min(1f, D(590) / (float)widest);
                foreach (var strip in rows)
                {
                    var state = e.Graphics.Save();

                    e.Graphics.TranslateTransform((box.Width - widest * fit) / 2, top + (rowHeight - strip.Size.Height * fit) / 2);
                    e.Graphics.ScaleTransform(fit, fit);
                    strip.Paint(e.Graphics, false);
                    e.Graphics.Restore(state);
                    top += rowHeight;
                }
            };
            y += !sample && Settings.Read(Design.All) == 1 ? 134 : 92;
        }
        public void Rebuild()
        {
            if (IsDisposed) return;
            SuspendLayout();
            page.SuspendLayout();
            nav.SuspendLayout();
            help.RemoveAll();
            preview = null;
            foreach (var panel in new[] { nav, page })
            {
                while (panel.Controls.Count > 0) panel.Controls[0].Dispose();
                panel.AutoScrollPosition = Point.Empty;
            }
            dark = IsDark();
            int flag = dark ? 1 : 0;
            DwmSetWindowAttribute(Handle, 20, ref flag, sizeof(int));
            BackColor = Hex(dark ? 0x191C25 : 0xF7F8FC);
            ForeColor = Hex(dark ? 0xF4F5FB : 0x1B2031);
            surface = Hex(dark ? 0x222632 : 0xFFFFFF);
            active = Hex(dark ? 0x353151 : 0xECE9FF);
            accent = Hex(dark ? 0xB3A6FF : 0x5E46D1);
            line = Hex(dark ? 0x373C4A : 0xDBDFEB);
            secondary = Hex(dark ? 0xB1B8CD : 0x57627B);
            nav.BackColor = Hex(dark ? 0x12151D : 0xFFFFFF);
            int corners = 2;
            DwmSetWindowAttribute(Handle, 33, ref corners, sizeof(int));
            Text = T("AI 사용량 설정");
            var area = Screen.FromControl(this).WorkingArea;
            ClientSize = new Size(Math.Min(D(920), area.Width - D(22)), Math.Min(D(684), area.Height - D(58)));
            nav.SetBounds(0, 0, D(244), ClientSize.Height);
            nav.AutoScroll = true;
            page.SetBounds(nav.Width, 0, ClientSize.Width - nav.Width, ClientSize.Height);
            string[] pages = [T("일반"), T("작업 표시줄"), T("모양"), T("표시 항목 및 순서"), T("크기 및 투명도"), T("알림"), T("사용 추이"), T("연결 관리"), T("세로 막대 디자인")];
            LabelAt("AI Usage", 68, 18, 168, 34, title, true).MouseDown += DragTitle;
            LabelAt(T("설정") + "   /   " + Updater.Current, 70, 50, 162, 20, Font, true).ForeColor = secondary;
            for (int i = 0; i < pages.Length; i++)
            {
                int k = i;
                Btn("  " + pages[k], 14, 94 + k * 48, 210, () => current = k, k == current, true, 42).Symbol = k;
            }
            Btn(T("완료"), 18, Math.Max(544, (int)(ClientSize.Height * 96f / DeviceDpi) - 66), 204, Close, false, true, 42).Primary = true;
            LabelAt(current == 8 ? "Vertical Gauges" : pages[current], 24, 16, 480, 48, title).MouseDown += DragTitle;
            var mini = Btn("−", 562, 19, 34, () => WindowState = FormWindowState.Minimized);
            mini.Symbol = 10; mini.Quiet = true;
            var close = Btn("×", 602, 19, 34, Close);
            close.Symbol = 9; close.Quiet = true;
            y = 82;
            switch (current)
            {
                case 0:
                    Note(T("AI 사용량을 표시할 위치를 선택하세요."));
                    Options([T("떠 있는 창"), T("작업 표시줄"), T("상태 아이콘만 표시")], app.displayMode, k => app.ChooseAppearance(Settings.DisplayMode, k));
                    Toggle(T("작업 표시줄 단추 표시"), app.ShowInTaskbar, () => Set(Design.Button, app.ShowInTaskbar ? 0 : 1));
                    Note(T("단추를 숨기면 알림 영역 아이콘에서 설정을 열 수 있습니다."));
                    Toggle(T("Windows 시작할 때 자동으로 열기"), AutoStart.IsOn, () => AutoStart.Set(!AutoStart.IsOn));
                    Theme();
                    string[] codes = ["auto", .. L10n.Codes];
                    Choose(T("언어"), [T("시스템 언어 사용"), .. L10n.Codes.Select(c => L10n.NativeNames[c])], Array.IndexOf(codes, L10n.Choice), i => app.ChooseLanguage(codes[i]));
                    Note(T("언어를 선택하면 설정창, 위젯, 메뉴, 알림에 바로 적용됩니다."));
                    Row(T("위치 초기화"), () => app.PlaceWindow(true));
                    break;
                case 1: Limits(); break;
                case 2:
                    Theme();
                    Section(T("위젯 잔량 막대"));
                    Options(Design.Bars, app.widgetBar, i => Set(Design.Bar, i), 4, true);
                    y += 4;
                    LabelAt("Taskbar Style", 24, y, 325, 34, heading);
                    int old = y;
                    var allToggle = Toggle("All gauges", Settings.Read(Design.All) == 1, () => Set(Design.All, 1 - Settings.Read(Design.All)));
                    allToggle.SetBounds(D(497), D(old), D(134), D(34));
                    Options(Design.Styles, Settings.Read(Design.Style), i => Set(Design.Style, i));
                    LabelAt("Live preview", 24, y, 285, 34, heading);
                    Btn("Vertical options →", 464, y, 174, () => current = 8).Quiet = true;
                    y += 40;
                    Preview();
                    y += 46;
                    break;
                case 3: LayoutOptions(); break;
                case 4:
                    Note(T("글자는 선명하게 유지하고 배경만 투명하게 조절합니다."));
                    var sizes = new[] { Settings.Background, Settings.WindowSize, Settings.TextSize, Settings.TaskbarSize };
                    string[] labels = [T("배경 투명도"), T("창 크기"), T("글자 크기"), T("작업 표시줄 크기")];
                    for (int i = 0; i < sizes.Length; i++)
                    {
                        var setting = sizes[i];
                        Choose(labels[i], i == 0 ? ["0%", "30%", "52%", "74%"] : setting.Values.Select(n => n + "%").ToArray(),
                            Array.IndexOf(setting.Values, Settings.Read(setting)), k => app.ChooseAppearance(setting, setting.Values[k]));
                    }
                    Row(T("크기와 투명도 초기화"), () => { foreach (var s in sizes) app.ChooseAppearance(s, s.Default); });
                    break;
                case 5:
                    Toggle(T("한도 알림"), Settings.LimitAlerts, app.ToggleAlerts);
                    Note(T("한도가 10% 이하로 남거나 초기화되면 알립니다."));
                    Toggle(T("모델별 한도 알림"), app.modelAlerts, app.ToggleModelAlerts, Settings.LimitAlerts);
                    Note(T("모델별 한도를 숨겨도 Fable과 Claude·GPT 공유 한도 알림을 받습니다."));
                    Warning();
                    break;
                case 6:
                    Note(T("주간 사용량, 초기화 날짜, 지난 4주간의 일별 사용량을 확인하세요."));
                    Row(T("사용 추이 열기"), app.OpenTrend);
                    break;
                case 7:
                    Note(T("이 컴퓨터에서 로그인한 CLI로 사용량을 확인합니다."));
                    Row(T("Claude Code 상태 표시줄 연결"), () => { ClaudeLink.Ask(fromMenu: true); app.RefreshLocal(); });
                    Toggle(T("CLI 자동 업데이트 (Claude·Codex·agy)"), Settings.CliAutoUpdate, () => Settings.CliAutoUpdate = !Settings.CliAutoUpdate);
                    Row(T("업데이트 확인 (지금 {0})", Updater.Current), () => app.CheckForUpdate(true));
                    if (!Installer.IsInstalled) Row(T("설치(시작 메뉴에 등록)"), () => { if (Installer.InstallAndRelaunch(app.mutex)) app.Close(); });
                    break;
                case 8:
                    Options(Design.Meters, Settings.Read(Design.Meter), i => Set(Design.Meter, i));
                    Preview(true);
                    Section("Examples");
                    Options(["Low", "Empty & full", "Typical"], example, i => example = i);
                    Preview(true, true);
                    Row("Apply Vertical", () => { Set(Design.Style, 4); current = 2; });
                    break;
            }
            if (current == 2)
                Btn(T("모양 초기화"), 460, y - 40, 170, () =>
                {
                    foreach (var option in new[] { Design.Bar, Design.Style, Design.All, Design.Meter })
                        Set(option, option.Default);
                });
            if (current != 8) LabelAt(T("변경 사항은 자동으로 저장됩니다."), 24, current == 2 ? y - 40 : y + 8, current == 2 ? 425 : 606, 35).ForeColor = secondary;
            page.ResumeLayout(true);
            nav.ResumeLayout(true);
            ResumeLayout(true);
        }
        void Warning() => Toggle(T("다른 한도의 잔량 부족 표시"), Settings.Read(Design.Warn) == 1,
            () => Set(Design.Warn, 1 - Settings.Read(Design.Warn)));
        void Limits()
        {
            Note(T("서비스마다 한도 하나를 고정하거나 잔량이 가장 적은 한도를 자동으로 표시합니다."));
            Preview();
            All();
            bool all = Settings.Read(Design.All) == 1;
            foreach (var p in app.Panes)
            {
                var visible = app.GaugePanes.Contains(p);
                var hidden = Design.Hide(p);
                var service = Toggle(p.ToString(), visible, () =>
                {
                    foreach (var q in app.GaugePanes) Settings.Save(Design.Hide(q), 0, 0);
                    Set(hidden, visible ? 1 : 0);
                }, !visible || app.GaugePanes.Length > 1);
                service.Provider = p;
                var windows = app.SnapshotFor(p).VisibleWindows(app.showModels).ToList();
                if (all || !visible)
                {
                    if (visible) service.Detail = string.Join("  ·  ", windows.Select(Design.Short));
                    continue;
                }
                var pin = Settings.Pin(p);
                List<string> keys = ["", .. windows.Select(Design.Id)];
                List<string> labels = [T("최소 잔량 자동 선택"), .. windows.Select(w => $"{Design.Short(w)}    {w.LeftPercent(app.now)}%")];
                if (!keys.Contains(pin)) { keys.Add(pin); labels.Add(T("고정한 한도 확인 불가")); }
                Choose(windows.Count == 0 ? T("사용량을 불러오는 중") : T("남은 한도"),
                    labels.ToArray(), keys.IndexOf(pin), i => { Settings.Pin(p, keys[i]); app.Redraw(); }, visible && !all);
            }
            if (!all) Warning();
            Note(T("고정한 한도를 확인할 수 없으면 잔량이 가장 적은 한도를 대신 표시합니다. 전체 게이지를 선택하면 모든 기간을 표시합니다."));
        }
        void LayoutOptions()
        {
            Section(T("위젯 표시 항목"));
            for (int i = 0; i < app.order.Length; i++)
            {
                int index = i;
                var p = app.order[i];
                bool session = p == Pane.Sessions, shown = session ? app.showSessions : app.Shows(p);
                bool folded = p switch { Pane.Sessions => app.sessionsFolded, Pane.Claude => app.claudeFolded, Pane.Codex => app.codexFolded, _ => app.geminiFolded };
                var check = Add(new Switch(this) { Provider = p, Cursor = Cursors.Hand, Text = session ? T("세션") : p.ToString(), Checked = shown, Enabled = session || !shown || app.Panes.Length > 1 }, 24, y, 220, 36);
                check.Click += (_, _) => Change(() =>
                {
                    if (session) app.ToggleSessionDisplay();
                    else app.SetShown(p == Pane.Claude ? !shown : app.showClaude, p == Pane.Codex ? !shown : app.showCodex, p == Pane.Gemini ? !shown : app.showGemini);
                });
                Btn(folded ? T("펼치기") : T("접기"), 300, y, 130, () => app.ToggleFold(p.ToString().ToLowerInvariant())).Enabled = shown;
                void Move(int step)
                {
                    var list = app.order.ToList();
                    int to = Math.Clamp(list.IndexOf(p) + step, 0, list.Count - 1);  // 이 창을 그린 뒤 순서가 바뀌었을 수 있어 지금 자리에서 센다
                    list.Remove(p);
                    list.Insert(to, p);
                    app.ChooseOrder(list.ToArray());
                }
                var grip = Btn("≡", 250, y, 40, () => { });
                grip.MouseDown += (_, e) => { if (e.Button == MouseButtons.Left) grip.DoDragDrop(p.ToString(), DragDropEffects.Move); };
                grip.AllowDrop = true;
                grip.DragEnter += (_, e) => { if (e.Data?.GetDataPresent(DataFormats.StringFormat) == true) e.Effect = DragDropEffects.Move; };
                grip.DragDrop += (_, e) =>
                {
                    if (Enum.TryParse<Pane>(e.Data?.GetData(DataFormats.StringFormat) as string, out var from) && Enum.IsDefined(from))
                    {
                        var list = app.order.ToList(); list.Remove(from); list.Insert(index, from);
                        Change(() => app.ChooseOrder(list.ToArray()));
                    }
                };
                Btn("↑", 448, y, 82, () => Move(-1)).Enabled = i > 0;
                Btn("↓", 544, y, 82, () => Move(1)).Enabled = i < app.order.Length - 1;
                y += 48;
            }
            Row(T("기본 순서"), () => app.ChooseOrder(Settings.StandardOrder.ToArray()));
            Toggle(T("모델별 한도"), app.showModels, app.ToggleModelDisplay);
            Note(T("제공되는 경우 Fable과 Claude·GPT 공유 한도를 표시합니다."));
        }
    }
}
