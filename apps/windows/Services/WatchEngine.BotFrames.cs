using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using DingPin.Windows.Models;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace DingPin.Windows.Services;

public sealed partial class WatchEngine
{
    private static (ulong Signature, byte[] Grid, List<(int X,int Y)> Dots) ProbeBot(byte[] pixels, int stride, int x0, int y0, int w, int h, int edge)
    {
        var grid = new byte[112 * 72];
        var hash = 14695981039346656037UL;
        int Index(int x, int y) => ((y + y0) * stride + x + x0) * 4;
        for (int y = 0; y < 72; y++) for (int x = 0; x < 112; x++)
        {
            var i = Index(x*w/112, y*h/72);
            var v = grid[y*112+x] = (byte)((pixels[i]+2*pixels[i+1]+pixels[i+2])/4);
            hash = (hash ^ (ulong)(v >> 4)) * 1099511628211UL;
        }
        for (int y = 0; y < h; y += 7)
            for (int x = 0; x < w; x += 9)
                hash = (hash ^ (ulong)(pixels[Index(x, y) + 1] >> 4)) * 1099511628211UL;
        var dots = new List<(int X, int Y)>();
        bool Blue(int x, int y)
        {
            var i = Index(x,y);
            return pixels[i] > 150 && pixels[i] - pixels[i+2] > 68 && pixels[i] - pixels[i+1] > 38;
        }
        for (var y = 3; edge > 0 && y < h-3 && dots.Count < 120; y += 2)
        {
            for (var x = 4; x < edge; x += 3)
            {
                if (!Blue(x,y)) continue;
                var left = x;
                while (left > 0 && Blue(left-1,y)) left--;
                while (x < edge && Blue(x,y)) x++;
                if (x-left is < 6 or > 32) continue;
                var mid = (left+x)/2; var top = y; var end = y;
                while (top > 0 && y-top <= 32 && Blue(mid,top-1)) top--;
                while (end+1 < h && end-y <= 32 && Blue(mid,end+1)) end++;
                var cy = (top+end)/2;
                if (Math.Abs(x-left-(end-top+1)) > 2 || Math.Abs(y-cy) > 1 || Blue(left,top) || Blue(x-1,end)) continue;
                if (dots.Any(d => Math.Abs(d.X-mid)<4 && Math.Abs(d.Y-cy)<4)) continue;
                dots.Add((mid,cy)); hash = (hash ^ (ulong)(mid + cy*w)) * 1099511628211UL;
            }
        }
        return (hash,grid,dots);
    }

    private static readonly Lazy<OcrEngine?> SharedOcrEngine = new(() => OcrEngine.TryCreateFromUserProfileLanguages());

    internal static async Task<(OcrResult Ocr, int OcrWidth)> ReadBotTextFromBgra(byte[] bgra, int width, int height)
    {
        var reader = SharedOcrEngine.Value ?? throw new InvalidOperationException("请安装 Windows OCR 语言包");
        var ocrPixels = bgra;
        int ocrW = width, ocrH = height;
        var maxEdge = Math.Max(width, height);
        if (maxEdge > 1600)
        {
            var scale = 1600.0 / maxEdge;
            ocrW = Math.Max(1, (int)Math.Round(width * scale));
            ocrH = Math.Max(1, (int)Math.Round(height * scale));
            ocrPixels = ScaleCanvasPixels(bgra, width, height, ocrW, ocrH);
        }
        using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(
            ocrPixels.AsBuffer(),
            BitmapPixelFormat.Bgra8,
            ocrW,
            ocrH,
            BitmapAlphaMode.Ignore);
        return (await reader.RecognizeAsync(bitmap), ocrW);
    }

    private static Dictionary<string,bool> BotRows(OcrResult ocr, int width, int height, int edge, List<(int X,int Y)> dots, bool custom, int ocrWidth)
    {
        var scale = (double)width / Math.Max(1, ocrWidth);
        var lines = ocr.Lines.Where(l => l.Words.Count > 0 && l.Text.Length >= 2).Select(l =>
        {
            var box = l.Words[0].BoundingRect;
            return (Title: l.Text, X: box.Left*scale, Right: l.Words.Last().BoundingRect.Right*scale,
                Y: (box.Top + box.Height/2)*scale, H: box.Height*scale);
        }).Where(l => l.Right < edge && (custom || l.Y > height*0.085 && l.X > 2*l.H)).OrderBy(l => l.Y).ToList();
        var leading = lines.Count == 0 ? 0 : lines.Min(l => l.X);
        var group = "";
        var rows = new List<(string Key,bool Unread)>();
        foreach (var l in lines)
        {
            if (!custom && l.X < leading + Math.Max(8,l.H*0.55)) { group = l.Title.Trim('•',' '); continue; }
            if (!custom && (l.X > leading + l.H*3 || group.Length == 0)) continue;
            rows.Add((group.Length == 0 ? l.Title : group + " / " + l.Title,
                dots.Any(d => d.X > l.Right && Math.Abs(d.Y-l.Y) < Math.Max(4,l.H*0.65))));
        }
        return rows.GroupBy(r => r.Key).Where(g => g.Count() == 1).ToDictionary(g => g.Key, g => g.Single().Unread);
    }

    private void CheckPendingBot(BotRun b, PinSession pin, BotSignals state)
    {
        if (state.Pending is not { } next) return;
        if ((DateTime.UtcNow-next.At).TotalSeconds > 20) { state.Pending = null; return; }
        if (b.Thinking || (DateTime.UtcNow-b.LastAi).TotalSeconds <= 10 || b.Signals.Values.Any(s => s.Pending?.At < next.At)) return;
        state.Pending = null;
        state.BufferedDeltas.Clear();
        AnalyzeBot(b, next.Text, pin, observation: string.IsNullOrEmpty(next.Frame) ? null : next.Frame, observed: next.At.ToLocalTime());
    }

    // The caller owns the reusable BGRA buffer. Copy only the selected region when the gate opens.
    private void ObserveBot(PinSession pin, byte[] pixels, int width, int height)
    {
        foreach (var bot in BotsFor(pin.Id).Where(b => !b.Paused && b.Profile.Screen).ToArray())
            ObserveBot(bot, pin, pixels, width, height);
    }
    private void ObserveBot(BotRun b, PinSession pin, byte[] pixels, int width, int height)
    {
        if (!CheckSource(b,pin)) return;
        if (b.Status == "等待原窗恢复画面") b.Status = "正在关注";
        var state = b.Signals[pin.Id];
        if (state.Reading) return;
        var profile = b.Profile;
        if (profile.Template.Supports("stalled") && !state.Stalled && (DateTime.UtcNow-state.Changed).TotalMinutes >= 5)
        {
            state.Stalled = true; NotifyBot(b, pin, "进度画面已静止五分钟，请检查"); SessionsChanged?.Invoke();
        }
        var area = profile.Area;
        var x = (int)(area.Left * width); var y = (int)(area.Top * height);
        var w = Math.Min(width-x,(int)(area.Width*width)); var h = Math.Min(height-y,(int)(area.Height*height));
        if (w < 10 || h < 10 || x < 0 || y < 0) { PauseBot(b, "所选区域过小"); return; }
        var edge = !profile.Template.Supports("sessionRows") ? 0 : area.Width < 0.95 ? w : Math.Min(1024, w*3/5);
        var (hash, grid, dots) = ProbeBot(pixels,width,x,y,w,h,edge);
        var manual = state.Mark;
        if (!manual && state.Signature == hash) { CheckPendingBot(b,pin,state); return; }
        var observedAt = DateTime.Now;
        var crop = new byte[w*h*4];
        for (var row = 0; row < h; row++) System.Buffer.BlockCopy(pixels, ((row+y)*width+x)*4, crop, row*w*4, w*4);
        state.Mark = false; state.Reading = true;
        _ = Task.Run(async () =>
        {
            try
            {
                var (ocr, ocrWidth) = await ReadBotTextFromBgra(crop, w, h);
                var text = string.Join("\n", ocr.Lines.Select(l => l.Text));
                var rows = edge == 0 ? new Dictionary<string,bool>() : BotRows(ocr,w,h,edge,dots,area.Width < 0.95, ocrWidth);
                var jpeg = (manual || profile.Pictures || !profile.Local) ? EncodeScaledBgraToJpegBase64(crop, w, h, 1440) : null;
                lock (_lock)
                {
                    if (b.Signals.GetValueOrDefault(pin.Id) != state) return;
                    if (!CheckSource(b,pin)) return;
                    if (new[] { "验证码", "一次性密码", "verification code", "one-time password", "enter your password", "输入密码", "输入你的密码", "password:", "password=" }.Any(t => text.Contains(t, StringComparison.OrdinalIgnoreCase)))
                    {
                        if (profile.Audio) { PauseBot(b, "敏感窗口 · 已暂停"); return; }
                        b.Frame = null; state.Pending = null; state.BufferedDeltas.Clear(); state.Text = ""; state.Signature = hash;
                        b.Status = "已跳过敏感画面 · 自动等待恢复";
                        return;
                    }
                    if (b.Status.StartsWith("已跳过敏感画面")) b.Status = "正在关注";
                    var now = DateTime.UtcNow;
                    if (state.Text != text) { state.Changed = now; state.Stalled = false; }
                    var intent = WatchIntentSpec.Compile(b.Focus, profile.TemplateId, profile.Template.Purpose);
                    var hits = state.Check(profile,text,rows, profile.Local ? intent.ExtractedKeywords : null).ToList();
                    b.Frame = jpeg;
                    if (jpeg != null) b.FrameTime = now;
                    while (b.Photos.Count > 0 && (now-b.Photos.Peek()).TotalHours >= 1) b.Photos.Dequeue();
                    var triggered = profile.Notify && !Quiet(b.Focus) && hits.Any(hit => BotSignals.Allows(b.Focus,hit));
                    if (jpeg != null && (manual || profile.Pictures && b.Photos.Count < 20 && (triggered || (now-b.LastPhoto).TotalSeconds > 4 &&
                        (state.Saved == null || state.Saved.Zip(grid, (a,v) => Math.Abs(a-v)).Average() > 255*0.045))))
                    {
                        var name = Guid.NewGuid() + ".jpg";
                        Directory.CreateDirectory(b.File.Folder);
                        File.WriteAllBytes(Path.Combine(b.File.Folder,name),Convert.FromBase64String(jpeg));
                        AddEvent(b,pin.Title,text[..Math.Min(380,text.Length)],name,observedAt,pin.Id);
                        state.Saved = grid;
                        if (!manual) { b.Photos.Enqueue(now); b.LastPhoto = now; }
                    }
                    if (profile.Template.Supports("sessionRows")) b.Status = rows.Count == 0 ? "会话列表不可辨认 · 仅检查正文" : "正在关注可见会话";
                    var hookFresh = HasRecentHook(pin.Id);
                    var firedLocal = hookFresh;
                    if (!hookFresh)
                    {
                        foreach (var hit in hits)
                            if (NotifyBot(b,pin,hit,observedAt)) firedLocal = true;
                    }
                    var allowsAlertAi = !profile.Template.Supports("notes") || intent.WantsSemanticAI;
                    var textChanged = state.Text != text && text.Length > 0;
                    var visualDelta = state.PreviousGrid != null ? state.PreviousGrid.Zip(grid, (a, v) => Math.Abs(a - v)).Average() : 0.0;
                    var visualChanged = state.PreviousGrid != null && intent.VisualChangeTriggersAI && visualDelta >= 255 * 0.035 && jpeg != null;
                    var allowInitial = !state.Signature.HasValue && intent.AlertOnInitialState && text.Length > 0;
                    if (!profile.Local && profile.Mode != "realtime" && allowsAlertAi && !Quiet(b.Focus) && (textChanged || visualChanged || allowInitial))
                    {
                        if (firedLocal)
                        {
                            state.Pending = null;
                            state.BufferedDeltas.Clear();
                        }
                        else
                        {
                            var delta = BotObservationContext.ExtractAddedLines(state.Text, text);
                            if (delta.Length > 0 && (state.BufferedDeltas.Count == 0 || state.BufferedDeltas[^1] != delta))
                            {
                                state.BufferedDeltas.Add(delta[..Math.Min(400, delta.Length)]);
                                if (state.BufferedDeltas.Count > 3) state.BufferedDeltas.RemoveAt(0);
                            }
                            var contextPayload = BotObservationContext.Build(state.Text, text, state.BufferedDeltas);
                            state.Pending = (observedAt.ToUniversalTime(), contextPayload, jpeg ?? "");
                        }
                    }
                    else if (firedLocal || text.Length == 0)
                    {
                        state.Pending = null;
                    }
                    state.PreviousGrid = grid;
                    CheckPendingBot(b,pin,state);
                    state.Signature = hash; state.Text = text; UpdateBotNotes(b);
                }
            }
            catch (Exception e)
            {
                lock (_lock) if (b.Signals.GetValueOrDefault(pin.Id) == state) PauseBot(b, "无法读取或保存画面 · " + e.Message);
            }
            finally
            {
                lock (_lock) state.Reading = false;
                if (b.Paused) RefreshSchedule();
                SessionsChanged?.Invoke();
            }
        });
    }
}
