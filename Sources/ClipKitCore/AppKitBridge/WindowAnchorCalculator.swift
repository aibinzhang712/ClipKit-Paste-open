import CoreGraphics
import Foundation

public enum ResizeCornerOrEdge: CaseIterable, Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case left
    case right
    case top
    case bottom
}

public enum WindowAnchorCalculator {
    public static let mainPanelSize = CGSize(width: 360, height: 620)
    public static let minMainPanelSize = CGSize(width: 320, height: 440)
    public static let maxMainPanelSize = CGSize(width: 760, height: 1080)
    public static let previewPanelSize = CGSize(width: 560, height: 520)
    public static let cursorHorizontalGap: CGFloat = 16
    /// Legacy default for callers without row geometry. The UI supplies the
    /// measured first-row center instead of relying on this estimate.
    public static let cursorTopOffset: CGFloat = 140
    public static let screenEdgeMargin: CGFloat = 8
    public static let previewGap: CGFloat = 10

    /// Computes new AppKit window frame when dragging any of the 4 corners or 4 edges,
    /// keeping the opposite corner/edge strictly pinned on screen while enforcing `minSize...maxSize`.
    public static func computeResizedFrame(
        initialFrame: CGRect,
        deltaX: CGFloat,
        deltaY: CGFloat,
        edge: ResizeCornerOrEdge,
        minSize: CGSize = minMainPanelSize,
        maxSize: CGSize = maxMainPanelSize
    ) -> CGRect {
        var x = initialFrame.minX
        var y = initialFrame.minY
        var w = initialFrame.width
        var h = initialFrame.height

        switch edge {
        case .bottomRight:
            w = min(max(initialFrame.width + deltaX, minSize.width), maxSize.width)
            h = min(max(initialFrame.height - deltaY, minSize.height), maxSize.height)
            x = initialFrame.minX
            y = initialFrame.maxY - h

        case .bottomLeft:
            w = min(max(initialFrame.width - deltaX, minSize.width), maxSize.width)
            h = min(max(initialFrame.height - deltaY, minSize.height), maxSize.height)
            x = initialFrame.maxX - w
            y = initialFrame.maxY - h

        case .topRight:
            w = min(max(initialFrame.width + deltaX, minSize.width), maxSize.width)
            h = min(max(initialFrame.height + deltaY, minSize.height), maxSize.height)
            x = initialFrame.minX
            y = initialFrame.minY

        case .topLeft:
            w = min(max(initialFrame.width - deltaX, minSize.width), maxSize.width)
            h = min(max(initialFrame.height + deltaY, minSize.height), maxSize.height)
            x = initialFrame.maxX - w
            y = initialFrame.minY

        case .right:
            w = min(max(initialFrame.width + deltaX, minSize.width), maxSize.width)
            x = initialFrame.minX

        case .left:
            w = min(max(initialFrame.width - deltaX, minSize.width), maxSize.width)
            x = initialFrame.maxX - w

        case .top:
            h = min(max(initialFrame.height + deltaY, minSize.height), maxSize.height)
            y = initialFrame.minY

        case .bottom:
            h = min(max(initialFrame.height - deltaY, minSize.height), maxSize.height)
            y = initialFrame.maxY - h
        }

        return CGRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }

    /// Fits content before positioning so even a saved large window stays on a
    /// smaller display. This never changes the user's saved preferred dimensions.
    public static func fittedPanelSize(_ preferred: CGSize, visibleFrame: CGRect) -> CGSize {
        CGSize(width: min(max(1, preferred.width), max(1, visibleFrame.width - 2 * screenEdgeMargin)),
               height: min(max(1, preferred.height), max(1, visibleFrame.height - 2 * screenEdgeMargin)))
    }

    public static func constrainPanelFrame(_ frame: CGRect, visibleFrame: CGRect) -> CGRect {
        let size = fittedPanelSize(frame.size, visibleFrame: visibleFrame)
        let minX = visibleFrame.minX + min(screenEdgeMargin, max(0, (visibleFrame.width - size.width) / 2))
        let minY = visibleFrame.minY + min(screenEdgeMargin, max(0, (visibleFrame.height - size.height) / 2))
        let maxX = max(minX, visibleFrame.maxX - size.width - screenEdgeMargin)
        let maxY = max(minY, visibleFrame.maxY - size.height - screenEdgeMargin)
        return CGRect(x: min(max(frame.minX, minX), maxX).rounded(),
                      y: min(max(frame.minY, minY), maxY).rounded(),
                      width: size.width, height: size.height)
    }

    /// Keeps the pointer beside the first row, flipping horizontally only when
    /// needed. Usable screen bounds take precedence over row alignment.
    public static func computeMainPanelOrigin(
        mouseLocation: CGPoint,
        panelSize: CGSize = mainPanelSize,
        visibleFrame: CGRect,
        firstRowCenterFromTop: CGFloat = cursorTopOffset
    ) -> CGPoint {
        let size = fittedPanelSize(panelSize, visibleFrame: visibleFrame)
        var x = mouseLocation.x + cursorHorizontalGap
        if x + size.width > visibleFrame.maxX - screenEdgeMargin {
            let left = mouseLocation.x - size.width - cursorHorizontalGap
            if left >= visibleFrame.minX + screenEdgeMargin {
                x = left
            } else {
                // Neither side fits: prefer the side with more available space.
                x = mouseLocation.x - visibleFrame.minX > visibleFrame.maxX - mouseLocation.x ? left : x
            }
        }
        let rowOffset = firstRowCenterFromTop.isFinite ? firstRowCenterFromTop : cursorTopOffset
        let idealY = mouseLocation.y + min(max(rowOffset, 0), size.height) - size.height
        return constrainPanelFrame(CGRect(origin: CGPoint(x: x, y: idealY), size: size), visibleFrame: visibleFrame).origin
    }

    public static func menuBarPanelFrame(anchor: CGRect, panelSize: CGSize, visibleFrame: CGRect) -> CGRect {
        let size = fittedPanelSize(panelSize, visibleFrame: visibleFrame)
        return constrainPanelFrame(
            CGRect(x: anchor.midX - size.width / 2, y: anchor.minY - 8 - size.height,
                   width: size.width, height: size.height),
            visibleFrame: visibleFrame
        )
    }

    /// Computes AppKit bottom-left origin for Spacebar QuickPreviewPanel docked beside mainPanel (right preferred, flips left).
    public static func computePreviewPanelOrigin(
        mainFrame: CGRect,
        previewSize: CGSize = previewPanelSize,
        visibleFrame: CGRect
    ) -> CGPoint {
        var x = mainFrame.maxX + previewGap
        if x + previewSize.width > visibleFrame.maxX - screenEdgeMargin {
            x = mainFrame.minX - previewSize.width - previewGap
        }
        x = min(max(x, visibleFrame.minX + screenEdgeMargin), visibleFrame.maxX - previewSize.width - screenEdgeMargin)

        let idealOriginY = mainFrame.maxY - previewSize.height
        let y = min(max(idealOriginY, visibleFrame.minY + screenEdgeMargin), visibleFrame.maxY - previewSize.height - screenEdgeMargin)
        return CGPoint(x: round(x), y: round(y))
    }
}
