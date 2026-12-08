//
//  SideBar.swift
//  foodcourt
//
//  Created by Shafa Tiara on 03/08/26.
//
import SwiftUI

struct SideMenu: View {
    let current: AppSection
    let canStartAnalysis: Bool
    let onSelect: (AppSection) -> Void
 
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Image(systemName: "square.grid.2x2.fill")
                    .foregroundStyle(Theme.accent)
                Text("U See")
                    .font(.system(.title2, design: .rounded, weight: .bold))
            }
            .spad(Space.l, [.horizontal, .top])
            .padding(.bottom, Space.l)
 
            FieldLabel(text: "Menu")
                .padding(.horizontal, Space.l)
                .padding(.bottom, Space.xs)
 
            ForEach([AppSection.newAnalysis, .history], id: \.self) { section in
                MenuRow(section: section, isActive: section == current)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if section == .history || canStartAnalysis { onSelect(section) }
                    }
                    .opacity(section == .newAnalysis && !canStartAnalysis ? 0.5 : 1)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
    }
}
 
private struct MenuRow: View {
    let section: AppSection
    let isActive: Bool
    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: section.systemImage)
                .frame(width: 22)
                .foregroundStyle(isActive ? Theme.accent : .secondary)
            Text(section.title)
                .font(.callout.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? .primary : .secondary)
            Spacer()
        }
        .padding(.vertical, Space.s)
        .padding(.horizontal, Space.m)
        .background(
            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                .fill(isActive ? Theme.accentSoft : .clear)
        )
        .padding(.horizontal, Space.s)
    }
}
