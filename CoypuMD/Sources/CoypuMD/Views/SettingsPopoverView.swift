import SwiftUI

struct SettingsPopoverView: View {
    @ObservedObject var workspace: WorkspaceManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
                // 1. Theme picker (4 evenly spaced Apple swatches)
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("外观主题")

                    HStack(spacing: 8) {
                        ForEach(ReaderTheme.allCases) { theme in
                            let selected = workspace.settings.theme == theme
                            Button {
                                workspace.settings.theme = theme
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(theme.swatchColor)
                                            .frame(height: 36)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.16), lineWidth: selected ? 2.2 : 1)
                                            )

                                        if theme == .system {
                                            Image(systemName: "circle.lefthalf.filled")
                                                .font(.system(size: 15))
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("Aa")
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(theme == .night ? Color.white : Color.black.opacity(0.84))
                                        }
                                    }
                                    Text(theme.label)
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider()

                // 2. Page Display Mode (整页 / 分页 / 连续)
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("页面显示")

                    HStack(spacing: 8) {
                        ForEach(ReaderPageMode.allCases) { mode in
                            let selected = workspace.settings.pageMode == mode
                            Button {
                                workspace.settings.pageMode = mode
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                    Text(mode.label)
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? Color.accentColor : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if workspace.settings.pageMode == .singlePage {
                        Toggle("整页自动缩放以完整适配窗口高度", isOn: $workspace.settings.fitSinglePage)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.system(size: 11.5))
                            .padding(.top, 2)
                    }
                }

                Divider()

                // 3. Font family (3 spacious preview cards — zero text clipping!)
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("阅读字体")

                    HStack(spacing: 8) {
                        fontCard(.sans, sample: "Aa 苹方", subtitle: "系统无衬线", design: .default)
                        fontCard(.serif, sample: "Aa 宋体", subtitle: "学术衬线", design: .serif)
                        fontCard(.mono, sample: "Aa 等宽", subtitle: "代码等宽", design: .monospaced)
                    }
                }

                // 4. Font size & Line height
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("字号大小")
                        Spacer()
                        Text("\(String(format: "%.1f", workspace.settings.fontSize)) pt")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Button {
                            workspace.settings.fontSize = max(13, workspace.settings.fontSize - 1)
                        } label: {
                            Text("A-")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            workspace.settings.fontSize = 16.5
                        } label: {
                            Text("默认")
                                .font(.system(size: 12))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            workspace.settings.fontSize = min(24, workspace.settings.fontSize + 1)
                        } label: {
                            Text("A+")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack {
                        sectionTitle("行间距")
                        Spacer()
                        Text(String(format: "%.2f×", workspace.settings.lineHeight))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $workspace.settings.lineHeight, in: 1.4...2.2, step: 0.05)
                }

                Divider()

                // 5. Content width presets including Full-Width ("铺满整页")
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        sectionTitle("页面栏宽")
                        Spacer()
                        Text(workspace.settings.fullWidth ? "铺满窗口" : "\(Int(workspace.settings.contentWidth)) px")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        widthPresetButton("紧凑", width: 680, full: false)
                        widthPresetButton("标准", width: 780, full: false)
                        widthPresetButton("宽屏", width: 960, full: false)
                        widthPresetButton("铺满", width: 1200, full: true)
                    }

                    if !workspace.settings.fullWidth {
                        Slider(value: $workspace.settings.contentWidth, in: 620...1160, step: 20)
                    }
                }

                Divider()

                // 6. Toggles
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("显示页脚页码信息", isOn: $workspace.settings.showPageFooters)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))

                    Toggle("编辑后自动保存", isOn: $workspace.settings.autoSave)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                }
            }
            .padding(18)
            .frame(width: 360)
            .fixedSize(horizontal: true, vertical: true)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func fontCard(_ family: ReaderFontFamily, sample: String, subtitle: String, design: Font.Design) -> some View {
        let selected = workspace.settings.fontFamily == family
        return Button {
            workspace.settings.fontFamily = family
        } label: {
            VStack(spacing: 3) {
                Text(sample)
                    .font(.system(size: 13.5, weight: .medium, design: design))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func widthPresetButton(_ title: String, width: Double, full: Bool) -> some View {
        let selected = full
            ? workspace.settings.fullWidth
            : (!workspace.settings.fullWidth && abs(workspace.settings.contentWidth - width) < 35)
        return Button {
            workspace.settings.fullWidth = full
            if !full {
                workspace.settings.contentWidth = width
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
