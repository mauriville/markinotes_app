using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace MarkiNotes;

public sealed partial class ResizeHandle : Grid
{
    private static readonly InputSystemCursor SideToSide = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
    private static readonly InputSystemCursor UpAndDown = InputSystemCursor.Create(InputSystemCursorShape.SizeNorthSouth);
    private FrameworkElement? highlight;
    private bool hovered;
    private Thumb? thumb;

    public bool ResizesHeight
    {
        get => ReferenceEquals(ProtectedCursor, UpAndDown);
        set => ProtectedCursor = value ? UpAndDown : SideToSide;
    }

    public ResizeHandle()
    {
        ProtectedCursor = SideToSide;
        Loaded += ConnectThumb;
        Unloaded += DisconnectThumb;
        PointerEntered += (_, _) => { hovered = true; UpdateHighlight(); };
        PointerExited += (_, _) => { hovered = false; UpdateHighlight(); };
    }

    private void ConnectThumb(object sender, RoutedEventArgs args)
    {
        highlight = Children.OfType<FrameworkElement>().FirstOrDefault(child => child.Name == "HoverLine");
        for (var parent = VisualTreeHelper.GetParent(this); parent is not null; parent = VisualTreeHelper.GetParent(parent))
        {
            if (parent is not Thumb owner) continue;
            thumb = owner;
            thumb.DragStarted += DragStarted;
            thumb.DragCompleted += DragCompleted;
            break;
        }
        UpdateHighlight();
    }

    private void DisconnectThumb(object sender, RoutedEventArgs args)
    {
        if (thumb is null) return;
        thumb.DragStarted -= DragStarted;
        thumb.DragCompleted -= DragCompleted;
        thumb = null;
        hovered = false;
    }

    private void DragStarted(object sender, DragStartedEventArgs args) => UpdateHighlight();
    private void DragCompleted(object sender, DragCompletedEventArgs args) => UpdateHighlight();

    private void UpdateHighlight()
    {
        if (highlight is not null)
            highlight.Opacity = hovered || thumb?.IsDragging == true ? 1 : 0;
    }
}
