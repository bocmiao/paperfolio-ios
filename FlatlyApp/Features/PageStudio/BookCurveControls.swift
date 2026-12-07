import SwiftUI
import FlatlyCore

struct BookCurveControls: View {
    @Binding var curvature: BookCurvature

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("书脊曲线校正").font(.headline)
                Spacer()
                Button("归零") { curvature = .flat }.disabled(curvature == .flat)
            }
            Text("调节弯曲方向使文字基线变直，再展开受到挤压的内侧字行。批量处理时沿用这组参数。")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Text("基线弯曲")
                Spacer()
                Text("\(Int((curvature.bend * 100).rounded()))").monospacedDigit()
            }
            Slider(value: $curvature.bend, in: -1...1, step: 0.025).accessibilityLabel("基线弯曲")
            HStack {
                Text("内侧展开")
                Spacer()
                Text(curvature.pinch.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
            Slider(value: $curvature.pinch, in: 0...1, step: 0.025).accessibilityLabel("内侧展开")
        }
    }
}
