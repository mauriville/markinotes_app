using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Windows.Foundation;
using Windows.Graphics;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private RectInt32[] titleBarRegions = [];

    private void UpdateTitleBarRegions()
    {
        if (closing || Workspace.XamlRoot is not { } root) return;
        var scale = root.RasterizationScale;
        var inset = AppWindow.TitleBar.RightInset / scale;
        if (CaptionInset.Width != inset) CaptionInset.Width = inset;

        var regions = new FrameworkElement[] { SidebarToggle, SearchBox }
            .Where(element => element.Visibility == Visibility.Visible &&
                element.ActualWidth > 0 && element.ActualHeight > 0)
            .Select(element =>
            {
                var bounds = element.TransformToVisual(Workspace).TransformBounds(
                    new Rect(0, 0, element.ActualWidth, element.ActualHeight));
                var left = (int)Math.Floor(bounds.Left * scale);
                var top = (int)Math.Floor(bounds.Top * scale);
                return new RectInt32(left, top, (int)Math.Ceiling(bounds.Right * scale) - left,
                    (int)Math.Ceiling(bounds.Bottom * scale) - top);
            }).ToArray();
        if (titleBarRegions.SequenceEqual(regions)) return;
        titleBarRegions = regions;
        InputNonClientPointerSource.GetForWindowId(AppWindow.Id)
            .SetRegionRects(NonClientRegionKind.Passthrough, regions);
    }
}
