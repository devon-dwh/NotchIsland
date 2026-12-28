import SwiftUI

struct ThermalMonitorView: View {
    @ObservedObject var monitor: ThermalMonitor
    @State private var showSensorDetails: Bool = false

    private var accentColor: Color {
        IslandTheme.color(for: monitor.snapshot.level)
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    var body: some View {
        let snap = monitor.snapshot

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 7) {
                heroSummaryCard(snap: snap)

                if !snap.zones.isEmpty {
                    LazyVGrid(columns: gridColumns, spacing: 6) {
                        ForEach(snap.zones) { zone in
                            zoneTile(zone)
                        }
                    }
                } else {
                    emptyHardwareCard(snap: snap)
                }

                if !snap.fans.isEmpty {
                    fansCard(snap.fans)
                } else if snap.hasHardwareReadings {
                    passiveCoolingRow
                }

                if !snap.detailedSensors.isEmpty {
                    detailedSensorsSection(snap.detailedSensors)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Hero Thermal Gauge Card
    private func heroSummaryCard(snap: ThermalSnapshot) -> some View {
        HStack(spacing: 12) {
            // Circular Thermal Gauge Ring
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: 5.5)

                Circle()
                    .trim(from: 0, to: snap.gaugeRatio)
                    .stroke(
                        AngularGradient(
                            colors: [accentColor.opacity(0.68), accentColor],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.40), value: snap.gaugeRatio)

                VStack(spacing: 0) {
                    Text(monitor.formatCompactTemp(snap.primaryCelsius))
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.25), value: snap.primaryCelsius ?? 0)

                    Text(snap.zones.first?.kind.shortTitle ?? "温度")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(snap.level.rawValue)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accentColor.opacity(0.16)))

                    Text("热压力 \(snap.systemStateLabel)")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    Button(action: { monitor.toggleUnit() }) {
                        Text(monitor.unitSymbol)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.10))
                                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("切换摄氏度 (°C) / 华氏度 (°F)")
                }

                HStack(spacing: 8) {
                    if let peak = snap.peakCelsius {
                        Label {
                            Text("峰值 \(monitor.formatTemp(peak, decimals: 1))")
                                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                        } icon: {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(accentColor.opacity(0.88))
                        }
                    }

                    if let fan = snap.fans.first {
                        Label {
                            Text(fan.currentRPM > 0 ? ThermalMonitor.formatRPM(fan.currentRPM) : "风扇静音")
                                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.68))
                        } icon: {
                            Image(systemName: "fan.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(fan.currentRPM > 0 ? IslandTheme.blue.opacity(0.85) : IslandTheme.green.opacity(0.82))
                        }
                    } else {
                        Text(snap.sourceLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
                .lineLimit(1)

                if monitor.history.count >= 2 {
                    ThermalSparklineView(points: monitor.history, color: accentColor)
                        .frame(height: 15)
                } else {
                    Text("实时读取 \(snap.sourceLabel) 硬件传感器")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .islandGlassCard(cornerRadius: 12, tint: accentColor.opacity(0.45))
    }

    // MARK: - Zone Tile
    private func zoneTile(_ zone: ThermalZoneReading) -> some View {
        let color = IslandTheme.color(for: zone.level)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: zone.kind.iconName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 14)

                Text(zone.kind.title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)

                Spacer(minLength: 2)

                Text(monitor.formatTemp(zone.averageCelsius, decimals: 1))
                    .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.95))
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: zone.averageCelsius)
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.72), color],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(5, proxy.size.width * zone.normalizedRatio))
                        .animation(.easeOut(duration: 0.35), value: zone.normalizedRatio)
                }
            }
            .frame(height: 3.5)

            HStack {
                Text("峰值 \(monitor.formatTemp(zone.peakCelsius))")
                    .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.46))

                Spacer()

                Text(zone.sensorCount > 1 ? "\(zone.sensorCount) 点" : zone.level.rawValue)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(zone.sensorCount > 1 ? Color.white.opacity(0.40) : color.opacity(0.88))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(IslandTheme.rowFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Fan Speed Card
    private func fansCard(_ fans: [FanReading]) -> some View {
        VStack(spacing: 6) {
            ForEach(fans) { fan in
                let fanColor: Color = fan.speedPercent >= 75
                    ? IslandTheme.amber
                    : IslandTheme.blue

                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "fan.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(fanColor)

                        Text(fans.count == 1 ? "散热风扇" : fan.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))

                        Spacer()

                        Text(ThermalMonitor.formatRPM(fan.currentRPM))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .contentTransition(.numericText())

                        Text(fan.currentRPM > 0 ? "\(fan.speedPercent)%" : "静音")
                            .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(fan.currentRPM > 0 ? fanColor : IslandTheme.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill((fan.currentRPM > 0 ? fanColor : IslandTheme.green).opacity(0.16)))
                    }

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(fanColor)
                                .frame(width: max(fan.currentRPM > 0 ? 4 : 0, proxy.size.width * fan.speedRatio))
                                .animation(.easeOut(duration: 0.35), value: fan.speedRatio)
                        }
                    }
                    .frame(height: 3.5)

                    HStack {
                        Text("最低 \(ThermalMonitor.formatRPM(fan.minRPM))")
                        Spacer()
                        Text("最高 \(ThermalMonitor.formatRPM(fan.maxRPM))")
                    }
                    .font(.system(size: 8.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.38))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(IslandTheme.rowFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 0.5)
                )
        )
    }

    private var passiveCoolingRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "wind")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(IslandTheme.green.opacity(0.82))
            Text("当前机型为被动散热（无内置风扇）")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.54))
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
    }

    // MARK: - Expandable Sensor Details
    private func detailedSensorsSection(_ sensors: [ThermalSensorDetail]) -> some View {
        VStack(spacing: 5) {
            Button(action: {
                withAnimation(.easeOut(duration: 0.18)) {
                    showSensorDetails.toggle()
                }
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.56))
                    Text("传感器明细（\(sensors.count) 项）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Spacer()
                    Image(systemName: showSensorDetails ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                )
            }
            .buttonStyle(.plain)

            if showSensorDetails {
                VStack(spacing: 3) {
                    ForEach(sensors) { sensor in
                        let c = IslandTheme.color(for: sensor.zone.heatLevel(for: sensor.celsius))
                        HStack(spacing: 6) {
                            Circle()
                                .fill(c)
                                .frame(width: 5, height: 5)
                            Text(sensor.label)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Text(monitor.formatTemp(sensor.celsius, decimals: 1))
                                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.03))
                        )
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func emptyHardwareCard(snap: ThermalSnapshot) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "thermometer.medium")
                .font(.system(size: 20))
                .foregroundStyle(accentColor.opacity(0.75))
            Text("当前系统热状态：\(snap.systemStateLabel)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.84))
            Text("未能读取到详细硬件温度传感器，已自动降级为系统热压力监测")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.46))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 12)
        .islandGlassCard(cornerRadius: 12)
    }
}

private struct ThermalSparklineView: View {
    let points: [Double]
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let minVal = max(15, (points.min() ?? 30) - 4)
            let maxVal = min(115, max(minVal + 8, (points.max() ?? 60) + 3))
            let span = max(4.0, maxVal - minVal)

            let linePath = Path { path in
                for (index, value) in points.enumerated() {
                    let x = points.count > 1 ? w * CGFloat(index) / CGFloat(points.count - 1) : w
                    let norm = min(max((value - minVal) / span, 0), 1)
                    let y = h * (1.0 - CGFloat(norm))
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }

            let areaPath = Path { path in
                path.addPath(linePath)
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }

            ZStack {
                areaPath.fill(
                    LinearGradient(
                        colors: [color.opacity(0.24), color.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                linePath.stroke(
                    color.opacity(0.92),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}
