<#
.SYNOPSIS
  Checks display anchoring, the on-overlay lock button, and settings transactions without MusicBee.
.EXAMPLE
  powershell -NoProfile -STA -ExecutionPolicy Bypass -File tools\test-overlay-placement.ps1
#>
param(
    [string]$PluginPath = (Join-Path $PSScriptRoot '..\dist\mb_LyricsOverlay.dll'),
    [string]$ArtifactDirectory = ''
)
$ErrorActionPreference = 'Stop'
$PluginPath = (Resolve-Path -LiteralPath $PluginPath).Path
if ($ArtifactDirectory) {
    $ArtifactDirectory = [System.IO.Path]::GetFullPath($ArtifactDirectory)
    [System.IO.Directory]::CreateDirectory($ArtifactDirectory) | Out-Null
}
Add-Type -Path $PluginPath
Add-Type -ReferencedAssemblies @($PluginPath, 'System.Windows.Forms', 'System.Drawing', 'System.Net.Http') -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using MusicBeePlugin;

public static class OverlayPlacementCheck
{
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr handle);
    const BindingFlags Private = BindingFlags.Instance | BindingFlags.NonPublic;
    static int _checks;

    static void Check(bool condition, string message)
    {
        _checks++;
        if (!condition) throw new Exception(message);
    }

    static object Field(object instance, string name)
    {
        return instance.GetType().GetField(name, Private).GetValue(instance);
    }

    static void Invoke(object instance, string name, params object[] args)
    {
        instance.GetType().GetMethod(name, Private).Invoke(instance, args);
    }

    static Rectangle Button(OverlayForm form)
    {
        return (Rectangle)typeof(OverlayForm).GetProperty("LockButtonBounds", Private).GetValue(form, null);
    }

    static void Mouse(OverlayForm form, string method, Point point, MouseButtons button)
    {
        Invoke(form, method, new MouseEventArgs(button, 1, point.X, point.Y, 0));
    }

    static Point Center(Rectangle rectangle)
    {
        return new Point(rectangle.X + rectangle.Width / 2, rectangle.Y + rectangle.Height / 2);
    }

    static int Dispatch(OverlayForm form, int message, IntPtr parameter)
    {
        object[] args = { Message.Create(form.Handle, message, IntPtr.Zero, parameter) };
        typeof(OverlayForm).GetMethod("WndProc", Private).Invoke(form, args);
        return ((Message)args[0]).Result.ToInt32();
    }

    static int Hit(OverlayForm form, Point local)
    {
        var screen = form.PointToScreen(local);
        int packed = (screen.X & 0xffff) | ((screen.Y & 0xffff) << 16);
        return Dispatch(form, 0x0084, new IntPtr(packed));
    }

    static void Drag(OverlayForm form, Point destination)
    {
        Dispatch(form, 0x0231, IntPtr.Zero);
        IntPtr rect = Marshal.AllocHGlobal(16);
        try
        {
            Marshal.Copy(new[] { destination.X, destination.Y, destination.X + form.Width, destination.Y + form.Height }, 0, rect, 4);
            Dispatch(form, 0x0216, rect);
            form.Location = destination;
        }
        finally { Marshal.FreeHGlobal(rect); }
        Dispatch(form, 0x0232, IntPtr.Zero);
    }

    static void Geometry()
    {
        var display = new Rectangle(-1920, -100, 1920, 1080);
        var bounds = new Rectangle(17, 19, 501, 171);
        int[] xs = { 17, -1920, -1211, -501 };
        int[] ys = { 19, -100, 354, 809 };
        for (int h = 0; h < 4; h++)
            for (int v = 0; v < 4; v++)
            {
                var result = OverlayPlacement.Calculate(bounds, display, (HorizontalPosition)h, (VerticalPosition)v);
                Check(result == new Rectangle(xs[h], ys[v], 501, 171), "Independent anchor combination " + h + "," + v);
            }
        var centered = OverlayPlacement.Calculate(bounds, display, HorizontalPosition.Center, VerticalPosition.Middle);
        Check(Math.Abs(centered.Left + centered.Width / 2.0 - (display.Left + display.Width / 2.0)) <= 0.5, "Odd width centering");
        Check(Math.Abs(centered.Top + centered.Height / 2.0 - (display.Top + display.Height / 2.0)) <= 0.5, "Odd height centering");
        var large = OverlayPlacement.Calculate(new Rectangle(0, 0, 2400, 1400), display, HorizontalPosition.Right, VerticalPosition.Bottom);
        Check(large == new Rectangle(-2400, -420, 2400, 1400), "Oversized box retains size and exact edges");
        foreach (int dpi in new[] { 96, 144, 192 })
        {
            var size = new Size(200 * dpi / 96, 60 * dpi / 96);
            var button = (Rectangle)typeof(OverlayForm).GetMethod("CalculateLockButtonBounds", BindingFlags.Static | BindingFlags.NonPublic)
                .Invoke(null, new object[] { size, dpi });
            int grip = 8 * dpi / 96;
            Check(button.Size == new Size(28 * dpi / 96, 28 * dpi / 96), "Button hit size at DPI " + dpi);
            Check(button.Left >= grip && button.Top > grip && button.Right < size.Width - grip && button.Bottom < size.Height - grip,
                "Button stays inside minimum size and clear of grips at DPI " + dpi);
        }
        Console.WriteLine("Geometry and DPI checks passed.");
    }

    static void FormChecks(string artifacts)
    {
        var settings = new OverlaySettings { Width = 501, Height = 171, HorizontalPosition = HorizontalPosition.Center, VerticalPosition = VerticalPosition.Bottom };
        using (var form = new OverlayForm(settings))
        {
            var handle = form.Handle;
            var display = Screen.FromRectangle(form.Bounds).Bounds;
            Check(form.Bounds == OverlayPlacement.Calculate(form.Bounds, display, HorizontalPosition.Center, VerticalPosition.Bottom), "Startup anchors use full display");
            Dispatch(form, 0x0231, IntPtr.Zero);
            form.Bounds = new Rectangle(form.Left + 20, form.Top + 15, 601, 201);
            Dispatch(form, 0x0232, IntPtr.Zero);
            Check(form.Bounds == OverlayPlacement.Calculate(form.Bounds, display, HorizontalPosition.Center, VerticalPosition.Bottom), "Resize reapplies original monitor anchors");
            Drag(form, new Point(form.Left + 25, form.Top - 30));
            Check(settings.HorizontalPosition == HorizontalPosition.Free && settings.VerticalPosition == VerticalPosition.Free, "Dragging releases both anchors");
            var anchored = settings.Clone();
            anchored.HorizontalPosition = HorizontalPosition.Right;
            anchored.VerticalPosition = VerticalPosition.Top;
            form.ApplySettings(anchored);
            Drag(form, form.Location);
            Check(anchored.HorizontalPosition == HorizontalPosition.Right && anchored.VerticalPosition == VerticalPosition.Top, "Click without movement preserves anchors");
            typeof(OverlayForm).GetField("_displayName", Private).SetValue(form, "disconnected-test-monitor");
            Invoke(form, "RefreshDisplayPlacement");
            Check(form.Right == Screen.PrimaryScreen.Bounds.Right && form.Top == Screen.PrimaryScreen.Bounds.Top, "Disconnected monitor falls back with anchors intact");

            var point = Center(Button(form));
            var original = form.Bounds;
            Check(Hit(form, point) == 1, "Lock button uses client hit testing");
            Check(Hit(form, new Point(2, 2)) == 13, "Corner still resizes");
            Check(Hit(form, new Point(80, 40)) == 2, "Body still drags");
            int requests = 0;
            form.LockRequested += delegate
            {
                requests++;
                var locked = anchored.Clone();
                locked.Locked = true;
                form.ApplySettings(locked);
            };
            Mouse(form, "OnMouseDown", point, MouseButtons.Left);
            Check(form.Capture, "Button captures mouse");
            Mouse(form, "OnMouseUp", new Point(80, 40), MouseButtons.Left);
            Check(requests == 0 && !form.Capture, "Releasing outside cancels locking");
            Mouse(form, "OnMouseDown", point, MouseButtons.Left);
            form.Capture = false;
            Mouse(form, "OnMouseUp", point, MouseButtons.Left);
            Check(requests == 0, "Lost capture cancels locking");
            Mouse(form, "OnMouseDown", point, MouseButtons.Right);
            Mouse(form, "OnMouseUp", point, MouseButtons.Right);
            Check(requests == 0, "Right click does not lock");
            var surface = (Bitmap)Field(form, "_surface");
            Check(surface.GetPixel(Button(form).Left + 3, Button(form).Top + 3).A > 200, "Unlocked button drawn over edit panel");
            if (artifacts.Length > 0) surface.Save(Path.Combine(artifacts, "overlay-unlocked.png"), ImageFormat.Png);
            Mouse(form, "OnMouseDown", point, MouseButtons.Left);
            Mouse(form, "OnMouseUp", point, MouseButtons.Left);
            Check(requests == 1 && form.Bounds == original, "Lock click requests once without moving or resizing");
            Check(Hit(form, point) == -1 && Hit(form, new Point(2, 2)) == -1, "Locked button and edges pass clicks through");
            surface = (Bitmap)Field(form, "_surface");
            Check(surface.GetPixel(point.X, point.Y).A == 0 && surface.GetPixel(2, 2).A == 0, "Locked button and outline disappear");
            Mouse(form, "OnMouseDown", point, MouseButtons.Left);
            Mouse(form, "OnMouseUp", point, MouseButtons.Left);
            Check(requests == 1, "Repeated locked clicks cannot toggle back");
            form.ApplySettings(anchored);
            Check(Hit(form, point) == 1 && ((Bitmap)Field(form, "_surface")).GetPixel(point.X, point.Y).A > 200, "Unlock restores button and editing");
        }
        Console.WriteLine("Overlay input, rendering, resize and display fallback checks passed.");
    }

    static void SettingsChecks(string dir, string artifacts)
    {
        string path = Path.Combine(dir, "settings.json");
        File.WriteAllText(path, "{\"Width\":501,\"Height\":171}");
        var legacy = OverlaySettings.Load(path);
        Check(legacy.HorizontalPosition == HorizontalPosition.Free && legacy.VerticalPosition == VerticalPosition.Free, "Older settings default to Free");
        legacy.Visible = false;
        legacy.Save(path);
        var api = new Plugin.MusicBeeApiInterface();
        api.Player_GetPlayState = delegate { return Plugin.PlayState.Playing; };
        using (var controller = new OverlayController(api, dir))
        {
            var form = (OverlayForm)Field(controller, "_form");
            var originalBounds = form.Bounds;
            string originalFile = File.ReadAllText(path);
            var initial = controller.BeginSettingsEdit();
            using (var dialog = new SettingsForm(initial))
            {
                dialog.Changed += s => controller.ApplySettings(s, false);
                controller.SettingsChanged += dialog.SynchronizePlacement;
                try
                {
                    ((ComboBox)Field(dialog, "_horizontalPosition")).SelectedItem = HorizontalPosition.Center;
                    ((ComboBox)Field(dialog, "_verticalPosition")).SelectedItem = VerticalPosition.Bottom;
                    var area = Screen.FromRectangle(form.Bounds).Bounds;
                    Check(form.Bottom == area.Bottom && Math.Abs(form.Left + form.Width / 2.0 - (area.Left + area.Width / 2.0)) <= 0.5, "Settings preview snaps live");
                    Check(dialog.Result.X == form.Left && dialog.Result.Y == form.Top, "Settings receive actual snapped bounds");
                    Invoke(dialog, "ResetDefaults");
                    Check(dialog.Result.HorizontalPosition == HorizontalPosition.Center && dialog.Result.VerticalPosition == VerticalPosition.Bottom, "Reset preserves anchors");
                    controller.SetLocked(true);
                    Check(dialog.Result.Locked && ((CheckBox)Field(dialog, "_lockControl")).Checked, "External locking synchronizes settings checkbox");
                    controller.SetLocked(false);
                    Drag(form, new Point(form.Left + 23, form.Top - 19));
                    Check(dialog.Result.HorizontalPosition == HorizontalPosition.Free && dialog.Result.VerticalPosition == VerticalPosition.Free, "Drag synchronizes position controls");
                    Check(dialog.Result.X == form.Left && dialog.Result.Y == form.Top, "Drag synchronizes dialog bounds");
                    controller.SaveSettings();
                    Check(File.ReadAllText(path) == originalFile, "Preview, reset, lock and drag remain provisional");
                    if (artifacts.Length > 0)
                    {
                        // Showing without opacity realizes child controls for DrawToBitmap.
                        dialog.Opacity = 0;
                        dialog.Show();
                        dialog.PerformLayout();
                        using (var image = new Bitmap(dialog.Width, dialog.Height))
                        {
                            dialog.DrawToBitmap(image, new Rectangle(Point.Empty, image.Size));
                            image.Save(Path.Combine(artifacts, "settings.png"), ImageFormat.Png);
                        }
                        dialog.Hide();
                    }
                }
                finally { controller.SettingsChanged -= dialog.SynchronizePlacement; }
                controller.EndSettingsEdit(dialog.Result, false);
            }
            Check(form.Bounds == originalBounds && !controller.Settings.Locked, "Cancel restores opening bounds and lock state");
            Check(controller.Settings.HorizontalPosition == HorizontalPosition.Free && controller.Settings.VerticalPosition == VerticalPosition.Free, "Cancel restores opening anchors");
            var accepted = controller.BeginSettingsEdit();
            accepted.HorizontalPosition = HorizontalPosition.Center;
            accepted.VerticalPosition = VerticalPosition.Bottom;
            controller.ApplySettings(accepted, false);
            var button = Center(Button(form));
            Mouse(form, "OnMouseDown", button, MouseButtons.Left);
            Mouse(form, "OnMouseUp", button, MouseButtons.Left);
            Check(controller.Settings.Locked, "Real button event locks through controller");
            controller.EndSettingsEdit(controller.Settings.Clone(), true);
            var saved = OverlaySettings.Load(path);
            Check(saved.Locked && saved.HorizontalPosition == HorizontalPosition.Center && saved.VerticalPosition == VerticalPosition.Bottom, "OK persists anchors and on-overlay lock");
            Check(saved.GetBounds() == form.Bounds, "Restart restores snapped bounds");
            controller.ToggleLocked();
            Check(!controller.Settings.Locked && !OverlaySettings.Load(path).Locked, "Menu/hotkey unlock persists");
            Mouse(form, "OnMouseDown", button, MouseButtons.Left);
            Mouse(form, "OnMouseUp", button, MouseButtons.Left);
            Check(OverlaySettings.Load(path).Locked, "Lock button outside Settings saves immediately");
            controller.ToggleVisible();
            using (var modal = new SettingsForm(controller.BeginSettingsEdit()))
            {
                modal.Opacity = 0;
                modal.Shown += delegate
                {
                    Check(!IsWindowEnabled(form.Handle), "Modal dialog initially disables the overlay");
                    controller.EnableOverlayInteraction();
                    Check(IsWindowEnabled(form.Handle), "Overlay remains interactive while Settings is modal");
                    modal.DialogResult = DialogResult.Cancel;
                };
                modal.ShowDialog();
                controller.EndSettingsEdit(modal.Result, false);
            }
        }
        Console.WriteLine("Settings compatibility, synchronization, Cancel, OK and persistence checks passed.");
    }

    public static void Run(string artifacts)
    {
        string dir = Path.Combine(Path.GetTempPath(), "LyricsOverlayPlacement_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            Geometry();
            FormChecks(artifacts);
            SettingsChecks(dir, artifacts);
            Console.WriteLine("Passed " + _checks + " overlay placement checks.");
        }
        finally { Directory.Delete(dir, true); }
    }
}
'@
[OverlayPlacementCheck]::Run($ArtifactDirectory)
