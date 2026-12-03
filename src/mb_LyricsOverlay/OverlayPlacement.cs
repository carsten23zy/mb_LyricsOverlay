using System.Drawing;

namespace MusicBeePlugin
{
    public enum HorizontalPosition { Free = 0, Left = 1, Center = 2, Right = 3 }
    public enum VerticalPosition { Free = 0, Top = 1, Middle = 2, Bottom = 3 }

    /// <summary>Placement of the overlay rectangle, independent of text alignment and screen APIs.</summary>
    public static class OverlayPlacement
    {
        public static Rectangle Calculate(Rectangle bounds, Rectangle display,
            HorizontalPosition horizontal, VerticalPosition vertical)
        {
            switch (horizontal)
            {
                case HorizontalPosition.Left: bounds.X = display.Left; break;
                case HorizontalPosition.Center: bounds.X = display.Left + (display.Width - bounds.Width) / 2; break;
                case HorizontalPosition.Right: bounds.X = display.Right - bounds.Width; break;
            }
            switch (vertical)
            {
                case VerticalPosition.Top: bounds.Y = display.Top; break;
                case VerticalPosition.Middle: bounds.Y = display.Top + (display.Height - bounds.Height) / 2; break;
                case VerticalPosition.Bottom: bounds.Y = display.Bottom - bounds.Height; break;
            }
            return bounds;
        }
    }
}
