using System;
using System.Collections.Generic;

namespace DingPin.Windows.Services;

public enum CapsuleWormTrackMode
{
    ThreeEdgeArch = 0,
    FourEdgeLoop = 1
}

public enum CapsulePerimeterEdge
{
    Left,
    Top,
    Right,
    Bottom
}

public readonly record struct WormPoint(double X, double Y);

public readonly record struct WormVector(double Dx, double Dy);

public readonly record struct WormSize(double Width, double Height);

public readonly record struct WormRect(double X, double Y, double Width, double Height)
{
    public double Left => X;
    public double Top => Y;
    public double Right => X + Width;
    public double Bottom => Y + Height;
    public double MidX => X + Width * 0.5;
    public double MidY => Y + Height * 0.5;
    public bool IsEmpty => Width <= 0 || Height <= 0;

    public bool Contains(WormPoint pt) =>
        !IsEmpty && pt.X >= Left && pt.X <= Right && pt.Y >= Top && pt.Y <= Bottom;

    public WormRect Inflate(double dx, double dy) =>
        new(X - dx, Y - dy, Math.Max(0, Width + dx * 2), Math.Max(0, Height + dy * 2));

    public WormRect Union(WormRect other)
    {
        if (IsEmpty) return other;
        if (other.IsEmpty) return this;
        var minX = Math.Min(Left, other.Left);
        var minY = Math.Min(Top, other.Top);
        var maxX = Math.Max(Right, other.Right);
        var maxY = Math.Max(Bottom, other.Bottom);
        return new WormRect(minX, minY, maxX - minX, maxY - minY);
    }

    public WormRect Intersect(WormRect other)
    {
        if (IsEmpty || other.IsEmpty) return new WormRect(0, 0, 0, 0);
        var minX = Math.Max(Left, other.Left);
        var minY = Math.Max(Top, other.Top);
        var maxX = Math.Min(Right, other.Right);
        var maxY = Math.Min(Bottom, other.Bottom);
        if (maxX <= minX || maxY <= minY) return new WormRect(0, 0, 0, 0);
        return new WormRect(minX, minY, maxX - minX, maxY - minY);
    }
}

public readonly record struct PerimeterSample(
    double Distance,
    WormPoint Point,
    WormVector Tangent,
    WormVector InwardNormal,
    CapsulePerimeterEdge Edge,
    bool IsCorner
);

/// <summary>
/// Smooth rounded-corner 1D arc-length track along the Windows screen work area (+X right, +Y down).
/// </summary>
public sealed class CapsulePerimeterTrack
{
    private abstract record Segment(double StartS, double Length)
    {
        public double EndS => StartS + Length;
    }

    private sealed record LineSegment(
        double StartS,
        double Length,
        WormPoint Start,
        WormPoint End,
        WormVector Tangent,
        WormVector InwardNormal,
        CapsulePerimeterEdge Edge
    ) : Segment(StartS, Length);

    private sealed record ArcSegment(
        double StartS,
        double Length,
        WormPoint Center,
        double Radius,
        double StartAngle,
        double EndAngle,
        CapsulePerimeterEdge FirstEdge,
        CapsulePerimeterEdge SecondEdge
    ) : Segment(StartS, Length);

    private readonly List<Segment> _segments = new();
    private readonly double _minX;
    private readonly double _maxX;
    private readonly double _minY;
    private readonly double _maxY;

    public WormRect WorkArea { get; }
    public CapsuleWormTrackMode Mode { get; }
    public double EdgeInset { get; }
    public double CornerRadius { get; }
    public double TotalLength { get; }
    public bool IsClosedLoop => Mode == CapsuleWormTrackMode.FourEdgeLoop;

    public CapsulePerimeterTrack(
        WormRect workArea,
        CapsuleWormTrackMode mode = CapsuleWormTrackMode.ThreeEdgeArch,
        double edgeInset = 14,
        double cornerRadius = 14,
        double verticalEndMargin = 24)
    {
        var safeW = Math.Max(120, workArea.Width);
        var safeH = Math.Max(120, workArea.Height);
        WorkArea = new WormRect(workArea.X, workArea.Y, safeW, safeH);
        Mode = mode;

        var inset = Math.Clamp(edgeInset, 6, Math.Min(safeW, safeH) * 0.2);
        EdgeInset = inset;
        var endMargin = mode == CapsuleWormTrackMode.FourEdgeLoop
            ? inset
            : Math.Clamp(verticalEndMargin, inset, safeH * 0.25);

        _minX = WorkArea.Left + inset;
        _maxX = WorkArea.Right - inset;
        _minY = WorkArea.Top + inset;
        _maxY = WorkArea.Bottom - endMargin;

        var cr = Math.Max(1, Math.Min(cornerRadius, Math.Min((_maxX - _minX) * 0.25, (_maxY - _minY) * 0.25)));
        CornerRadius = cr;

        double cursor = 0;

        void AddLine(WormPoint start, WormPoint end, WormVector tangent, WormVector inward, CapsulePerimeterEdge edge)
        {
            var dx = end.X - start.X;
            var dy = end.Y - start.Y;
            var len = Math.Sqrt(dx * dx + dy * dy);
            if (len <= 0.001) return;
            _segments.Add(new LineSegment(cursor, len, start, end, tangent, inward, edge));
            cursor += len;
        }

        void AddArc(WormPoint center, double startAngle, double endAngle, CapsulePerimeterEdge firstEdge, CapsulePerimeterEdge secondEdge)
        {
            var len = Math.Abs(endAngle - startAngle) * cr;
            if (len <= 0.001) return;
            _segments.Add(new ArcSegment(cursor, len, center, cr, startAngle, endAngle, firstEdge, secondEdge));
            cursor += len;
        }

        var leftStartY = mode == CapsuleWormTrackMode.FourEdgeLoop ? _maxY - cr : _maxY;
        var rightEndY = mode == CapsuleWormTrackMode.FourEdgeLoop ? _maxY - cr : _maxY;

        // 1. Left edge (bottom -> top, +Y down so tangent = (0, -1))
        AddLine(
            new WormPoint(_minX, leftStartY),
            new WormPoint(_minX, _minY + cr),
            new WormVector(0, -1),
            new WormVector(1, 0),
            CapsulePerimeterEdge.Left);

        // 2. Top-left 90 deg corner (PI -> 1.5*PI)
        AddArc(
            new WormPoint(_minX + cr, _minY + cr),
            Math.PI,
            Math.PI * 1.5,
            CapsulePerimeterEdge.Left,
            CapsulePerimeterEdge.Top);

        // 3. Top edge (left -> right)
        AddLine(
            new WormPoint(_minX + cr, _minY),
            new WormPoint(_maxX - cr, _minY),
            new WormVector(1, 0),
            new WormVector(0, 1),
            CapsulePerimeterEdge.Top);

        // 4. Top-right 90 deg corner (1.5*PI -> 2*PI)
        AddArc(
            new WormPoint(_maxX - cr, _minY + cr),
            Math.PI * 1.5,
            Math.PI * 2.0,
            CapsulePerimeterEdge.Top,
            CapsulePerimeterEdge.Right);

        // 5. Right edge (top -> bottom)
        AddLine(
            new WormPoint(_maxX, _minY + cr),
            new WormPoint(_maxX, rightEndY),
            new WormVector(0, 1),
            new WormVector(-1, 0),
            CapsulePerimeterEdge.Right);

        if (mode == CapsuleWormTrackMode.FourEdgeLoop)
        {
            // 6. Bottom-right 90 deg corner (0 -> 0.5*PI)
            AddArc(
                new WormPoint(_maxX - cr, _maxY - cr),
                0,
                Math.PI * 0.5,
                CapsulePerimeterEdge.Right,
                CapsulePerimeterEdge.Bottom);

            // 7. Bottom edge (right -> left)
            AddLine(
                new WormPoint(_maxX - cr, _maxY),
                new WormPoint(_minX + cr, _maxY),
                new WormVector(-1, 0),
                new WormVector(0, -1),
                CapsulePerimeterEdge.Bottom);

            // 8. Bottom-left 90 deg corner (0.5*PI -> PI)
            AddArc(
                new WormPoint(_minX + cr, _maxY - cr),
                Math.PI * 0.5,
                Math.PI,
                CapsulePerimeterEdge.Bottom,
                CapsulePerimeterEdge.Left);
        }

        TotalLength = Math.Max(1, cursor);
    }

    public double NormalizeDistance(double distance)
    {
        if (!double.IsFinite(distance)) return TotalLength * 0.5;
        if (IsClosedLoop)
        {
            var rem = distance % TotalLength;
            return rem >= 0 ? rem : rem + TotalLength;
        }
        return Math.Clamp(distance, 0, TotalLength);
    }

    public double ShortestSignedDelta(double from, double to)
    {
        var a = NormalizeDistance(from);
        var b = NormalizeDistance(to);
        var delta = b - a;
        if (IsClosedLoop)
        {
            if (delta > TotalLength * 0.5) delta -= TotalLength;
            if (delta < -TotalLength * 0.5) delta += TotalLength;
        }
        return delta;
    }

    public PerimeterSample Sample(double rawDistance)
    {
        var s = NormalizeDistance(rawDistance);
        Segment? found = null;
        foreach (var seg in _segments)
        {
            if (s <= seg.EndS)
            {
                found = seg;
                break;
            }
        }
        found ??= _segments.Count > 0 ? _segments[^1] : null;
        if (found == null)
        {
            return new PerimeterSample(s, new WormPoint(WorkArea.MidX, _minY), new WormVector(1, 0), new WormVector(0, 1), CapsulePerimeterEdge.Top, false);
        }

        var u = Math.Clamp((s - found.StartS) / Math.Max(0.0001, found.Length), 0, 1);
        switch (found)
        {
            case LineSegment line:
                return new PerimeterSample(
                    s,
                    new WormPoint(
                        line.Start.X + (line.End.X - line.Start.X) * u,
                        line.Start.Y + (line.End.Y - line.Start.Y) * u),
                    line.Tangent,
                    line.InwardNormal,
                    line.Edge,
                    false);

            case ArcSegment arc:
                var angle = arc.StartAngle + (arc.EndAngle - arc.StartAngle) * u;
                return new PerimeterSample(
                    s,
                    new WormPoint(
                        arc.Center.X + arc.Radius * Math.Cos(angle),
                        arc.Center.Y + arc.Radius * Math.Sin(angle)),
                    new WormVector(-Math.Sin(angle), Math.Cos(angle)),
                    new WormVector(-Math.Cos(angle), -Math.Sin(angle)),
                    u < 0.5 ? arc.FirstEdge : arc.SecondEdge,
                    true);

            default:
                return new PerimeterSample(s, new WormPoint(WorkArea.MidX, _minY), new WormVector(1, 0), new WormVector(0, 1), CapsulePerimeterEdge.Top, false);
        }
    }

    public (double Distance, double EdgeDistance) Project(WormPoint screenPoint)
    {
        double bestS = 0;
        var bestDistSq = double.MaxValue;

        foreach (var seg in _segments)
        {
            switch (seg)
            {
                case LineSegment line:
                    var vx = line.End.X - line.Start.X;
                    var vy = line.End.Y - line.Start.Y;
                    var lenSq = Math.Max(0.0001, vx * vx + vy * vy);
                    var t = Math.Clamp(((screenPoint.X - line.Start.X) * vx + (screenPoint.Y - line.Start.Y) * vy) / lenSq, 0, 1);
                    var px = line.Start.X + vx * t;
                    var py = line.Start.Y + vy * t;
                    var dSq = (screenPoint.X - px) * (screenPoint.X - px) + (screenPoint.Y - py) * (screenPoint.Y - py);
                    if (dSq < bestDistSq)
                    {
                        bestDistSq = dSq;
                        bestS = line.StartS + line.Length * t;
                    }
                    break;

                case ArcSegment arc:
                    for (var step = 0; step <= 4; step++)
                    {
                        var u = step / 4.0;
                        var angle = arc.StartAngle + (arc.EndAngle - arc.StartAngle) * u;
                        var ax = arc.Center.X + arc.Radius * Math.Cos(angle);
                        var ay = arc.Center.Y + arc.Radius * Math.Sin(angle);
                        var adSq = (screenPoint.X - ax) * (screenPoint.X - ax) + (screenPoint.Y - ay) * (screenPoint.Y - ay);
                        if (adSq < bestDistSq)
                        {
                            bestDistSq = adSq;
                            bestS = arc.StartS + arc.Length * u;
                        }
                    }
                    break;
            }
        }

        return (NormalizeDistance(bestS), Math.Sqrt(bestDistSq));
    }

    public double TopCenterDistance() => Project(new WormPoint(WorkArea.MidX, _minY)).Distance;
}
