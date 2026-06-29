param(
  [string]$ImagePath = (Join-Path $PSScriptRoot "F.jpg"),
  [string]$AudioPath = (Join-Path $PSScriptRoot "normal_video.mp4"),
  [string]$OutputPath = (Join-Path $PSScriptRoot "F_flower_vertical_mobile.mp4"),
  [int]$Width = 720,
  [int]$Height = 1280,
  [int]$Fps = 24,
  [double]$DurationSeconds = 12.0,
  [uint32]$VideoBitrate = 16000000,
  [switch]$NoAudio,
  [switch]$KeepFrames
)

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime

$null = [Windows.Media.Editing.MediaComposition, Windows.Media.Editing, ContentType = WindowsRuntime]
$null = [Windows.Media.Editing.MediaClip, Windows.Media.Editing, ContentType = WindowsRuntime]
$null = [Windows.Media.Editing.BackgroundAudioTrack, Windows.Media.Editing, ContentType = WindowsRuntime]
$null = [Windows.Media.Editing.MediaTrimmingPreference, Windows.Media.Editing, ContentType = WindowsRuntime]
$null = [Windows.Media.MediaProperties.MediaEncodingProfile, Windows.Media.MediaProperties, ContentType = WindowsRuntime]
$null = [Windows.Media.MediaProperties.VideoEncodingQuality, Windows.Media.MediaProperties, ContentType = WindowsRuntime]
$null = [Windows.Media.Transcoding.TranscodeFailureReason, Windows.Media.Transcoding, ContentType = WindowsRuntime]
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Storage.StorageFolder, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Storage.CreationCollisionOption, Windows.Storage, ContentType = WindowsRuntime]

$exportsDir = Split-Path $OutputPath
$imageStem = [System.IO.Path]::GetFileNameWithoutExtension($ImagePath)
$framesKey = "{0}_{1}x{2}_{3}fps_{4}ms" -f $imageStem, $Width, $Height, $Fps, [int][Math]::Round($DurationSeconds * 1000.0)
$safeFramesKey = [regex]::Replace($framesKey, '[^a-zA-Z0-9_-]', '_')
$framesDir = Join-Path $PSScriptRoot ("export_frames_tmp_" + $safeFramesKey)

if (-not (Test-Path $exportsDir)) {
  New-Item -ItemType Directory -Path $exportsDir -Force | Out-Null
}

if (-not (Test-Path $framesDir)) {
  New-Item -ItemType Directory -Path $framesDir -Force | Out-Null
}

Add-Type -Language CSharp -ReferencedAssemblies System.Drawing @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;

public enum FlowerRole
{
    Petal,
    Stem,
    Smoke,
    Ambient
}

public sealed class FlowerExportRenderer
{
    private const int BandCount = 4;

    private sealed class Particle
    {
        public float HomeX;
        public float HomeY;
        public float Energy;
        public float EdgeBias;
        public float Radial;
        public float Contour;
        public float SubjectWeight;
        public float Seed;
        public float Size;
        public float Depth;
        public int BandIndex;
        public bool Accent;
        public FlowerRole Role;
        public Color Color;
    }

    private sealed class ShapePoint
    {
        public float X;
        public float Y;
        public float Energy;
        public float Contour;
        public int BandIndex;
        public FlowerRole Role;
        public Color Color;
    }

    private sealed class ContourPoint
    {
        public float X;
        public float Y;
        public float Energy;
        public float Contour;
        public float TangentX;
        public float TangentY;
        public int BandIndex;
        public FlowerRole Role;
        public Color Color;
    }

    private sealed class HazeNode
    {
        public float Angle;
        public float Ring;
        public float Drift;
        public float Offset;
        public float Size;
        public float Alpha;
    }

    private readonly List<Particle> particles = new List<Particle>();
    private readonly List<ShapePoint> shapePoints = new List<ShapePoint>();
    private readonly List<ContourPoint> contourPoints = new List<ContourPoint>();
    private readonly List<HazeNode> hazeNodes = new List<HazeNode>();
    private readonly Random random = new Random(11);

    private readonly int width;
    private readonly int height;
    private readonly int fps;
    private readonly int totalFrames;
    private readonly RectangleF drawRect;
    private readonly Bitmap sourceLayer;
    private readonly PointF[] bandCenters = new PointF[BandCount];
    private readonly float centerX;
    private readonly float centerY;
    private readonly float radius;

    public FlowerExportRenderer(string imagePath, int width, int height, int fps, double durationSeconds)
    {
        this.width = width;
        this.height = height;
        this.fps = fps;
        this.totalFrames = (int)Math.Round(durationSeconds * fps);

        using (var source = new Bitmap(imagePath))
        {
            float scale = Math.Min(width * 0.88f / source.Width, height * 0.86f / source.Height);
            float drawW = source.Width * scale;
            float drawH = source.Height * scale;
            float offsetX = (width - drawW) * 0.5f;
            float offsetY = (height - drawH) * 0.47f;
            drawRect = new RectangleF(offsetX, offsetY, drawW, drawH);
            centerX = offsetX + drawW * 0.5f;
            centerY = offsetY + drawH * 0.5f;
            radius = Math.Max(drawW, drawH) * 0.58f;
            sourceLayer = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            using (Graphics sg = Graphics.FromImage(sourceLayer))
            {
                sg.SmoothingMode = SmoothingMode.AntiAlias;
                sg.InterpolationMode = InterpolationMode.HighQualityBicubic;
                sg.PixelOffsetMode = PixelOffsetMode.HighQuality;
                sg.CompositingQuality = CompositingQuality.HighQuality;
                sg.Clear(Color.Transparent);
                sg.DrawImage(source, drawRect);
            }
            BuildSamples(source);
        }

        BuildHaze();
    }

    public int TotalFrames
    {
        get { return totalFrames; }
    }

    private void BuildSamples(Bitmap source)
    {
        int step = 5;
        int maxShapePoints = 7200;
        int maxContourPoints = 3200;
        int maxParticles = 12800;
        int maxShapePerBand = maxShapePoints / BandCount + 320;
        int maxContourPerBand = maxContourPoints / BandCount + 180;
        int maxParticlesPerBand = maxParticles / BandCount + 420;
        int[] shapeBandCounts = new int[BandCount];
        int[] contourBandCounts = new int[BandCount];
        int[] particleBandCounts = new int[BandCount];
        float[] bandSumX = new float[BandCount];
        float[] bandSumY = new float[BandCount];
        float[] bandWeight = new float[BandCount];
        float scaleX = drawRect.Width / source.Width;
        float scaleY = drawRect.Height / source.Height;

        for (int y = 0; y < source.Height; y += step)
        {
            for (int x = 0; x < source.Width; x += step)
            {
                Color c = source.GetPixel(x, y);
                float r = c.R;
                float g = c.G;
                float b = c.B;
                float brightness = r * 0.2126f + g * 0.7152f + b * 0.0722f;
                float maxChannel = Math.Max(r, Math.Max(g, b));
                float minChannel = Math.Min(r, Math.Min(g, b));
                float saturation = maxChannel - minChannel;

                int nextX = Math.Min(x + step, source.Width - 1);
                int nextY = Math.Min(y + step, source.Height - 1);
                Color right = source.GetPixel(nextX, y);
                Color down = source.GetPixel(x, nextY);
                float rightBrightness = right.R * 0.2126f + right.G * 0.7152f + right.B * 0.0722f;
                float downBrightness = down.R * 0.2126f + down.G * 0.7152f + down.B * 0.0722f;
                float rightSat = Math.Max(right.R, Math.Max(right.G, right.B)) - Math.Min(right.R, Math.Min(right.G, right.B));
                float downSat = Math.Max(down.R, Math.Max(down.G, down.B)) - Math.Min(down.R, Math.Min(down.G, down.B));

                float edgeContrast = (
                    Math.Abs(brightness - rightBrightness) +
                    Math.Abs(brightness - downBrightness) +
                    Math.Abs(saturation - rightSat) * 0.42f +
                    Math.Abs(saturation - downSat) * 0.42f
                ) / 255f;
                float contour = Clamp(Map(edgeContrast, 0.08f, 0.62f, 0f, 1f), 0f, 1f);

                float gradX = rightBrightness - brightness;
                float gradY = downBrightness - brightness;
                float gradMag = Math.Max(0.0001f, (float)Math.Sqrt(gradX * gradX + gradY * gradY));
                float tangentX = -gradY / gradMag;
                float tangentY = gradX / gradMag;

                bool isStem = g > r * 0.9f && g > b * 0.84f && brightness > 22f && saturation > 11f;
                bool isPetal = !isStem && brightness > 48f && (
                    saturation < 112f ||
                    (r > 106f && g > 98f && b > 118f) ||
                    (brightness > 78f && maxChannel > 118f)
                );
                bool isSmoke = !isStem && !isPetal && (b - Math.Max(r, g)) > -8f && brightness < 152f && saturation > 8f;
                FlowerRole role = isPetal ? FlowerRole.Petal : isStem ? FlowerRole.Stem : isSmoke ? FlowerRole.Smoke : FlowerRole.Ambient;
                float subjectWeight = isPetal ? 1f : isStem ? 0.8f : isSmoke ? 0.18f : 0.34f;

                if (brightness < 18f && saturation < 12f)
                {
                    continue;
                }

                float emphasis = Clamp(
                    Map(brightness, 18f, 220f, 0f, 0.88f) +
                    Map(saturation, 0f, 115f, 0f, 0.42f),
                    0f,
                    1f
                );

                if (emphasis < 0.1f)
                {
                    continue;
                }

                if (role == FlowerRole.Smoke && emphasis < 0.42f && contour < 0.24f)
                {
                    continue;
                }

                float px = drawRect.Left + x * scaleX;
                float py = drawRect.Top + y * scaleY;
                int bandIndex = Math.Min(BandCount - 1, (int)((float)y / Math.Max(1, source.Height - 1) * BandCount));
                float dx = px - centerX;
                float dy = py - centerY;
                float radial = (float)Math.Sqrt(dx * dx + dy * dy) / radius;
                float edgeBias = Clamp(1.22f - radial, 0f, 1f);
                float energy = Clamp(
                    Map(brightness, 18f, 255f, 0.08f, 1f) * 0.76f +
                    Map(saturation, 0f, 110f, 0f, 0.3f) +
                    edgeBias * 0.08f +
                    contour * 0.12f +
                    subjectWeight * 0.18f,
                    0f,
                    1f
                );

                int sampleKey = (x / step) + (y / step);
                bool subjectish = subjectWeight >= 0.56f || contour > 0.18f || energy > 0.64f;

                if (subjectWeight >= 0.56f)
                {
                    float centerWeight = 0.32f + energy * 0.72f + contour * 0.64f + (role == FlowerRole.Petal ? 0.42f : 0.18f);
                    bandWeight[bandIndex] += centerWeight;
                    bandSumX[bandIndex] += px * centerWeight;
                    bandSumY[bandIndex] += py * centerWeight;
                }

                if (subjectWeight >= 0.56f && emphasis > 0.15f && (sampleKey % 2 == 0 || energy > 0.54f || contour > 0.22f))
                {
                    if (shapePoints.Count < maxShapePoints && shapeBandCounts[bandIndex] < maxShapePerBand)
                    {
                        shapePoints.Add(new ShapePoint
                        {
                            X = px,
                            Y = py,
                            Energy = energy,
                            Contour = contour,
                            BandIndex = bandIndex,
                            Role = role,
                            Color = c
                        });
                        shapeBandCounts[bandIndex]++;
                    }
                }

                if (subjectWeight >= 0.56f && contour > 0.15f && (sampleKey % 3 != 1 || contour > 0.38f))
                {
                    if (contourPoints.Count < maxContourPoints && contourBandCounts[bandIndex] < maxContourPerBand)
                    {
                        contourPoints.Add(new ContourPoint
                        {
                            X = px,
                            Y = py,
                            Energy = energy,
                            Contour = contour,
                            TangentX = tangentX,
                            TangentY = tangentY,
                            BandIndex = bandIndex,
                            Role = role,
                            Color = c
                        });
                        contourBandCounts[bandIndex]++;
                    }
                }

                if (subjectish && particles.Count < maxParticles && particleBandCounts[bandIndex] < maxParticlesPerBand)
                {
                    particles.Add(new Particle
                    {
                        HomeX = px,
                        HomeY = py,
                        Energy = energy,
                        EdgeBias = edgeBias,
                        Radial = radial,
                        Contour = contour,
                        SubjectWeight = subjectWeight,
                        Seed = (float)random.NextDouble(),
                        Size = 0.55f + (float)random.NextDouble() * 0.62f + energy * 1.72f,
                        Depth = Clamp(0.34f + (1f - radial) * 0.38f + (float)random.NextDouble() * 0.34f + contour * 0.2f, 0.22f, 1.28f),
                        BandIndex = bandIndex,
                        Accent = brightness > 158f || contour > 0.2f || (saturation > 34f && energy > 0.5f),
                        Role = role,
                        Color = c
                    });
                    particleBandCounts[bandIndex]++;
                }
            }
        }

        for (int i = 0; i < BandCount; i++)
        {
            if (bandWeight[i] > 0.001f)
            {
                bandCenters[i] = new PointF(bandSumX[i] / bandWeight[i], bandSumY[i] / bandWeight[i]);
            }
            else
            {
                float yBlend = (i + 0.5f) / BandCount;
                bandCenters[i] = new PointF(centerX, Lerp(drawRect.Top, drawRect.Bottom, yBlend));
            }
        }
    }

    private void BuildHaze()
    {
        for (int i = 0; i < 96; i++)
        {
            hazeNodes.Add(new HazeNode
            {
                Angle = (float)(random.NextDouble() * Math.PI * 2),
                Ring = 0.14f + (float)random.NextDouble() * 0.84f,
                Drift = 0.28f + (float)random.NextDouble() * 1.1f,
                Offset = (float)random.NextDouble() * 1000f,
                Size = 16f + (float)random.NextDouble() * 36f,
                Alpha = 8f + (float)random.NextDouble() * 18f
            });
        }
    }

    public void RenderFrame(int frameIndex, string outputPath)
    {
        float t = frameIndex / (float)fps;
        float bass = 0.5f + 0.5f * (float)Math.Sin(t * 1.1f);
        float mid = 0.5f + 0.5f * (float)Math.Sin(t * 1.7f + 1.1f);
        float treble = 0.5f + 0.5f * (float)Math.Sin(t * 2.3f + 2.0f);
        float pulse = 0.5f + 0.5f * (float)Math.Sin(t * 0.92f);

        using (Bitmap bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.CompositingQuality = CompositingQuality.HighQuality;
            g.Clear(Color.FromArgb(4, 8, 18));

            DrawBackground(g, bass, treble);
            DrawSourceGhost(g, t, bass, pulse);
            DrawFoundation(g, t, bass, mid, treble);
            DrawVeils(g, t, mid, treble);
            DrawHaze(g, t, bass, mid, treble, pulse);
            DrawParticles(g, t, bass, mid, treble);

            bmp.Save(outputPath, ImageFormat.Png);
        }
    }

    private void DrawBackground(Graphics g, float bass, float treble)
    {
        using (LinearGradientBrush bg = new LinearGradientBrush(
            new PointF(0, 0),
            new PointF(0, height),
            Color.FromArgb(7, 17, 31),
            Color.FromArgb(3, 7, 13)))
        {
            g.FillRectangle(bg, 0, 0, width, height);
        }

        using (SolidBrush b1 = new SolidBrush(Color.FromArgb((int)(14 + bass * 10), 34, 74, 128)))
        using (SolidBrush b2 = new SolidBrush(Color.FromArgb((int)(8 + treble * 8), 54, 112, 172)))
        {
            g.FillEllipse(b1, centerX - drawRect.Width * 0.45f, centerY - drawRect.Height * 0.42f, drawRect.Width * 0.9f, drawRect.Height * 0.86f);
            g.FillEllipse(b2, centerX - drawRect.Width * 0.3f, centerY - drawRect.Height * 0.26f, drawRect.Width * 0.6f, drawRect.Width * 0.6f);
        }
    }

    private void DrawSourceGhost(Graphics g, float t, float bass, float pulse)
    {
        float reveal = SmoothStep(Clamp(Map(GetOverallBloom(t), 0.18f, 0.92f, 0f, 1f), 0f, 1f));
        float alpha = reveal * (0.18f + bass * 0.04f + pulse * 0.03f);
        ColorMatrix matrix = new ColorMatrix(new float[][]
        {
            new float[] { 1.05f, 0f, 0f, 0f, 0f },
            new float[] { 0f, 1.06f, 0f, 0f, 0f },
            new float[] { 0f, 0f, 1.1f, 0f, 0f },
            new float[] { 0f, 0f, 0f, alpha, 0f },
            new float[] { 0f, 0f, 0f, 0f, 1f }
        });

        using (ImageAttributes attrs = new ImageAttributes())
        {
            attrs.SetColorMatrix(matrix);
            g.DrawImage(
                sourceLayer,
                new Rectangle(0, 0, width, height),
                0,
                0,
                width,
                height,
                GraphicsUnit.Pixel,
                attrs
            );
        }
    }

    private void DrawFoundation(Graphics g, float t, float bass, float mid, float treble)
    {
        float driftX = (float)Math.Sin(mid * 3.14f) * 1.2f;
        float driftY = -bass * 3.0f;

        foreach (var point in shapePoints)
        {
            bool petal = point.Role == FlowerRole.Petal;
            float bloom = GetBandBloom(point.BandIndex, t);
            int alpha = (int)(((petal ? 22 : 14) + point.Energy * 34f + point.Contour * 30f) * (0.44f + bloom * 0.56f));
            alpha = Math.Min(alpha, 122);
            float size = petal
                ? 1.4f + point.Energy * 2.5f + point.Contour * 1.9f
                : 0.95f + point.Energy * 1.7f;
            size *= 0.58f + bloom * 0.42f;
            float pointSeed = PseudoNoise(point.X * 0.013f, point.Y * 0.013f, point.BandIndex * 0.17f);
            PointF blossomed = ComputeBloomMorphPoint(
                point.X + driftX,
                point.Y + driftY,
                point.BandIndex,
                pointSeed,
                0.55f,
                point.Contour,
                point.Role,
                t
            );
            PointF moved = ApplyBandSpin(blossomed.X, blossomed.Y, point.BandIndex, t, (petal ? 0.1f : 0.06f) + bloom * (petal ? 0.2f : 0.14f));

            Color c = petal
                ? Color.FromArgb(alpha, ClampByte(point.Color.R + 26), ClampByte(point.Color.G + 26), ClampByte(point.Color.B + 34))
                : Color.FromArgb((int)(alpha * 0.8f), ClampByte(point.Color.R + 10), ClampByte(point.Color.G + 14), ClampByte(point.Color.B + 10));

            using (SolidBrush brush = new SolidBrush(c))
            {
                g.FillEllipse(brush, moved.X - size * 0.5f, moved.Y - size * 0.5f, size, size);
            }
        }

        foreach (var point in contourPoints)
        {
            float bloom = GetBandBloom(point.BandIndex, t);
            float span = point.Role == FlowerRole.Petal ? 1.8f + point.Contour * 3.9f : 1.05f + point.Contour * 2.4f;
            PointF left = ComputeBloomMorphPoint(
                point.X - point.TangentX * span,
                point.Y - point.TangentY * span,
                point.BandIndex,
                PseudoNoise(point.X * 0.01f, point.Y * 0.01f, 0.14f),
                0.62f,
                point.Contour,
                point.Role,
                t
            );
            PointF right = ComputeBloomMorphPoint(
                point.X + point.TangentX * span,
                point.Y + point.TangentY * span,
                point.BandIndex,
                PseudoNoise(point.X * 0.01f, point.Y * 0.01f, 0.28f),
                0.62f,
                point.Contour,
                point.Role,
                t
            );
            PointF start = ApplyBandSpin(
                left.X,
                left.Y,
                point.BandIndex,
                t,
                (point.Role == FlowerRole.Petal ? 0.12f : 0.08f) + bloom * (point.Role == FlowerRole.Petal ? 0.3f : 0.16f)
            );
            PointF end = ApplyBandSpin(
                right.X,
                right.Y,
                point.BandIndex,
                t,
                (point.Role == FlowerRole.Petal ? 0.12f : 0.08f) + bloom * (point.Role == FlowerRole.Petal ? 0.3f : 0.16f)
            );
            using (Pen pen = new Pen(
                Color.FromArgb((int)((32 + point.Contour * 88f) * (0.35f + bloom * 0.65f)), ClampByte(point.Color.R + 40), ClampByte(point.Color.G + 40), ClampByte(point.Color.B + 56)),
                (point.Role == FlowerRole.Petal ? 1.1f + point.Contour * 1.55f : 0.65f + point.Contour * 0.92f) * (0.62f + bloom * 0.38f)))
            {
                g.DrawLine(pen, start, end);
            }
        }
    }

    private void DrawVeils(Graphics g, float t, float mid, float treble)
    {
        for (int i = 0; i < 5; i++)
        {
            bool blue = i % 2 == 0;
            Color c = blue
                ? Color.FromArgb((int)(10 + mid * 8), 112, 194, 255)
                : Color.FromArgb((int)(7 + treble * 7), 214, 206, 255);

            using (Pen pen = new Pen(c, 0.45f + i * 0.08f))
            {
                PointF[] pts = new PointF[42];
                for (int j = 0; j < pts.Length; j++)
                {
                    float p = j / 41f;
                    float vertical = drawRect.Top - 90f + p * (drawRect.Height + 180f);
                    float band = Lerp(-drawRect.Width * 0.32f, drawRect.Width * 0.28f, i / 4f);
                    float sway = (float)Math.Sin(t * 0.95f + p * 8.6f + i * 0.8f) * (10f + p * 34f);
                    float drift = (PseudoNoise(i * 0.22f, p * 1.18f, t * 0.48f) - 0.5f) * (34f + p * 72f);
                    pts[j] = new PointF(centerX + band + sway + drift, vertical);
                }
                g.DrawCurve(pen, pts);
            }
        }
    }

    private void DrawHaze(Graphics g, float t, float bass, float mid, float treble, float pulse)
    {
        foreach (var node in hazeNodes)
        {
            float ringX = (float)Math.Cos(node.Angle + t * node.Drift * 0.54f) * drawRect.Width * 0.22f * node.Ring;
            float ringY = (float)Math.Sin(node.Angle * 1.18f + t * node.Drift * 0.46f) * drawRect.Height * 0.34f * node.Ring;
            float musicSpread = 1f + bass * 0.35f;
            float mistX = centerX + ringX + (PseudoNoise(node.Offset, t * 0.7f, 0.1f) - 0.5f) * 150f * musicSpread;
            float mistY = centerY + ringY + (PseudoNoise(node.Offset + 300f, t * 0.66f, 0.2f) - 0.5f) * 190f * musicSpread;
            float bloom = 1f + pulse * 0.22f;
            float alpha = node.Alpha * (0.38f + PseudoNoise(node.Offset + 600f, t * 0.82f, 0.3f) * 0.42f + mid * 0.08f);

            using (SolidBrush b1 = new SolidBrush(Color.FromArgb((int)(alpha * 0.46f), 106, 176, 255)))
            using (SolidBrush b2 = new SolidBrush(Color.FromArgb((int)(alpha * 0.1f), 255, 210, 236)))
            {
                g.FillEllipse(b1, mistX - node.Size * 1.1f * bloom, mistY - node.Size * 0.7f * bloom, node.Size * 2.2f * bloom, node.Size * 1.35f * bloom);
                g.FillEllipse(b2, mistX + 8f - node.Size * 0.8f, mistY - 6f - node.Size * 0.48f, node.Size * 1.6f * bloom, node.Size * 0.96f * bloom);
            }
        }
    }

    private void DrawParticles(Graphics g, float t, float bass, float mid, float treble)
    {
        float dt = 1f / fps;
        foreach (var p in particles)
        {
            float bloom = GetBandBloom(p.BandIndex, t);
            PointF prev = ComputeParticlePoint(p, t - dt, bass, mid, treble);
            PointF curr = ComputeParticlePoint(p, t, bass, mid, treble);
            float depthPhase = ComputeDepthPhase(p, t);
            float trailAlphaBoost = 0.7f + depthPhase * 0.6f;
            float sizeBoost = (0.54f + bloom * 0.46f) * (0.8f + depthPhase * 0.46f);

            using (Pen trail = new Pen(
                Color.FromArgb((int)((6 + p.Energy * 20f) * trailAlphaBoost * (0.28f + bloom * 0.72f)), ClampByte(p.Color.R + 18), ClampByte(p.Color.G + 22), ClampByte(p.Color.B + 30)),
                Math.Max(0.34f, p.Size * (p.Role == FlowerRole.Smoke ? 0.46f : 0.42f))))
            {
                g.DrawLine(trail, prev, curr);
            }

            float coreSize = p.Size * (0.82f + 0.18f * treble) * sizeBoost;
            using (SolidBrush core = new SolidBrush(Color.FromArgb(
                (int)((20 + p.Energy * 126f) * (0.48f + bloom * 0.52f) * (0.72f + depthPhase * 0.42f)),
                ClampByte((int)(p.Color.R * 0.94f) + 10),
                ClampByte((int)(p.Color.G * 0.96f) + 12),
                ClampByte((int)(p.Color.B * 0.98f) + 20))))
            {
                g.FillEllipse(core, curr.X - coreSize * 0.5f, curr.Y - coreSize * 0.5f, coreSize, coreSize);
            }

            if (p.Contour > 0.22f && p.Role != FlowerRole.Smoke)
            {
                float accentSize = p.Size * (1.45f + p.Contour * 1.1f) * (0.88f + depthPhase * 0.3f);
                using (SolidBrush accent = new SolidBrush(Color.FromArgb(
                    (int)((14 + p.Contour * 40f + treble * 18f) * (0.36f + bloom * 0.64f) * (0.72f + depthPhase * 0.38f)),
                    ClampByte(p.Color.R + 42),
                    ClampByte(p.Color.G + 40),
                    ClampByte(p.Color.B + 52))))
                {
                    g.FillEllipse(accent, curr.X - accentSize * 0.5f, curr.Y - accentSize * 0.5f, accentSize, accentSize);
                }
            }

            if (p.Accent)
            {
                float glintOffset = 0.8f + (float)Math.Sin(t * 1.7f + p.Seed * Math.PI * 2f) * 0.8f;
                float glintSize = p.Size * 1.8f * (0.82f + depthPhase * 0.36f);
                using (SolidBrush accent = new SolidBrush(Color.FromArgb(
                    (int)((10 + p.Energy * 22f + treble * 26f) * (0.24f + bloom * 0.76f) * (0.8f + depthPhase * 0.34f)),
                    ClampByte(p.Color.R + 32),
                    ClampByte(p.Color.G + 34),
                    ClampByte(p.Color.B + 44))))
                {
                    g.FillEllipse(
                        accent,
                        curr.X + (float)Math.Cos(p.Seed * Math.PI * 2 + t * 0.8f) * glintOffset - glintSize * 0.5f,
                        curr.Y + (float)Math.Sin(p.Seed * Math.PI * 2 + t * 0.8f) * glintOffset - glintSize * 0.5f,
                        glintSize,
                        glintSize
                    );
                }
            }
        }
    }

    private void DrawBloomCore(Graphics g, float pulse, float bass, float treble)
    {
        float bloom = 1f + bass * 0.26f + pulse * 0.18f;
        using (SolidBrush b1 = new SolidBrush(Color.FromArgb((int)(18 + pulse * 20f), 255, 226, 206)))
        using (SolidBrush b2 = new SolidBrush(Color.FromArgb((int)(14 + treble * 18f), 255, 198, 230)))
        {
            g.FillEllipse(b1, centerX - drawRect.Width * 0.08f - drawRect.Width * 0.12f * bloom, centerY - drawRect.Height * 0.02f - drawRect.Width * 0.12f * bloom, drawRect.Width * 0.24f * bloom, drawRect.Width * 0.24f * bloom);
            g.FillEllipse(b2, centerX + drawRect.Width * 0.08f - drawRect.Width * 0.095f * bloom, centerY - drawRect.Height * 0.06f - drawRect.Width * 0.095f * bloom, drawRect.Width * 0.19f * bloom, drawRect.Width * 0.19f * bloom);
        }
    }

    private float GetBandBloom(int bandIndex, float t)
    {
        float total = totalFrames / (float)fps;
        float normalizedBand = BandCount <= 1 ? 0f : bandIndex / (float)(BandCount - 1);
        float start = total * (0.06f + normalizedBand * 0.06f);
        float end = total * (0.52f + normalizedBand * 0.1f);
        float progress = Clamp(Map(t, start, end, 0f, 1f), 0f, 1f);
        return SmoothStep(progress);
    }

    private float GetOverallBloom(float t)
    {
        float total = 0f;
        for (int i = 0; i < BandCount; i++)
        {
            total += GetBandBloom(i, t);
        }
        return total / BandCount;
    }

    private PointF ComputeBloomMorphPoint(float openX, float openY, int bandIndex, float seed, float depth, float contour, FlowerRole role, float t)
    {
        float bloom = GetBandBloom(bandIndex, t);
        float closed = 1f - bloom;
        PointF pivot = bandCenters[Math.Max(0, Math.Min(BandCount - 1, bandIndex))];
        float relX = openX - pivot.X;
        float relY = openY - pivot.Y;
        float signX = relX >= 0f ? 1f : -1f;
        float petalBias = role == FlowerRole.Petal ? 1f : role == FlowerRole.Stem ? 0.55f : role == FlowerRole.Smoke ? 0.8f : 0.66f;
        float widthTight = role == FlowerRole.Petal ? 0.03f : role == FlowerRole.Stem ? 0.11f : 0.16f;
        float heightTight = role == FlowerRole.Petal ? 0.1f : role == FlowerRole.Stem ? 0.2f : 0.18f;
        float budLift = closed * (18f + contour * 20f + Math.Abs(relX) * 0.024f + petalBias * 14f);
        float wrap = closed * (8f + contour * 18f + depth * 10f + Math.Abs(relX) * 0.03f);
        float phase = t * 1.9f + seed * (float)(Math.PI * 2) + bandIndex * 0.75f;
        float budX = pivot.X
            + relX * Lerp(widthTight, 1f, bloom)
            + signX * (float)Math.Sin(phase + relY * 0.008f) * wrap * (role == FlowerRole.Petal ? 0.34f : 0.18f)
            + (float)Math.Cos(phase * 0.86f) * wrap * 0.22f * closed;
        float budY = pivot.Y
            + relY * Lerp(heightTight, 1f, bloom)
            - budLift
            + (float)Math.Sin(phase * 0.78f) * wrap * 0.24f * closed
            + signX * wrap * 0.08f * (role == FlowerRole.Petal ? 1f : 0.4f);

        return new PointF(
            Lerp(budX, openX, bloom),
            Lerp(budY, openY, bloom)
        );
    }

    private PointF ComputeParticlePoint(Particle p, float t, float bass, float mid, float treble)
    {
        float bloom = GetBandBloom(p.BandIndex, t);
        float roleLock = p.Role == FlowerRole.Petal ? 0.68f : p.Role == FlowerRole.Stem ? 0.62f : p.Role == FlowerRole.Smoke ? 1.18f : 0.88f;
        float shapeLock = Clamp(
            p.Energy * 0.8f +
            p.Contour * 0.92f +
            p.SubjectWeight * 0.5f +
            (p.Role == FlowerRole.Petal ? 0.28f : p.Role == FlowerRole.Stem ? 0.18f : 0f),
            0.28f,
            1.42f
        );
        float mobility = Clamp(
            (1f - p.Energy) * 0.76f +
            p.EdgeBias * 0.42f -
            p.Contour * 0.26f -
            p.SubjectWeight * 0.24f +
            (p.Role == FlowerRole.Smoke ? 0.36f : 0f),
            0.06f,
            1.08f
        );
        float driftScale = Math.Max(
            p.Role == FlowerRole.Smoke ? 0.58f : p.Role == FlowerRole.Petal ? 0.16f : p.Role == FlowerRole.Stem ? 0.12f : 0.22f,
            (1f - shapeLock * 0.42f + mid * 0.1f) * roleLock
        );
        float depthPhase = ComputeDepthPhase(p, t);
        PointF pivot = bandCenters[p.BandIndex];
        float relX = p.HomeX - pivot.X;
        float relY = p.HomeY - pivot.Y;
        float rotationPhase = (float)Math.Sin(t * 0.84f + p.BandIndex * 0.72f + p.Seed * 6.4f);
        float rotationAngle = rotationPhase * (0.028f + p.Depth * 0.044f + p.Contour * 0.026f) * (p.Role == FlowerRole.Smoke ? 0.6f : 1f);
        float rotatedRelX = relX * (float)Math.Cos(rotationAngle) - relY * (float)Math.Sin(rotationAngle);
        float rotatedRelY = relX * (float)Math.Sin(rotationAngle) + relY * (float)Math.Cos(rotationAngle);

        float flowA = PseudoNoise(p.HomeX * 0.0021f, p.HomeY * 0.0017f, t * 0.18f + p.Seed) * (float)(Math.PI * 2 * 2.7);
        float flowB = PseudoNoise(p.HomeY * 0.0019f + 9f, p.HomeX * 0.0015f + 13f, t * 0.14f + p.Seed) * (float)(Math.PI * 2 * 2.1);
        float breathing = (float)Math.Sin(t * 1.34f + p.HomeY * 0.014f + p.Seed * 5.1f);
        float pulse = (float)Math.Sin(t * 0.94f + p.Seed * 6.2f + p.Radial * 6.5f) * 0.5f + 0.5f;
        float micro = PseudoNoise(p.HomeX * 0.006f, p.HomeY * 0.006f, t * 0.36f + p.Seed) - 0.5f;

        float x = p.HomeX
            + (float)Math.Cos(flowA) * (5.4f + mobility * 5.4f) * (1f + bass * 0.6f) * driftScale
            + (float)Math.Sin(t * 1.03f + p.HomeY * 0.018f + p.Seed * 6f) * (3.8f + p.EdgeBias * 5.8f) * (1f + mid * 0.42f) * driftScale
            + (float)Math.Cos(flowB) * (3.5f + (1f - p.Radial) * 5.4f) * driftScale
            + micro * 11f * p.EdgeBias * (0.8f + treble * 0.45f) * driftScale;

        float y = p.HomeY
            + (float)Math.Sin(flowA) * (7.6f + mobility * 6.4f) * (1f + bass * 0.58f) * driftScale
            + breathing * (3.1f + p.EdgeBias * 5.8f) * (1f + mid * 0.3f) * driftScale
            - (1f - p.Energy) * (4.2f + pulse * 8.6f + bass * 7.2f) * driftScale
            - mid * (1.4f + p.EdgeBias * 3.2f) * (0.7f + (1f - shapeLock) * 0.45f);

        x += (rotatedRelX - relX) * (0.54f + p.SubjectWeight * 0.18f);
        y += (rotatedRelY - relY) * (0.42f + p.SubjectWeight * 0.12f);
        x += relX * (depthPhase - 0.5f) * 0.038f * (0.45f + p.Depth * 0.7f);
        y -= (depthPhase - 0.5f) * (2.4f + p.Depth * 5.6f + p.EdgeBias * 1.8f);

        if (p.Role == FlowerRole.Petal)
        {
            x = Lerp(x, p.HomeX, 0.3f + p.SubjectWeight * 0.12f);
            y = Lerp(y, p.HomeY, 0.24f + p.Contour * 0.12f);
        }
        else if (p.Role == FlowerRole.Stem)
        {
            x = Lerp(x, p.HomeX, 0.38f);
            y = Lerp(y, p.HomeY - bass * 1.1f, 0.3f);
        }

        PointF budPoint = ComputeBloomMorphPoint(p.HomeX, p.HomeY, p.BandIndex, p.Seed, p.Depth, p.Contour, p.Role, t);
        float burst = (1f - Math.Abs(bloom * 2f - 1f)) * (p.Role == FlowerRole.Petal ? 10f : 6f);
        float burstPhase = t * 2.1f + p.Seed * (float)(Math.PI * 2) + p.BandIndex * 0.7f;
        float budX = budPoint.X + (float)Math.Cos(burstPhase) * burst * (1f - bloom) * 0.3f;
        float budY = budPoint.Y + (float)Math.Sin(burstPhase) * burst * (1f - bloom) * 0.22f;

        return new PointF(
            Lerp(budX, x, bloom),
            Lerp(budY, y, bloom)
        );
    }

    private PointF ApplyBandSpin(float x, float y, int bandIndex, float t, float amount)
    {
        PointF pivot = bandCenters[Math.Max(0, Math.Min(BandCount - 1, bandIndex))];
        float relX = x - pivot.X;
        float relY = y - pivot.Y;
        float angle = (float)Math.Sin(t * 0.78f + bandIndex * 0.7f) * (0.016f + amount * 0.038f);
        float cosA = (float)Math.Cos(angle);
        float sinA = (float)Math.Sin(angle);
        return new PointF(
            pivot.X + relX * cosA - relY * sinA,
            pivot.Y + relX * sinA + relY * cosA
        );
    }

    private float ComputeDepthPhase(Particle p, float t)
    {
        return 0.5f + 0.5f * (float)Math.Sin(t * 1.02f + p.BandIndex * 0.9f + p.Depth * 3.8f + p.Seed * 6.2f);
    }

    private static float PseudoNoise(float x, float y, float z)
    {
        double v = Math.Sin(x * 12.9898 + y * 78.233 + z * 37.719) * 43758.5453;
        return (float)(v - Math.Floor(v));
    }

    private static float Clamp(float value, float min, float max)
    {
        if (value < min) return min;
        if (value > max) return max;
        return value;
    }

    private static float Map(float value, float inMin, float inMax, float outMin, float outMax)
    {
        if (Math.Abs(inMax - inMin) < 0.0001f) return outMin;
        return outMin + (value - inMin) / (inMax - inMin) * (outMax - outMin);
    }

    private static float Lerp(float a, float b, float t)
    {
        return a + (b - a) * t;
    }

    private static float SmoothStep(float t)
    {
        t = Clamp(t, 0f, 1f);
        return t * t * (3f - 2f * t);
    }

    private static int ClampByte(int value)
    {
        if (value < 0) return 0;
        if (value > 255) return 255;
        return value;
    }
}
"@

function Await-WinRTResult {
  param(
    [Parameter(Mandatory = $true)]$Operation,
    [Parameter(Mandatory = $true)][Type]$ResultType
  )

  $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1
  } | Select-Object -First 1

  $genericMethod = $method.MakeGenericMethod($ResultType)
  $task = $genericMethod.Invoke($null, @($Operation))
  $task.Wait()
  return $task.Result
}

function Await-WinRTProgressResult {
  param(
    [Parameter(Mandatory = $true)]$Operation,
    [Parameter(Mandatory = $true)][Type]$ResultType,
    [Parameter(Mandatory = $true)][Type]$ProgressType
  )

  $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetGenericArguments().Count -eq 2 -and $_.GetParameters().Count -eq 1
  } | Select-Object -First 1

  $genericMethod = $method.MakeGenericMethod($ResultType, $ProgressType)
  $task = $genericMethod.Invoke($null, @($Operation))
  $task.Wait()
  return $task.Result
}

function Add-WinRTCollectionItem {
  param(
    [Parameter(Mandatory = $true)][Type]$OwnerType,
    [Parameter(Mandatory = $true)]$Owner,
    [Parameter(Mandatory = $true)][string]$PropertyName,
    [Parameter(Mandatory = $true)]$Item
  )

  $property = $OwnerType.GetProperty($PropertyName)
  $collection = $property.GetValue($Owner)
  $collectionInterface = $property.PropertyType.GetInterfaces() | Where-Object {
    $_.IsGenericType -and $_.GetGenericTypeDefinition().FullName -eq 'System.Collections.Generic.ICollection`1'
  } | Select-Object -First 1

  $addMethod = $collectionInterface.GetMethod('Add')
  $null = $addMethod.Invoke($collection, @($Item))
}

Write-Output "Generating vertical frames..."
$renderer = New-Object FlowerExportRenderer($ImagePath, $Width, $Height, $Fps, $DurationSeconds)
$frameCount = $renderer.TotalFrames

$existingFrameCount = @(Get-ChildItem -LiteralPath $framesDir -Filter 'frame_*.png' -ErrorAction SilentlyContinue).Count
if ($existingFrameCount -ne $frameCount) {
  if (Test-Path $framesDir) {
    Remove-Item -LiteralPath $framesDir -Recurse -Force
  }
  New-Item -ItemType Directory -Path $framesDir -Force | Out-Null

  for ($i = 0; $i -lt $frameCount; $i++) {
    $framePath = Join-Path $framesDir ("frame_{0:D4}.png" -f $i)
    $renderer.RenderFrame($i, $framePath)
    if ($i % 24 -eq 0) {
      Write-Output ("Rendered frame {0}/{1}" -f ($i + 1), $frameCount)
    }
  }
} else {
  Write-Output ("Reusing existing frames: {0}" -f $existingFrameCount)
}

Write-Output "Composing MP4..."
$compositionType = [Windows.Media.Editing.MediaComposition, Windows.Media.Editing, ContentType = WindowsRuntime]
$composition = [Windows.Media.Editing.MediaComposition]::new()
$frameDuration = [TimeSpan]::FromSeconds(1.0 / $Fps)

$frameFiles = Get-ChildItem -LiteralPath $framesDir -Filter '*.png' | Sort-Object Name
foreach ($frameFile in $frameFiles) {
  $storageFile = Await-WinRTResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($frameFile.FullName)) ([Windows.Storage.StorageFile])
  $clip = Await-WinRTResult ([Windows.Media.Editing.MediaClip]::CreateFromImageFileAsync($storageFile, $frameDuration)) ([Windows.Media.Editing.MediaClip])
  Add-WinRTCollectionItem -OwnerType $compositionType -Owner $composition -PropertyName 'Clips' -Item $clip
}

if (-not $NoAudio) {
  $audioFile = Await-WinRTResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($AudioPath)) ([Windows.Storage.StorageFile])
  $audioSourceClip = Await-WinRTResult ([Windows.Media.Editing.MediaClip]::CreateFromFileAsync($audioFile)) ([Windows.Media.Editing.MediaClip])
  $embeddedTracksProperty = [Windows.Media.Editing.MediaClip].GetProperty('EmbeddedAudioTracks')
  $embeddedTracks = $embeddedTracksProperty.GetValue($audioSourceClip)
  $embeddedTrackItemProperty = $embeddedTracksProperty.PropertyType.GetProperty('Item')
  $embeddedTrack = $embeddedTrackItemProperty.GetValue($embeddedTracks, @(0))
  $audioTrack = [Windows.Media.Editing.BackgroundAudioTrack]::CreateFromEmbeddedAudioTrack($embeddedTrack)
  $targetDuration = [TimeSpan]::FromSeconds($DurationSeconds)
  if ($audioTrack.OriginalDuration -gt $targetDuration) {
    $audioTrack.TrimTimeFromEnd = $audioTrack.OriginalDuration - $targetDuration
  }
  $audioTrack.Volume = 1.0
  Add-WinRTCollectionItem -OwnerType $compositionType -Owner $composition -PropertyName 'BackgroundAudioTracks' -Item $audioTrack
}

$folderPath = Split-Path $OutputPath
$fileName = Split-Path $OutputPath -Leaf
$folder = Await-WinRTResult ([Windows.Storage.StorageFolder]::GetFolderFromPathAsync($folderPath)) ([Windows.Storage.StorageFolder])
$outputFile = Await-WinRTResult ($folder.CreateFileAsync($fileName, [Windows.Storage.CreationCollisionOption]::ReplaceExisting)) ([Windows.Storage.StorageFile])

$profile = [Windows.Media.MediaProperties.MediaEncodingProfile]::CreateMp4([Windows.Media.MediaProperties.VideoEncodingQuality]::HD720p)
$profile.Video.Width = [uint32]$Width
$profile.Video.Height = [uint32]$Height
$profile.Video.Bitrate = [uint32]$VideoBitrate

$result = Await-WinRTProgressResult ($composition.RenderToFileAsync($outputFile, [Windows.Media.Editing.MediaTrimmingPreference]::Precise, $profile)) ([Windows.Media.Transcoding.TranscodeFailureReason]) ([double])
Write-Output ("Render result: " + $result.ToString())

if (-not $KeepFrames -and (Test-Path $framesDir)) {
  Remove-Item -LiteralPath $framesDir -Recurse -Force
}

Write-Output ("Saved MP4 to: " + $OutputPath)
