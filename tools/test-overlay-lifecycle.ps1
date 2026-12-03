<#
.SYNOPSIS
  Regresses the .NET Framework Application.Exit crash without requiring MusicBee.
.EXAMPLE
  powershell -NoProfile -STA -ExecutionPolicy Bypass -File tools\test-overlay-lifecycle.ps1
#>
param(
    [string]$PluginPath = (Join-Path $PSScriptRoot '..\dist\mb_LyricsOverlay.dll'),
    [ValidateSet('All', 'Visible', 'Paused', 'Hidden', 'Disabled', 'Queued')]
    [string]$Scenario = 'All'
)
$ErrorActionPreference = 'Stop'
$PluginPath = (Resolve-Path -LiteralPath $PluginPath).Path
if ($Scenario -eq 'All') {
    foreach ($case in @('Visible', 'Paused', 'Hidden', 'Disabled', 'Queued')) {
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -PluginPath $PluginPath -Scenario $case
        if ($LASTEXITCODE -ne 0) { throw "Lifecycle regression failed: $case" }
    }
    return
}

Add-Type -Path $PluginPath
Add-Type -ReferencedAssemblies @($PluginPath, 'System.Windows.Forms', 'System.Drawing', 'System.Net.Http') -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;
using MusicBeePlugin;

public static class OverlayLifecycleCheck
{
    static readonly BindingFlags Private = BindingFlags.Instance | BindingFlags.NonPublic;

    static void Check(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }

    public static void Run(string scenario)
    {
        string dir = Path.Combine(Path.GetTempPath(), "LyricsOverlayLifecycle_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            // Show the host first to reproduce MusicBee's form enumeration order.
            using (var main = new Form { ShowInTaskbar = false, Opacity = 0 })
            {
                main.Show();
                var api = new Plugin.MusicBeeApiInterface();
                api.Player_GetPlayState = delegate { return scenario == "Paused" ? Plugin.PlayState.Paused : Plugin.PlayState.Playing; };
                api.MB_GetWindowHandle = delegate { return main.Handle; };
                var settings = new OverlaySettings { HideWhenPaused = true, Visible = scenario != "Hidden" };
                string settingsPath = Path.Combine(dir, "settings.json");
                settings.Save(settingsPath);
                using (var controller = new OverlayController(api, dir))
                {
                    var overlay = (Form)typeof(OverlayController).GetField("_form", Private).GetValue(controller);
                    var timer = (System.Windows.Forms.Timer)typeof(OverlayController).GetField("_timer", Private).GetValue(controller);
                    var plugin = new Plugin();
                    typeof(Plugin).GetField("_api", Private).SetValue(plugin, api);
                    typeof(Plugin).GetField("_controller", Private).SetValue(plugin, controller);
                    Check(overlay.Visible == (scenario != "Hidden" && scenario != "Paused"), "Initial visibility");
                    if (scenario == "Disabled")
                    {
                        plugin.Close(Plugin.PluginCloseReason.UserDisabled);
                        Check(overlay.IsDisposed, "Disabling must dispose the overlay immediately");
                        Check(!main.IsDisposed, "Disabling must leave the host open");
                        main.Close();
                    }
                    else
                    {
                        if (scenario == "Queued")
                        {
                            var worker = new Thread(controller.ToggleVisible);
                            worker.Start();
                            worker.Join(); // queues UI work without pumping the UI thread
                        }
                        bool closingCalled = false;
                        main.FormClosing += delegate
                        {
                            closingCalled = true;
                            plugin.Close(Plugin.PluginCloseReason.MusicBeeClosing);
                            Check((bool)typeof(OverlayController).GetField("_disposed", Private).GetValue(controller), "Stop controller work immediately");
                            Check(!timer.Enabled, "Stop polling during shutdown");
                            Check(!overlay.IsDisposed, "Do not remove forms during Application.Exit enumeration");
                            if (scenario == "Queued")
                            {
                                Application.DoEvents();
                                Check(controller.Settings.Visible, "Ignore UI work queued before shutdown");
                            }
                            plugin.Close(Plugin.PluginCloseReason.MusicBeeClosing); // idempotent
                        };
                        Application.Exit();
                        Check(closingCalled, "Host closing callback ran");
                        Check(overlay.IsDisposed, "Dispose the overlay after application exit");
                        Check(typeof(Plugin).GetField("_controller", Private).GetValue(plugin) == null, "Detach the controller");
                    }
                    Check(OverlaySettings.Load(settingsPath).HideWhenPaused, "Keep saved settings on shutdown");
                }
            }
        }
        finally
        {
            Directory.Delete(dir, true);
        }
        Console.WriteLine("Passed lifecycle scenario: " + scenario);
    }
}
'@
[OverlayLifecycleCheck]::Run($Scenario)
