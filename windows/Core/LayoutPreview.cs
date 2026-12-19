namespace CrossDevice;

// Geometry in canvas DIPs. Monitor dimensions are already in display orientation.
public sealed class LayoutPreview
{
    public readonly record struct Tile(double X, double Y, double Width, double Height);
    public Tile Local { get; }
    public Tile Other { get; }
    private readonly double gapX, gapY;
    private readonly int side;
    private readonly double dx, dy;

    public LayoutPreview(MonitorSample? source, MonitorSample? target,
        double width, double height, int side, double offset)
    {
        static (double, double) Size(MonitorSample? s) => s switch
        {
            null => (160, 100),
            { mm_w: > 0, mm_h: > 0 } => (s.mm_w.Value, s.mm_h.Value),
            _ => (Math.Max(1, s.width) * 25.4 / 96, Math.Max(1, s.height) * 25.4 / 96)
        };
        static double Bound(double a, double b) => Math.Max(a + b, 1.5 * a + .5 * b);
        static double Origin(double size, double a, double b, double delta) =>
            (size - Math.Min(-a / 2, delta - b / 2) - Math.Max(a / 2, delta + b / 2)) / 2;

        var (w, h) = Size(source);
        var (u, v) = Size(target ?? source);
        var scale = Math.Min(Math.Max(1, width - 32) / Bound(w, u), Math.Max(1, height - 32) / Bound(h, v));
        w *= scale;
        h *= scale;
        u *= scale;
        v *= scale;
        gapX = (w + u) / 2 + 8;
        gapY = (h + v) / 2 + 8;
        this.side = side;
        (dx, dy) = Delta(side, offset, w, h);
        var x = Origin(width, w, u, dx);
        var y = Origin(height, h, v, dy);
        Local = new(x - w / 2, y - h / 2, w, h);
        Other = new(x + dx - u / 2, y + dy - v / 2, u, v);
    }

    private (double, double) Delta(int edge, double offset, double w, double h) =>
        edge % 2 == 0 ? (edge == 0 ? -gapX : gapX, h * offset / 100)
                      : (w * offset / 100, edge == 1 ? -gapY : gapY);

    public readonly record struct Span(double Lo, double Hi, double UsableLo, double UsableHi,
        bool Valid, double Point, bool Lands)
    {
        public string Hint => !Valid ? I18n.T("ui.overlap_below_of_shorter_edge_reduce_2")
            : I18n.T("ui.preview_2", $"{UsableLo:P1}", $"{UsableHi:P1}") + (Lands ? "" : I18n.T("ui.point_outside_range"));
    }

    public Span Edge(double dead, double position)
    {
        var vertical = side % 2 == 0;
        var length = vertical ? Local.Height : Local.Width;
        var ratio = (vertical ? Other.Height : Other.Width) / length;
        var start = (1 - ratio) / 2 + (vertical ? dy : dx) / length;
        var lo = Math.Max(0, start);
        var hi = Math.Min(1, start + ratio);
        var valid = hi - lo + 1e-12 >= .25 * Math.Min(1, ratio);
        var margin = (hi - lo) * dead / 100;
        var t = position / 100;
        return new(lo, hi, lo + margin, hi - margin, valid, t,
            valid && t >= lo + margin - 1e-12 && t <= hi - margin + 1e-12);
    }

    public (int Side, int Offset) Snap(double dragX, double dragY, int? current = null)
    {
        var x = dx + dragX;
        var y = dy + dragY;
        var distance = double.PositiveInfinity;
        var best = (side, 0);
        for (int edge = 0; edge < 4; edge++)
        {
            var shift = Math.Clamp(100 * (edge % 2 == 0 ? y / Local.Height : x / Local.Width), -100, 100);
            var (a, b) = Delta(edge, shift, Local.Width, Local.Height);
            // Retain the current edge when two segments meet within four DIPs.
            var d = double.Hypot(x - a, y - b) - (edge == (current ?? side) ? 4 : 0);
            if (d > distance || (d == distance && edge != (current ?? side))) continue;
            distance = d;
            best = (edge, (int)Math.Round(shift, MidpointRounding.AwayFromZero));
        }
        return Math.Abs(best.Item2) <= 3 ? (best.Item1, 0) : best;
    }
}
