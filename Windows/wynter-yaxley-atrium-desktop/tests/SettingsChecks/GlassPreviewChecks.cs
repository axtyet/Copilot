namespace Atrium.Settings;

// Supply a non-uniform image to the actual preview renderer without using the Windows photo decoder.
internal sealed class Photo(byte red)
{
    public static Photo Default { get; } = new(255);

    public void Paint(byte[] pixels, int w, int h, float artW, float artH, float x0, float y0, float ppd)
    {
        for (int y = 0; y < h; ++y)
        {
            float v = (y0 + (y + 0.5f) / ppd) / artH;
            for (int x = 0; x < w; ++x)
            {
                float u = (x0 + (x + 0.5f) / ppd) / artW;
                int offset = (y * w + x) * 4;
                pixels[offset] = (byte)(u * 255);
                pixels[offset + 1] = (byte)(v * 255);
                pixels[offset + 2] = (byte)((1 - u) * red);
                pixels[offset + 3] = 255;
            }
        }
    }
}

internal static class GlassPreviewChecks
{
    public static void Run()
    {
        // The magnifier crops the glass on the left and top. Its unblurred centre must
        // sample the original photo texel, independent of the cropped bitmap's stride.
        var bg = Backdrop.Create(71, 57, 71, 57, 0, 0, 1);
        const int X = -9, Y = -4, Width = 83, Height = 60;
        byte[] overlay = new byte[Width * Height * 4];
        var material = new BarSettings { Blur = 0, Dispersion = 0, Highlight = 0, Transparency = 1, Refraction = 6, Edge = 5 };
        var spec = GlassSpec.For(material, 1) with { Inset = 8, Radius = 11 };
        GlassRenderer.DrawOverlay(bg, overlay, X, Y, Width, Height, spec);
        int sample = (Height / 2 * Width + Width / 2) * 4;
        int original = ((Y + Height / 2) * bg.Width + X + Width / 2) * 4;
        if (!overlay.AsSpan(sample, 4).SequenceEqual(bg.Base.AsSpan(original, 4)) || overlay[3] != 0)
            throw new InvalidOperationException("The clipped sharp preview must preserve texel centres and transparent margins.");

        // The specimen and magnifier must agree even where the wave and shadow are partially covered.
        spec = spec with { WaveHeight = 7, WaveWidth = 19, Shadow = 0.55f };
        Array.Clear(overlay);
        GlassRenderer.DrawOverlay(bg, overlay, X, Y, Width, Height, spec);
        byte[] photo = [.. bg.Base];
        GlassRenderer.Draw(bg, photo, X, Y, Width, Height, spec);
        for (int y = 0; y < Y + Height; ++y)
        {
            for (int x = 0; x < bg.Width; ++x)
            {
                int src = ((y - Y) * Width + x - X) * 4, dst = (y * bg.Width + x) * 4;
                for (int c = 0; c < 3; ++c)
                {
                    int composed = overlay[src + c] + (bg.Base[dst + c] * (255 - overlay[src + 3]) + 127) / 255;
                    if (Math.Abs(composed - photo[dst + c]) > 1)
                        throw new InvalidOperationException("Compositing the preview must match drawing directly over the photo.");
                }
            }
        }
    }
}
