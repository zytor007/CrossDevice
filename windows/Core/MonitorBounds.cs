namespace CrossDevice;

// PerMonitorV2 supplies bounds in a shared physical pixel coordinate space.
public sealed record MonitorBounds(int Left, int Top, int Width, int Height,
    double Scale, double? WidthMm = null, double? HeightMm = null, int? Angle = null)
{
    private int Right => Left + Width;
    private int Bottom => Top + Height;
    private static int Dip(int pixels, double scale) => (int)Math.Round(pixels / scale);

    public static MonitorSample[] Logical(IReadOnlyList<MonitorBounds> bounds)
    {
        // A global pixel origin cannot be divided by each output's own DPI.
        // Start at the primary and extend across the longest shared seam.
        // A loop with different scales may not preserve every adjacency.
        var result = bounds.Select(b => new MonitorSample(Dip(b.Left, b.Scale), Dip(b.Top, b.Scale),
            Dip(b.Width, b.Scale), Dip(b.Height, b.Scale), b.Width, b.Height,
            b.Scale, b.WidthMm, b.HeightMm, b.Angle)).ToArray();
        var placed = bounds.Select(b => b.Left == 0 && b.Top == 0).ToArray();
        // Equal seams are common in grids. Break ties by desktop position
        // instead of enumeration order, without changing display indices.
        var order = Enumerable.Range(0, bounds.Count)
            .OrderBy(i => bounds[i].Top).ThenBy(i => bounds[i].Left)
            .ThenBy(i => bounds[i].Height).ThenBy(i => bounds[i].Width)
            .ThenBy(i => bounds[i].Scale).ToArray();
        while (order.FirstOrDefault(i => !placed[i], -1) is >= 0 and var next)
        {
            int longest = 0;
            MonitorSample sample = result[next]; // Also handles disconnected snapshots.
            foreach (int i in order)
            {
                if (!placed[i]) continue;
                var a = bounds[i];
                var origin = result[i];
                foreach (int j in order)
                {
                    if (placed[j]) continue;
                    var b = bounds[j];
                    bool horizontal = a.Right == b.Left || b.Right == a.Left;
                    if (!horizontal && a.Bottom != b.Top && b.Bottom != a.Top) continue;
                    int shared = horizontal
                        ? Math.Min(a.Bottom, b.Bottom) - Math.Max(a.Top, b.Top)
                        : Math.Min(a.Right, b.Right) - Math.Max(a.Left, b.Left);
                    if (shared <= longest) continue;
                    longest = shared;
                    next = j;
                    // Measure the offset on the display containing the start
                    // of the shared edge. Preserve exactly aligned far edges.
                    int Offset(int delta) => Dip(delta, delta < 0 ? b.Scale : a.Scale);
                    int x = horizontal ? (a.Right == b.Left ? origin.width : -result[j].width)
                        : a.Right == b.Right && a.Left != b.Left ? origin.width - result[j].width : Offset(b.Left - a.Left);
                    int y = !horizontal ? (a.Bottom == b.Top ? origin.height : -result[j].height)
                        : a.Bottom == b.Bottom && a.Top != b.Top ? origin.height - result[j].height : Offset(b.Top - a.Top);
                    sample = result[j] with { x = origin.x + x, y = origin.y + y };
                }
            }
            result[next] = sample;
            placed[next] = true;
        }
        return result;
    }
}
