using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Shapes;

namespace DingPin.Windows.UI.Controls;

internal static class MarkdownBlockRenderer
{
    private abstract record Block
    {
        internal sealed record Heading(int Level, string Text) : Block;
        internal sealed record Code(string Language, string Content) : Block;
        internal sealed record Table(string[] Headers, List<string[]> Rows) : Block;
        internal sealed record Quote(string Text) : Block;
        internal sealed record Bullet(string Text) : Block;
        internal sealed record Numbered(string Index, string Text) : Block;
        internal sealed record Divider() : Block;
        internal sealed record Paragraph(string Text) : Block;
    }

    private static Brush Res(string key, Color fallback) =>
        Application.Current?.TryFindResource(key) as Brush ?? new SolidColorBrush(fallback);

    internal static StackPanel Build(string markdown, bool collapsible = false, int collapsedBlockLimit = 6, double fontSize = 13.5)
    {
        var blocks = Parse(markdown ?? "");
        var needsCollapse = collapsible && (blocks.Count > collapsedBlockLimit || (markdown?.Length ?? 0) > 480);

        var root = new StackPanel { Margin = new Thickness(0, 2, 0, 2) };
        var contentHost = new StackPanel();
        root.Children.Add(contentHost);

        void Populate(bool expanded)
        {
            contentHost.Children.Clear();
            var visible = (!needsCollapse || expanded)
                ? blocks
                : TrimForCollapsed(blocks, collapsedBlockLimit);

            foreach (var block in visible)
            {
                contentHost.Children.Add(RenderBlock(block, fontSize));
            }
        }

        Populate(expanded: false);

        if (needsCollapse)
        {
            var isExpanded = false;
            var toggle = new Button
            {
                Content = "展开全文",
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 4, 0, 0),
                Padding = new Thickness(8, 3, 8, 3),
                FontSize = Math.Max(11, fontSize - 1.5),
                Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = System.Windows.Input.Cursors.Hand
            };
            toggle.Click += (_, _) =>
            {
                isExpanded = !isExpanded;
                toggle.Content = isExpanded ? "收起" : "展开全文";
                Populate(isExpanded);
            };
            root.Children.Add(toggle);
        }

        return root;
    }

    private static List<Block> TrimForCollapsed(List<Block> blocks, int limit)
    {
        var sliced = blocks.Take(limit).ToList();
        if (sliced.Count == 1)
        {
            if (sliced[0] is Block.Paragraph p && p.Text.Length > 420)
            {
                sliced[0] = new Block.Paragraph(p.Text[..420] + "…");
            }
            else if (sliced[0] is Block.Code c)
            {
                var lines = c.Content.Split('\n');
                if (lines.Length > 10)
                {
                    sliced[0] = new Block.Code(c.Language, string.Join("\n", lines.Take(10)) + "\n…");
                }
            }
        }
        return sliced;
    }

    private static FrameworkElement RenderBlock(Block block, double fontSize)
    {
        var ink = Res("DpInkBrush", Color.FromRgb(17, 18, 20));
        var muted = Res("DpMutedBrush", Color.FromRgb(86, 90, 102));
        var border = Res("DpBorderBrush", Color.FromArgb(30, 17, 18, 20));
        var elevated = Res("DpElevatedBrush", Color.FromRgb(235, 238, 243));
        var accent = Res("DpAccentBrush", Color.FromRgb(37, 99, 235));

        switch (block)
        {
            case Block.Heading h:
            {
                var size = h.Level switch { 1 => fontSize + 2.5, 2 => fontSize + 1.5, _ => fontSize + 0.5 };
                var tb = CreateInlineTextBlock(h.Text, size, ink, FontWeights.Bold);
                tb.Margin = new Thickness(0, h.Level <= 2 ? 6 : 3, 0, 2);
                return tb;
            }
            case Block.Code c:
            {
                var outer = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    BorderBrush = border,
                    BorderThickness = new Thickness(1),
                    Background = elevated,
                    Margin = new Thickness(0, 4, 0, 4)
                };
                var stack = new StackPanel();
                var header = new DockPanel { Margin = new Thickness(10, 5, 8, 5) };
                var copyBtn = new Button
                {
                    Content = "复制",
                    FontSize = Math.Max(10.5, fontSize - 2.5),
                    Foreground = muted,
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(6, 2, 6, 2),
                    Cursor = System.Windows.Input.Cursors.Hand
                };
                DockPanel.SetDock(copyBtn, Dock.Right);
                copyBtn.Click += (_, _) =>
                {
                    try
                    {
                        Clipboard.SetText(c.Content);
                        copyBtn.Content = "已复制";
                    }
                    catch (Exception) { }
                };
                header.Children.Add(copyBtn);
                header.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrWhiteSpace(c.Language) ? "code" : c.Language,
                    FontSize = Math.Max(10.5, fontSize - 2.5),
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.SemiBold,
                    Foreground = muted,
                    VerticalAlignment = VerticalAlignment.Center
                });
                stack.Children.Add(header);
                stack.Children.Add(new Border { Height = 1, Background = border });

                var scroller = new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
                };
                scroller.Content = new TextBox
                {
                    Text = c.Content,
                    IsReadOnly = true,
                    BorderThickness = new Thickness(0),
                    Background = Brushes.Transparent,
                    Foreground = ink,
                    FontFamily = new FontFamily("Consolas"),
                    FontSize = Math.Max(11.5, fontSize - 0.5),
                    Padding = new Thickness(10, 8, 10, 8),
                    TextWrapping = TextWrapping.NoWrap
                };
                stack.Children.Add(scroller);
                outer.Child = stack;
                return outer;
            }
            case Block.Table t:
            {
                var grid = new Grid();
                for (var col = 0; col < t.Headers.Length; col++)
                {
                    grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                }

                var totalRows = 1 + t.Rows.Count;
                for (var r = 0; r < totalRows; r++)
                {
                    grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                }

                for (var col = 0; col < t.Headers.Length; col++)
                {
                    var cellBorder = new Border
                    {
                        Background = elevated,
                        BorderBrush = border,
                        BorderThickness = new Thickness(0, 0, col < t.Headers.Length - 1 ? 1 : 0, 1),
                        Padding = new Thickness(10, 6, 10, 6),
                        MinWidth = 72
                    };
                    cellBorder.Child = CreateInlineTextBlock(t.Headers[col], Math.Max(11.5, fontSize - 0.5), ink, FontWeights.SemiBold);
                    Grid.SetRow(cellBorder, 0);
                    Grid.SetColumn(cellBorder, col);
                    grid.Children.Add(cellBorder);
                }

                for (var r = 0; r < t.Rows.Count; r++)
                {
                    var row = t.Rows[r];
                    for (var col = 0; col < t.Headers.Length; col++)
                    {
                        var val = col < row.Length ? row[col] : "";
                        var cellBorder = new Border
                        {
                            Background = Brushes.Transparent,
                            BorderBrush = border,
                            BorderThickness = new Thickness(0, 0, col < t.Headers.Length - 1 ? 1 : 0, r < t.Rows.Count - 1 ? 1 : 0),
                            Padding = new Thickness(10, 5, 10, 5),
                            MinWidth = 72
                        };
                        cellBorder.Child = CreateInlineTextBlock(val, Math.Max(11.5, fontSize - 0.5), ink, FontWeights.Normal);
                        Grid.SetRow(cellBorder, r + 1);
                        Grid.SetColumn(cellBorder, col);
                        grid.Children.Add(cellBorder);
                    }
                }

                var scroller = new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    Margin = new Thickness(0, 4, 0, 4),
                    Content = new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        BorderBrush = border,
                        BorderThickness = new Thickness(1),
                        Child = grid
                    }
                };
                return scroller;
            }
            case Block.Quote q:
            {
                var panel = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
                var bar = new Border
                {
                    Width = 3,
                    CornerRadius = new CornerRadius(1.5),
                    Background = accent,
                    Margin = new Thickness(0, 2, 8, 2)
                };
                DockPanel.SetDock(bar, Dock.Left);
                panel.Children.Add(bar);
                panel.Children.Add(CreateInlineTextBlock(q.Text, fontSize, muted, FontWeights.Normal));
                return panel;
            }
            case Block.Bullet b:
            {
                var panel = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
                var dot = new TextBlock
                {
                    Text = "•",
                    FontSize = fontSize,
                    FontWeight = FontWeights.Bold,
                    Foreground = muted,
                    Margin = new Thickness(0, 0, 7, 0)
                };
                DockPanel.SetDock(dot, Dock.Left);
                panel.Children.Add(dot);
                panel.Children.Add(CreateInlineTextBlock(b.Text, fontSize, ink, FontWeights.Normal));
                return panel;
            }
            case Block.Numbered n:
            {
                var panel = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
                var num = new TextBlock
                {
                    Text = n.Index + ".",
                    FontSize = fontSize,
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.SemiBold,
                    Foreground = muted,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                DockPanel.SetDock(num, Dock.Left);
                panel.Children.Add(num);
                panel.Children.Add(CreateInlineTextBlock(n.Text, fontSize, ink, FontWeights.Normal));
                return panel;
            }
            case Block.Divider:
                return new Rectangle
                {
                    Height = 1,
                    Fill = border,
                    Margin = new Thickness(0, 4, 0, 4)
                };
            case Block.Paragraph p:
            {
                var textBlock = CreateInlineTextBlock(p.Text, fontSize, ink, FontWeights.Normal);
                textBlock.Margin = new Thickness(0, 2, 0, 2);
                return textBlock;
            }
            default:
                return new TextBlock();
        }
    }

    private static TextBlock CreateInlineTextBlock(string source, double fontSize, Brush foreground, FontWeight defaultWeight)
    {
        var tb = new TextBlock
        {
            TextWrapping = TextWrapping.Wrap,
            FontSize = fontSize,
            LineHeight = fontSize * 1.48,
            Foreground = foreground,
            FontWeight = defaultWeight
        };
        var normalized = Regex.Replace(source ?? "", @"\[([^\]]+)\]\(([^)]+)\)", "$1");
        var lines = normalized.Split('\n');
        for (var lineIdx = 0; lineIdx < lines.Length; lineIdx++)
        {
            if (lineIdx > 0) tb.Inlines.Add(new LineBreak());
            foreach (var token in Regex.Split(lines[lineIdx], @"(\*\*[^*]+\*\*|~~[^~]+~~|`[^`]+`|\*[^*\n]+\*)"))
            {
                if (string.IsNullOrEmpty(token)) continue;
                if (token.Length >= 4 && token.StartsWith("**", StringComparison.Ordinal) && token.EndsWith("**", StringComparison.Ordinal))
                {
                    tb.Inlines.Add(new Run(token[2..^2]) { FontWeight = FontWeights.Bold });
                }
                else if (token.Length >= 4 && token.StartsWith("~~", StringComparison.Ordinal) && token.EndsWith("~~", StringComparison.Ordinal))
                {
                    tb.Inlines.Add(new Run(token[2..^2]) { TextDecorations = TextDecorations.Strikethrough });
                }
                else if (token.Length >= 2 && token.StartsWith('`') && token.EndsWith('`'))
                {
                    tb.Inlines.Add(new Run(token[1..^1]) { FontFamily = new FontFamily("Consolas") });
                }
                else if (token.Length >= 3 && token.StartsWith('*') && token.EndsWith('*'))
                {
                    tb.Inlines.Add(new Run(token[1..^1]) { FontStyle = FontStyles.Italic });
                }
                else
                {
                    tb.Inlines.Add(new Run(token));
                }
            }
        }
        return tb;
    }

    private static List<Block> Parse(string markdown)
    {
        var lines = markdown.Replace("\r\n", "\n").Replace("\r", "\n").Split('\n');
        var result = new List<Block>();
        var paragraph = new List<string>();

        void FlushParagraph()
        {
            if (paragraph.Count == 0) return;
            result.Add(new Block.Paragraph(string.Join("\n", paragraph)));
            paragraph.Clear();
        }

        var i = 0;
        while (i < lines.Length)
        {
            var raw = lines[i];
            var trimmed = raw.Trim();
            if (trimmed.Length == 0)
            {
                FlushParagraph();
                i++;
                continue;
            }

            if (trimmed.StartsWith("```", StringComparison.Ordinal))
            {
                FlushParagraph();
                var lang = trimmed[3..].Trim();
                var code = new List<string>();
                i++;
                while (i < lines.Length)
                {
                    if (lines[i].Trim().StartsWith("```", StringComparison.Ordinal))
                    {
                        i++;
                        break;
                    }
                    code.Add(lines[i]);
                    i++;
                }
                result.Add(new Block.Code(lang, string.Join("\n", code)));
                continue;
            }

            if (i + 1 < lines.Length && trimmed.Contains('|') && IsTableDivider(lines[i + 1]))
            {
                FlushParagraph();
                var headers = SplitTableRow(trimmed);
                i += 2;
                var rows = new List<string[]>();
                while (i < lines.Length)
                {
                    var rowTrim = lines[i].Trim();
                    if (rowTrim.Length == 0 || !rowTrim.Contains('|') || rowTrim.StartsWith("```", StringComparison.Ordinal))
                        break;
                    var cells = SplitTableRow(rowTrim);
                    if (cells.Length != headers.Length && headers.Length > 0)
                    {
                        var normalized = new string[headers.Length];
                        for (var c = 0; c < headers.Length; c++)
                            normalized[c] = c < cells.Length ? cells[c] : "";
                        cells = normalized;
                    }
                    rows.Add(cells);
                    i++;
                }
                result.Add(new Block.Table(headers, rows));
                continue;
            }

            if (trimmed is "---" or "***" or "___")
            {
                FlushParagraph();
                result.Add(new Block.Divider());
                i++;
                continue;
            }

            var heading = Regex.Match(trimmed, @"^(#{1,4})\s+(.+)$");
            if (heading.Success)
            {
                FlushParagraph();
                result.Add(new Block.Heading(heading.Groups[1].Value.Length, heading.Groups[2].Value.Trim()));
                i++;
                continue;
            }

            if (trimmed.StartsWith("> ", StringComparison.Ordinal) || trimmed == ">")
            {
                FlushParagraph();
                var quotes = new List<string>();
                while (i < lines.Length)
                {
                    var qt = lines[i].Trim();
                    if (qt.StartsWith("> ", StringComparison.Ordinal))
                    {
                        quotes.Add(qt[2..]);
                        i++;
                    }
                    else if (qt == ">")
                    {
                        i++;
                    }
                    else break;
                }
                result.Add(new Block.Quote(string.Join("\n", quotes)));
                continue;
            }

            if (trimmed.StartsWith("- ", StringComparison.Ordinal) || trimmed.StartsWith("* ", StringComparison.Ordinal))
            {
                FlushParagraph();
                result.Add(new Block.Bullet(trimmed[2..].Trim()));
                i++;
                continue;
            }

            var numbered = Regex.Match(trimmed, @"^(\d{1,3})\.\s+(.+)$");
            if (numbered.Success)
            {
                FlushParagraph();
                result.Add(new Block.Numbered(numbered.Groups[1].Value, numbered.Groups[2].Value.Trim()));
                i++;
                continue;
            }

            paragraph.Add(trimmed);
            i++;
        }

        FlushParagraph();
        return result;
    }

    private static bool IsTableDivider(string line)
    {
        var trimmed = line.Trim();
        if (!trimmed.Contains('|') || !trimmed.Contains('-')) return false;
        foreach (var ch in trimmed)
        {
            if (ch is not ('|' or '-' or ':' or ' ' or '\t')) return false;
        }
        var cells = SplitTableRow(trimmed);
        return cells.Length > 0 && cells.All(cell =>
        {
            var core = cell.Trim(':', ' ');
            return core.Length >= 2 && core.All(ch => ch == '-');
        });
    }

    private static string[] SplitTableRow(string line)
    {
        var s = line.Trim();
        if (s.StartsWith('|')) s = s[1..];
        if (s.EndsWith('|')) s = s[..^1];
        return s.Split('|').Select(c => c.Trim()).ToArray();
    }
}
