import SwiftUI

/// Premium, custom-built video timeline (scrubber).
/// Used instead of the SwiftUI Slider to provide that elegant look from the v2 project.
struct PlayerTimeline: View {
    @Binding var value: Double
    var isSeekable: Bool = true
    var onEditingChanged: (Bool) -> Void
    var onDragValue: ((Double) -> Void)? = nil

    @State private var localValue: Double = 0
    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let currentDisplayValue = isDragging ? localValue : value
            let barHeight: CGFloat = isDragging ? 6 : 4
            let thumbSize: CGFloat = isDragging ? 20 : 14

            ZStack(alignment: .leading) {
                // 1. Background track — thinner and quieter so the
                // accent progress carries the eye, not the rail.
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(height: barHeight)

                // 2. Progress fill — the user's accent token, tying
                // the scrubber to the rest of the player chrome.
                // shahid-style: the green scrubber.
                Capsule()
                    .fill(AppTheme.brandGradient)
                    .frame(width: max(0, width * CGFloat(currentDisplayValue)), height: barHeight)

                // 3. Thumb — sürüklerken büyür. White core with a
                // hairline edge and one disciplined shadow.
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.10), lineWidth: 0.5))
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 1)
                    .offset(x: (width * CGFloat(currentDisplayValue)) - thumbSize / 2)
            }
            .animation(Motion.animate(Motion.pressSpring), value: isDragging)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isSeekable else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let clampedX = max(0, min(gesture.location.x, width))
                        localValue = Double(clampedX / width)
                        onDragValue?(localValue)
                    }
                    .onEnded { gesture in
                        guard isSeekable else { return }
                        let clampedX = max(0, min(gesture.location.x, width))
                        let finalVal = Double(clampedX / width)
                        value = finalVal
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 44) // HIG minimum touch target; the visual bar stays thin.
        // Light tick when the scrub grab begins/releases, like the native scrubber.
        .sensoryFeedback(.selection, trigger: isDragging)
    }
}

#Preview {
    ZStack {
        Color.black
        PlayerTimeline(value: .constant(0.42), onEditingChanged: { _ in })
            .padding()
    }
}
